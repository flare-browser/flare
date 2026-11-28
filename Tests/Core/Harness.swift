import Foundation

var failures = 0
var checks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    checks += 1
    if !condition() { failures += 1; print("FAIL (\(file):\(line)): \(message)") }
}

func spin(timeout: TimeInterval = 15, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
    }
    return true
}

func freshDirectory(_ root: URL, _ name: String) -> URL {
    let dir = root.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func write(_ text: String, to url: URL) { try? Data(text.utf8).write(to: url) }
func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
func files(in dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
