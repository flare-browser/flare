import Combine
import Foundation

/// Sends one prepared request to the local server and returns the judged reply. Redirects are refused (the 3xx is
/// reported instead of followed), at most `AssistantLimits.maxResponseBytes` are read, and no cookies, credentials,
/// caches or proxies are used. Cancelling the calling task cancels the transfer.
struct AssistantClient {
    let session: URLSession

    /// The models the configured provider has: a local server's `GET /api/tags`, or a remote `GET {base}/models` with the
    /// key from the Keychain. No WebKit, so both apps use it.
    static func installedModels(endpoint: String, session suppliedSession: URLSession? = nil) async -> Result<[String], AssistantError> {
        guard case .success(let target) = AssistantTarget.parse(endpoint) else { return .failure(.invalidEndpoint(endpoint)) }
        let built = AssistantRequest.models(target: target, apiKey: target.keyAccount.flatMap(Keychain.read), timeout: 5)
        guard case .success(let call) = built else { return .failure(built.failureValue ?? .malformedResponse) }
        let session = suppliedSession ?? AssistantClient.makeSession(timeout: 5)
        defer { if suppliedSession == nil { session.finishTasksAndInvalidate() } }
        do {
            let (stream, response) = try await session.bytes(for: call.request, delegate: AssistantRedirectRefuser())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return .failure(.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)) }
            guard http.expectedContentLength <= AssistantLimits.maxResponseBytes else { return .failure(.responseTooLarge) }
            var data = Data()
            for try await byte in stream {
                guard data.count < AssistantLimits.maxResponseBytes else { return .failure(.responseTooLarge) }
                data.append(byte)
            }
            guard let models = AssistantResponse.models(data, wire: call.wire) else { return .failure(.malformedResponse) }
            return .success(models)
        } catch let error as URLError {
            return .failure(AssistantError.from(error))
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }

    /// `protocolClasses` lets tests substitute a fixture for the network.
    static func makeSession(timeout: TimeInterval = AssistantLimits.requestTimeout, protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration)
    }

    func generate(_ request: URLRequest, wire: AssistantWire = .ollama) async -> Result<String, AssistantError> {
        do {
            let (stream, response) = try await session.bytes(for: request, delegate: AssistantRedirectRefuser())
            guard let http = response as? HTTPURLResponse else { return .failure(.malformedResponse) }
            let limit = AssistantLimits.maxResponseBytes
            let tooLarge: AssistantError = http.statusCode == 200 ? .responseTooLarge : .httpStatus(http.statusCode)
            if http.expectedContentLength > Int64(limit) { return .failure(tooLarge) }
            var data = Data()
            for try await byte in stream {
                data.append(byte)
                if data.count > limit { return .failure(tooLarge) }
            }
            return AssistantResponse.parse(status: http.statusCode, body: data, wire: wire)
        } catch let error as URLError {
            return .failure(AssistantError.from(error))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }
}

extension AssistantClient {
    /// One non-streaming request to the user's local model with Flare's own instructions (Tidy, link summaries).
    static func generateWithLocalModel(endpoint: String, model: String, system: String, prompt: String) async -> Result<String, AssistantError> {
        guard case .success(let target) = AssistantTarget.parse(endpoint) else { return .failure(.invalidEndpoint(endpoint)) }
        guard case .success(let name) = AssistantRequest.model(model) else { return .failure(.missingModel) }
        let built = AssistantRequest.make(target: target, model: name,
                                          prompt: AssistantPrompt(system: system, prompt: prompt, pageCharacters: prompt.count, truncated: false),
                                          apiKey: target.keyAccount.flatMap(Keychain.read), timeout: 90)
        guard case .success(let call) = built else { return .failure(built.failureValue ?? .malformedResponse) }
        let session = AssistantClient.makeSession(timeout: 90)
        defer { session.finishTasksAndInvalidate() }
        return await AssistantClient(session: session).generate(call.request, wire: call.wire)
    }
}

final class AssistantRedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// State of the Ask/Summarize panel. Page text goes to the configured local model only when `ask` is called, once per
/// call; nothing is kept besides the latest answer, and nothing is persisted. Starting a new question, `cancel()` or
/// `clear()` invalidates the one in flight, so a late reply can never overwrite newer state.
@MainActor
final class AssistantModel: ObservableObject {
    /// What the current answer was produced from, for showing next to it.
    struct Answered: Equatable {
        let pageTitle: String
        let pageURL: String
        let question: String
        let model: String
        let pageTruncated: Bool
    }

    /// The user's draft question; never cleared by answers.
    @Published var question = ""
    @Published private(set) var answer = ""
    @Published private(set) var answered: Answered?
    @Published private(set) var error: String?
    @Published private(set) var isLoading = false

    private let client: AssistantClient
    private let timeout: TimeInterval
    private var generation = 0
    private var task: Task<Void, Never>?

    init(client: AssistantClient = AssistantClient(session: AssistantClient.makeSession()),
         timeout: TimeInterval = AssistantLimits.requestTimeout) {
        self.client = client
        self.timeout = timeout
    }

    deinit {
        task?.cancel()
        client.session.invalidateAndCancel()
    }

    var canAsk: Bool { !isLoading && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Validates everything synchronously (a bad endpoint or empty page reports an error and sends nothing), then runs
    /// one generation. Any earlier generation is cancelled first and its answer discarded.
    func ask(pageTitle: String, pageURL: String, pageText: String, endpoint: String, model: String, question: String) {
        cancelRunning()
        answer = ""
        answered = nil
        error = nil

        let endpoint = AssistantTarget.parse(endpoint)
        let model = AssistantRequest.model(model)
        guard case .success(let target) = endpoint else { return fail(endpoint.failureValue) }
        let remote = target.isRemote
        guard case .success(let name) = model else { return fail(model.failureValue, remote: remote) }
        let prompt = AssistantPrompt.make(pageTitle: pageTitle, pageURL: pageURL, pageText: pageText, question: question)
        guard case .success(let built) = prompt else { return fail(prompt.failureValue, remote: remote) }

        let made = AssistantRequest.make(target: target, model: name, prompt: built, apiKey: target.keyAccount.flatMap(Keychain.read), timeout: timeout)
        guard case .success(let call) = made else { return fail(made.failureValue, remote: remote) }
        let context = Answered(pageTitle: pageTitle, pageURL: pageURL, question: question.trimmingCharacters(in: .whitespacesAndNewlines),
                               model: name, pageTruncated: built.truncated)
        let mine = generation
        isLoading = true
        task = Task { [client] in
            let result = await client.generate(call.request, wire: call.wire)
            guard !Task.isCancelled, mine == generation else { return }
            isLoading = false
            task = nil
            switch result {
            case .success(let text): answer = text; answered = context
            case .failure(.cancelled): break
            case .failure(let failure): error = failure.description(remote: remote)
            }
        }
    }

    /// Stops the request in flight, if any. The draft question stays; there is no answer and no error to show.
    func cancel() {
        cancelRunning()
        isLoading = false
    }

    /// Drops the answer and error, e.g. when the page changes; also cancels anything in flight.
    func clear() {
        cancel()
        answer = ""
        answered = nil
        error = nil
    }

    private func cancelRunning() {
        generation += 1
        task?.cancel()
        task = nil
    }

    private func fail(_ failure: AssistantError?, remote: Bool = false) {
        isLoading = false
        error = failure?.description(remote: remote)
    }
}

private extension Result {
    var failureValue: Failure? { if case .failure(let error) = self { return error } else { return nil } }
}
