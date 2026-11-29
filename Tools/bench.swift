// Launch time and memory of a Flare build next to other Chromium browsers, measured the same way for each, on this Mac.
//
//   swift Tools/bench.swift --app build/Flare.app [--name "Flare 1.0.0"] [--compare chrome,brave] [--launches 7]
//                           [--weighings 3] [--only launch,rest,tabs] [--wait-idle 600] [--out docs/benchmarks/<date>.json]
//
// Every start gets a profile folder made for it and deleted after it: no session, sign-in, extension or Keychain
// item of anyone's is opened. Flare runs with its everyday window and sidebar, the mock Keychain and no first-run.
//
// Launch   from the process starting (the kernel's own timestamp) to the first visible window of at least 400 x 300
//          points that belongs to it. A blank start, warm: one start before the counted ones primes the disk cache.
// At rest  every process the browser started, added up as their physical footprint (what Activity Monitor shows as
//          Memory), 20 s after one small page opened.
// Tabs     the same, 45 s after the pages in TABS opened one every 2 s, each brought to the front as it opens.
//
// Windows have to be drawn to be measured, so this refuses to run with the screen locked. With --wait-idle it waits
// until nobody has used the keyboard or mouse for that many seconds, and stops (exit 3) if someone comes back; a
// person using the Mac at the same time would skew every number anyway.

import AppKit
import CoreGraphics
import Darwin
import Foundation

let REST = "https://example.com/"
let TABS = [
  "https://en.wikipedia.org/wiki/Web_browser",
  "https://developer.mozilla.org/en-US/docs/Web/HTML",
  "https://github.com/apple/swift",
  "https://news.ycombinator.com/",
  "https://www.apple.com/macos/",
  "https://docs.python.org/3/tutorial/",
  "https://www.bbc.com/news",
  "https://www.youtube.com/",
  "https://www.swift.org/documentation/",
  "https://stackoverflow.com/questions",
]
let restSettle = 20.0, tabsSettle = 45.0, betweenTabs = 2.0
let minimumWindow = CGSize(width: 400, height: 300)

// MARK: - Options

var options: [String: String] = [:]
var argumentList = Array(CommandLine.arguments.dropFirst())
while let flag = argumentList.first, flag.hasPrefix("--") {
  argumentList.removeFirst()
  options[String(flag.dropFirst(2))] = argumentList.first.map { $0.hasPrefix("--") ? "" : argumentList.removeFirst() } ?? ""
}
func fail(_ message: String, code: Int32 = 2) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(code) }
guard let flareApp = options["app"] else { fail("Usage: swift Tools/bench.swift --app path/to/Flare.app [--compare chrome,brave] [--out file.json]") }
let launches = Int(options["launches"] ?? "7") ?? 7
let weighings = Int(options["weighings"] ?? "3") ?? 3
let only = Set((options["only"] ?? "launch,rest,tabs").split(separator: ",").map(String.init))
let waitIdle = options["wait-idle"].flatMap(Double.init)

// MARK: - Browsers

struct Browser {
  let name: String
  let app: URL
  let arguments: (_ profile: URL, _ url: String?, _ debugPort: Int?) -> [String]
  /// Opens another tab in the running copy.
  let openTab: (_ profile: URL, _ url: String, _ debugPort: Int?) -> Void
  var needsDebugPortForTabs = false

  var info: [String: Any] { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:] }
  var executable: String { app.appendingPathComponent("Contents/MacOS/\(info["CFBundleExecutable"] as? String ?? "")").path }
  var version: String { info["CFBundleShortVersionString"] as? String ?? "?" }
}

func flare(_ path: String, name: String) -> Browser {
  var browser = Browser(
    name: name, app: URL(fileURLWithPath: path).standardizedFileURL,
    arguments: { profile, url, port in
      ["--flare-data-root=\(profile.appendingPathComponent("data").path)", "--flare-native-sidebar", "--use-mock-keychain",
       "--no-first-run"] + (port.map { ["--remote-debugging-port=\($0)"] } ?? []) + (url.map { ["--flare-url=\($0)"] } ?? [])
    },
    openTab: { _, url, port in
      // Flare has no second-instance hand-off for a data root it doesn't own, so tabs go in over the local DevTools
      // endpoint, which this run turned on for its own throwaway profile only.
      var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port!)/json/new?\(url)")!)
      request.httpMethod = "PUT"
      let done = DispatchSemaphore(value: 0)
      URLSession.shared.dataTask(with: request) { _, _, _ in done.signal() }.resume()
      _ = done.wait(timeout: .now() + 10)
    })
  browser.needsDebugPortForTabs = true
  return browser
}

