import AppKit
import Network
import WebKit

@MainActor
private func callJS(_ view: WKWebView, _ body: String) -> Any? {
    var out: Any?, done = false
    view.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { if case .success(let v) = $0 { out = v }; done = true }
    _ = spin(timeout: 5) { done }
    return out
}


/// "/" is a page with one image; anything else is a few bytes.
private final class TinyPageServer {
    private(set) var port: UInt16 = 0
    private let listener = try! NWListener(using: .tcp, on: .any)

    init() {
        listener.newConnectionHandler = { conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = path == "/" ? "<!doctype html><title>served</title><img src=/pixel.png>" : "px"
                let type = path == "/" ? "text/html" : "image/png"
                let head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        listener.stateUpdateHandler = { [weak self, listener] in if case .ready = $0 { self?.port = listener.port?.rawValue ?? 0 } }
        listener.start(queue: .main)
    }

    func stop() { listener.cancel() }
}

/// Settings ▸ Powerups ▸ Check Connection reads the server's installed models.
func runAssistantSetupTests() {
    let tags = Data(#"{"models":[{"name":"qwen2.5:3b"},{"name":"llama3.2:latest"},{"name":""}]}"#.utf8)
    check(AssistantEndpoint.installedModels(tags) == ["llama3.2:latest", "qwen2.5:3b"], "installed models are listed, sorted, invalid names dropped")
    check(AssistantEndpoint.installedModels(Data("[]".utf8)) == nil, "another reply is not a model list")
    if case .success(let endpoint) = AssistantEndpoint.parse("http://localhost:11434") {
        check(endpoint.tagsURL.absoluteString == "http://localhost:11434/api/tags", "the model list comes from the same local server")
    } else { check(false, "the model list comes from the same local server") }
}
