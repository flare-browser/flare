import Foundation

private func ppSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

/// Powerups AI provider: pure endpoint/request checks plus source-contains checks of the wiring. Windowless; no network, no Keychain.
func runPowerupsProviderTests() {
    // Provider detection from the one stored endpoint string.
    check(AssistantProvider.detect("") == .local && AssistantProvider.detect("http://127.0.0.1:11434") == .local, "powerups provider: empty and loopback endpoints are Local")
    check(AssistantProvider.detect("https://api.groq.com/openai/v1") == .groq && AssistantProvider.detect("https://api.openai.com/v1/") == .openai
          && AssistantProvider.detect("https://openrouter.ai/api/v1") == .openrouter
          && AssistantProvider.detect("https://generativelanguage.googleapis.com/v1beta/openai/") == .gemini, "powerups provider: preset base URLs select their provider")
    check(AssistantProvider.gemini.title == "Google Gemini" && AssistantProvider.gemini.defaultModel == "gemini-2.5-flash"
          && AssistantProvider.gemini.baseURL == "https://generativelanguage.googleapis.com/v1beta/openai", "powerups provider: Gemini title, base URL and default model")
    if case .success(.remote(let gemini)) = AssistantTarget.parse("https://generativelanguage.googleapis.com/v1beta/openai") {
        check(gemini.chatURL.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", "powerups provider: Gemini requests go to {base}/chat/completions")
    } else { check(false, "powerups provider: Gemini URL parses as remote") }
    check(AssistantProvider.detect("https://llm.example.com/v1") == .custom, "powerups provider: another https URL is Custom")
    check(AssistantProvider.groq.defaultModel == "openai/gpt-oss-20b" && AssistantProvider.openai.defaultModel == "gpt-4o-mini"
          && AssistantProvider.openrouter.defaultModel == "meta-llama/llama-3.3-70b-instruct:free", "powerups provider: default models per provider")

    // Validation: loopback http for Local, https only for remote.
    check(AssistantTarget.parse("http://example.com/v1").isSuccessValue == false, "powerups provider: remote http is refused")
    check(AssistantTarget.parse("https://user:pw@example.com/v1").isSuccessValue == false, "powerups provider: credentials in the URL are refused")
    check(AssistantTarget.parse("https://example.com/v1?x=1").isSuccessValue == false, "powerups provider: a query in the URL is refused")
    if case .success(.remote(let remote)) = AssistantTarget.parse("https://api.groq.com/openai/v1/") {
        check(remote.chatURL.absoluteString == "https://api.groq.com/openai/v1/chat/completions", "powerups provider: requests go to {base}/chat/completions")
        check(remote.keyAccount == "assistant-api-key:api.groq.com", "powerups provider: the key account is bound to the host")
    } else { check(false, "powerups provider: Groq URL parses as remote") }

    // Request building and reply parsing.
    guard case .success(let prompt) = AssistantPrompt.make(pageTitle: "T", pageURL: "https://a.b", pageText: "body", question: "Q?", nonce: "n"),
          case .success(let target) = AssistantTarget.parse("https://api.openai.com/v1") else { check(false, "powerups provider: fixtures build"); return }
    check({ if case .failure(.missingAPIKey) = AssistantRequest.make(target: target, model: "m", prompt: prompt, apiKey: nil) { return true } else { return false } }(),
          "powerups provider: a remote request without a key is not built")
    if case .success(let call) = AssistantRequest.make(target: target, model: "gpt-4o-mini", prompt: prompt, apiKey: " sk-test ") {
        let body = (try? JSONSerialization.jsonObject(with: call.request.httpBody ?? Data())) as? [String: Any]
        check(call.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test" && call.request.httpMethod == "POST" && call.wire == .openAI,
              "powerups provider: bearer key and POST on the OpenAI wire")
        check(body?["model"] as? String == "gpt-4o-mini" && (body?["messages"] as? [[String: Any]])?.count == 2, "powerups provider: body is model and messages")
        check(!(String(data: call.request.httpBody ?? Data(), encoding: .utf8) ?? "").contains("sk-test"), "powerups provider: the key is never in the body")
    } else { check(false, "powerups provider: remote request builds") }
    if case .success(let local) = AssistantTarget.parse("http://127.0.0.1:11434"), case .success(let call) = AssistantRequest.make(target: local, model: "m", prompt: prompt, apiKey: "ignored") {
        check(call.wire == .ollama && call.request.value(forHTTPHeaderField: "Authorization") == nil, "powerups provider: Local keeps the Ollama request and sends no key")
    } else { check(false, "powerups provider: local request builds") }
    let ok = Data(#"{"choices":[{"message":{"role":"assistant","content":" hi "}}]}"#.utf8)
    check(AssistantResponse.parse(status: 200, body: ok, wire: .openAI) == .success("hi"), "powerups provider: reads choices[0].message.content")
    check(AssistantResponse.parse(status: 401, body: Data(#"{"error":{"message":"bad key"}}"#.utf8), wire: .openAI) == .failure(.server("bad key")), "powerups provider: reads an OpenAI error message")

    // Installed-models probe for a remote provider: GET {base}/models with the bearer key, refused without a key.
    if case .success(let groq) = AssistantTarget.parse("https://api.groq.com/openai/v1"),
       case .success(let probe) = AssistantRequest.models(target: groq, apiKey: " gsk-test ") {
        check(probe.request.url?.absoluteString == "https://api.groq.com/openai/v1/models" && probe.request.httpMethod == "GET"
              && probe.request.value(forHTTPHeaderField: "Authorization") == "Bearer gsk-test" && probe.wire == .openAI,
              "powerups provider: the models probe is GET {base}/models with the bearer key")
    } else { check(false, "powerups provider: remote models request builds") }
    check({ if case .failure(.missingAPIKey) = AssistantRequest.models(target: target, apiKey: nil) { return true } else { return false } }(),
          "powerups provider: a models probe without a saved key is missingAPIKey")
    let openAIList = Data(#"{"object":"list","data":[{"id":"gpt-4o-mini","object":"model"},{"id":"gpt-4o"},{"id":" "}]}"#.utf8)
    check(AssistantResponse.models(openAIList, wire: .openAI) == ["gpt-4o", "gpt-4o-mini"], "powerups provider: an OpenAI-style models list is read as sorted ids, blank ids dropped")

    // Wiring.
    let assistant = ppSource("Sources/Core/Assistant.swift"), client = ppSource("Sources/Models/AssistantModel.swift"), pane = ppSource("App/Settings/SettingsPowerupsPane.swift")
    check(client.contains("AssistantRequest.make(target:") && client.contains("Keychain.read"), "powerups provider: the client chooses the provider at one point and reads the key from the Keychain")
    check(!assistant.contains("assistantApiKey") && !ppSource("Sources/Core/Settings.swift").lowercased().contains("apikey"), "powerups provider: no key field in settings")
    check(pane.contains("SecureField") && pane.contains("Keychain.write") && pane.contains("Stored in the macOS Keychain and sent only to") && pane.contains("Button(\"Remove Key\")"),
          "powerups provider: the pane has a SecureField with Save, Remove Key once one is saved, and the Keychain note")
    check(!pane.contains("@State "), "powerups provider: no @State in the pane")
}