func chromium(_ name: String, _ path: String) -> Browser {
  let arguments: (URL, String?, Int?) -> [String] = { profile, url, _ in
    ["--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
     "--disable-search-engine-choice-screen"] + (url.map { [$0] } ?? [])
  }
  return Browser(name: name, app: URL(fileURLWithPath: path), arguments: arguments, openTab: { profile, url, _ in
    // A second start on the same profile hands the address to the running copy and exits.
    let handOff = Process()
    handOff.executableURL = URL(fileURLWithPath: Browser(name: name, app: URL(fileURLWithPath: path), arguments: arguments,
                                                        openTab: { _, _, _ in }).executable)
    handOff.arguments = arguments(profile, url, nil)
    handOff.standardOutput = FileHandle.nullDevice; handOff.standardError = FileHandle.nullDevice
    try? handOff.run()
  })
}

let known: [String: (String, String)] = [
  "chrome": ("Chrome", "/Applications/Google Chrome.app"),
  "brave": ("Brave", "/Applications/Brave Browser.app"),
  "edge": ("Edge", "/Applications/Microsoft Edge.app"),
  "vivaldi": ("Vivaldi", "/Applications/Vivaldi.app"),
  "chromium": ("Chromium", "/Applications/Chromium.app"),
]
var browsers = [flare(flareApp, name: options["name"] ?? "Flare")]
for key in (options["compare"] ?? "").split(separator: ",").map(String.init) where !key.isEmpty {
  guard let (name, path) = known[key] else { fail("Unknown browser \(key); known: \(known.keys.sorted().joined(separator: ", "))") }
  guard FileManager.default.fileExists(atPath: path) else { fail("\(name) isn't installed at \(path)") }
  browsers.append(chromium(name, path))
}

// MARK: - Processes

struct ProcessRecord { let pid: pid_t; let parent: pid_t; let started: Double }

func processTable() -> [ProcessRecord] {
  var pids = [pid_t](repeating: 0, count: 8192)
  let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
  return pids.prefix(max(count, 0)).compactMap { pid in
    var info = proc_bsdinfo()
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
    return ProcessRecord(pid: pid, parent: pid_t(info.pbi_ppid),
                         started: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
  }
}

/// The browser's process and every process under it.
func family(of root: pid_t) -> [pid_t] {
  let table = processTable()
  var members: Set<pid_t> = [root], grew = true
  while grew {
    grew = false
    for record in table where !members.contains(record.pid) && members.contains(record.parent) { members.insert(record.pid); grew = true }
  }
  return Array(members)
}

func startTime(of pid: pid_t) -> Double? { processTable().first { $0.pid == pid }?.started }

func footprintMB(_ pids: [pid_t]) -> Double {
  pids.reduce(0) { total, pid in
    var usage = rusage_info_v4()
    let read = withUnsafeMutablePointer(to: &usage) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return total + (read == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0)
  }
}

func hasVisibleWindow(_ pids: Set<pid_t>) -> Bool {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  return windows.contains { window in
    guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(owner),
          window[kCGWindowLayer as String] as? Int == 0, (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
          let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
    return bounds["Width", default: 0] >= minimumWindow.width && bounds["Height", default: 0] >= minimumWindow.height
  }
}

// MARK: - Someone at the Mac

func secondsSinceInput() -> Double {
  CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}
func screenLocked() -> Bool {
  (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}
/// Sleeps, and with --wait-idle gives up the moment someone uses the keyboard or mouse.
func pause(_ seconds: Double) {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end {
    Thread.sleep(forTimeInterval: min(0.5, end.timeIntervalSinceNow))
    if let waitIdle, secondsSinceInput() < min(waitIdle, 30) {
      fail("Someone is using the Mac; stopped so as not to get in the way. Nothing was written for this browser.", code: 3)
    }
  }
}

// MARK: - One start

func freePort() -> Int {
  let fd = socket(AF_INET, SOCK_STREAM, 0); defer { close(fd) }
  var address = sockaddr_in(); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
  var length = socklen_t(MemoryLayout<sockaddr_in>.size)
  _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) } }
  _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
  return Int(UInt16(bigEndian: address.sin_port))
}

struct Run {
  let browser: Browser
  let profile: URL
  let process: Process
  let debugPort: Int?

  init(_ browser: Browser, url: String?, debugPort: Int? = nil) throws {
    self.browser = browser
    self.debugPort = debugPort
    profile = FileManager.default.temporaryDirectory.appendingPathComponent("flare-bench-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    process = Process()
    process.executableURL = URL(fileURLWithPath: browser.executable)
    process.arguments = browser.arguments(profile, url, debugPort)
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run()
  }

  /// Seconds from the kernel starting the process to its first visible window.
  func secondsToWindow(timeout: Double = 60) -> Double {
    let began = startTime(of: process.processIdentifier) ?? Date().timeIntervalSince1970
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if hasVisibleWindow(Set(family(of: process.processIdentifier))) { return Date().timeIntervalSince1970 - began }
      usleep(5_000)
    }
    stop(); fail("\(browser.name) showed no window within \(Int(timeout)) s")
  }

  func stop() {
    let members = family(of: process.processIdentifier)
    kill(process.processIdentifier, SIGTERM)
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, members.contains(where: { kill($0, 0) == 0 }) { usleep(100_000) }
    for pid in members where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    try? FileManager.default.removeItem(at: profile)
    Thread.sleep(forTimeInterval: 2)
  }
}

