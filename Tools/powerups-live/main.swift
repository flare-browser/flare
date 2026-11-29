// Optional real-model check. Start a loopback Ollama server and supply an installed model.
// This tool never reads a browser profile or downloads a model.
import AppKit
import Foundation

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let chosenModel = CommandLine.arguments.dropFirst().first ?? "qwen2.5:3b"
let output = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "build/powerups-live-evidence.json"
var finished = false
var failed = false

Task { @MainActor in
    var record: [String: Any] = ["model": chosenModel, "endpoint": AssistantDefaults.endpoint,
                               "scope": "Synthetic fixture text and real local inference; no website authentication or GUI acceptance."]
    let installed = await AssistantClient.installedModels(endpoint: AssistantDefaults.endpoint)
    switch installed {
    case .failure(let error): record["setupError"] = error.localizedDescription; failed = true
    case .success(let models):
        record["installedModelCount"] = models.count
        guard models.contains(chosenModel) else {
            record["setupError"] = "The requested model is not installed."
            failed = true
            try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
            finished = true
            return
        }
        let facts = "Aurora release plan. Version 2.4 ships on 18 November. The maintenance window is 30 minutes. Roll back if the error rate exceeds 2 percent."
        let client = AssistantModel()
        let started = ProcessInfo.processInfo.systemUptime
        client.ask(pageTitle: "Aurora release plan", pageURL: "https://fixture.invalid/release", pageText: facts,
                   endpoint: AssistantDefaults.endpoint, model: chosenModel, question: "Which version ships, on what date, and when should we roll back?")
        while client.isLoading { try? await Task.sleep(nanoseconds: 20_000_000) }
        let seconds = ProcessInfo.processInfo.systemUptime - started
        record["askPage"] = ["seconds": seconds, "answer": client.answer, "error": client.error ?? "", "truncated": client.answered?.pageTruncated ?? false] as [String: Any]
        if client.error != nil || !client.answer.contains("2.4") || !client.answer.contains("18") || !client.answer.contains("2") { failed = true }
        let tabs = [
            TabRecord(id: UUID(), url: "https://developer.apple.com/documentation/appkit", title: "AppKit framework documentation"),
            TabRecord(id: UUID(), url: "https://developer.apple.com/documentation/swiftui", title: "SwiftUI state and layout guide"),
            TabRecord(id: UUID(), url: "https://www.nps.gov/yose/planyourvisit/", title: "Yosemite trip planning"),
            TabRecord(id: UUID(), url: "https://www.nps.gov/yose/planyourvisit/campgrounds.htm", title: "Yosemite campground reservations")
        ]
        let tidyStart = ProcessInfo.processInfo.systemUptime
        let tidy = await AssistantClient.generateWithLocalModel(endpoint: AssistantDefaults.endpoint, model: chosenModel,
                                                            system: TopicTidying.instructions, prompt: TopicTidying.prompt(tabs))
        switch tidy {
        case .failure(let error): record["topicError"] = error.localizedDescription; failed = true
        case .success(let reply):
            let groups = TopicTidying.parse(reply, tabs: tabs)
            record["topics"] = ["seconds": ProcessInfo.processInfo.systemUptime - tidyStart, "reply": reply,
                                 "parsedLabels": groups?.map(\.label) ?? [], "coversAllTabs": Set(groups?.flatMap(\.ids) ?? []) == Set(tabs.map(\.id))] as [String: Any]
            if groups == nil { failed = true }
        }
        let summary = LinkSummaryModel()
        summary.fetch = { _ in .success("<title>Aurora release plan</title><p>" + facts + "</p>") }
        summary.generate = { system, prompt in await AssistantClient.generateWithLocalModel(endpoint: AssistantDefaults.endpoint, model: chosenModel, system: system, prompt: prompt) }
        let summaryStart = ProcessInfo.processInfo.systemUptime
        summary.request("https://example.com/flare-synthetic-fixture")
        while case .loading = summary.phase { try? await Task.sleep(nanoseconds: 20_000_000) }
        switch summary.phase {
        case .ready(_, let title, let text):
            record["linkSummary"] = ["seconds": ProcessInfo.processInfo.systemUptime - summaryStart, "title": title, "summary": text] as [String: Any]
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { failed = true }
        case .failed(_, let error): record["summaryError"] = error; failed = true
        default: record["summaryError"] = "No result"; failed = true
        }
        summary.dismiss()
    }
    record["basicChecksPassed"] = !failed
    try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
    print(failed ? "LIVE CHECK FAILED; see \(output)" : "LIVE CHECK PASSED; see \(output)")
    finished = true
}
while !finished { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) } }
exit(failed ? 1 : 0)