func median(_ values: [Double]) -> Double {
  let sorted = values.sorted(); let middle = sorted.count / 2
  return sorted.isEmpty ? 0 : sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}
func rounded(_ value: Double, _ places: Double = 3) -> Double { (value * pow(10, places)).rounded() / pow(10, places) }

// MARK: - Measure

if screenLocked() { fail("The screen is locked, so no window is drawn and nothing here would mean anything.") }
if let waitIdle {
  print("Waiting for \(Int(waitIdle)) s without keyboard or mouse input…")
  while secondsSinceInput() < waitIdle { Thread.sleep(forTimeInterval: 10) }
}

let machine: [String: Any] = {
  func sysctlString(_ name: String) -> String {
    var size = 0; sysctlbyname(name, nil, &size, nil, 0)
    var buffer = [CChar](repeating: 0, count: size); sysctlbyname(name, &buffer, &size, nil, 0)
    return String(cString: buffer)
  }
  return ["model": sysctlString("hw.model"), "chip": sysctlString("machdep.cpu.brand_string"),
          "memoryGB": Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824),
          "macOS": ProcessInfo.processInfo.operatingSystemVersionString]
}()
var results: [String: Any] = ["measured": ISO8601DateFormatter().string(from: Date()), "machine": machine,
                              "restPage": REST, "tabs": TABS, "browsers": [String: Any]()]

func write() {
  guard let out = options["out"] else { return }
  // Doubles as decimals, so 0.567 is written as 0.567 and not 0.56699999999999995.
  func decimal(_ value: Any) -> Any {
    switch value {
    case let number as Double: return NSDecimalNumber(string: "\(number)")
    case let list as [Any]: return list.map(decimal)
    case let map as [String: Any]: return map.mapValues(decimal)
    default: return value
    }
  }
  let data = try! JSONSerialization.data(withJSONObject: decimal(results), options: [.prettyPrinted, .sortedKeys])
  try! data.write(to: URL(fileURLWithPath: out))
}

for browser in browsers {
  print("\(browser.name) \(browser.version)")
  // No paths: results are committed, and an app's path names the person who ran this.
  var entry: [String: Any] = ["version": browser.version]

  if only.contains("launch") {
    var times: [Double] = []
    for attempt in 0...launches {
      let run = try Run(browser, url: nil)
      let seconds = run.secondsToWindow()
      pause(3)
      run.stop()
      if attempt > 0 { times.append(rounded(seconds)) }
      print("  launch \(attempt): \(String(format: "%.3f", seconds)) s\(attempt == 0 ? " (warm-up, not counted)" : "")")
    }
    entry["launchSeconds"] = times
    entry["launchMedian"] = rounded(median(times))
  }

  func weigh(_ label: String, pages: [String], settle: Double) -> [Double] {
    (1...weighings).map { attempt in
      let port = browser.needsDebugPortForTabs && pages.count > 1 ? freePort() : nil
      let run = try! Run(browser, url: pages[0], debugPort: port)
      _ = run.secondsToWindow()
      for page in pages.dropFirst() { pause(betweenTabs); browser.openTab(run.profile, page, port) }
      pause(settle)
      let members = family(of: run.process.processIdentifier)
      let megabytes = footprintMB(members)
      run.stop()
      print("  \(label) \(attempt): \(Int(megabytes)) MB in \(members.count) processes")
      return rounded(megabytes, 1)
    }
  }
  if only.contains("rest") {
    let readings = weigh("at rest", pages: [REST], settle: restSettle)
    entry["restMB"] = readings; entry["restMedianMB"] = rounded(median(readings), 0)
  }
  if only.contains("tabs") {
    let readings = weigh("\(TABS.count) tabs", pages: TABS, settle: tabsSettle)
    entry["tabsMB"] = readings; entry["tabsMedianMB"] = rounded(median(readings), 0)
  }
  var all = results["browsers"] as! [String: Any]
  all[options["name"] != nil && browser.app.path == browsers[0].app.path ? browser.name : "\(browser.name) \(browser.version)"] = entry
  results["browsers"] = all
  write()
}

print("")
print("Median".padding(toLength: 22, withPad: " ", startingAt: 0) + "Launch    At rest    \(TABS.count) tabs")
for (name, value) in (results["browsers"] as! [String: Any]).sorted(by: { $0.key < $1.key }) {
  let entry = value as! [String: Any]
  func cell(_ key: String, _ unit: String) -> String {
    (entry[key] as? Double).map { unit == "s" ? String(format: "%.2f s", $0) : "\(Int($0)) MB" } ?? "–"
  }
  print(name.padding(toLength: 22, withPad: " ", startingAt: 0)
        + cell("launchMedian", "s").padding(toLength: 10, withPad: " ", startingAt: 0)
        + cell("restMedianMB", "MB").padding(toLength: 11, withPad: " ", startingAt: 0) + cell("tabsMedianMB", "MB"))
}
if let out = options["out"] { print("Written to \(out)") }
