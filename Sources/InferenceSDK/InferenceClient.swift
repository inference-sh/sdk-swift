// Hand-written transport. Types.swift next to it is generated; see README.

@preconcurrency import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum InferenceError: Error, LocalizedError, Sendable {
    case http(status: Int, body: String)
    case noAssistantMessage
    case transport(String)
    /// A response that doesn't fit the SDK's types, usually because the API
    /// changed and this build's generated types are older: `type` is what
    /// was being read, `path` the field (`items[0].version.tools[0].mcp.credential_id`).
    case decoding(type: String, path: String, reason: String)

    /// 403 `workspace_not_member`: the request named (`InferenceClient.teamId`)
    /// a workspace the account may not act as, or no longer may. The
    /// credential itself stands.
    public var isWorkspaceNotMember: Bool {
        guard case .http(403, _) = self else { return false }
        return problem?.code == ErrorCode.workspaceNotMember.rawValue
    }

    /// The RFC 9457 problem details of an HTTP error, when the API sent them.
    public var problem: (code: String?, title: String?, detail: String?)? {
        guard case .http(_, let body) = self,
              let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        // `type` is a URI whose last segment is the error code.
        let code = (obj["type"] as? String)?.split(separator: "/").last.map(String.init)
        return (code, obj["title"] as? String, obj["detail"] as? String)
    }

    public var errorDescription: String? {
        switch self {
        case .http(let status, let body):
            if let p = problem, let text = p.detail ?? p.title { return "HTTP \(status): \(text)" }
            return "HTTP \(status): \(body)"
        case .noAssistantMessage: return "No assistant message in response (message was queued?)"
        case .transport(let s): return s
        case .decoding(let type, let path, let reason):
            return "Couldn't read the API's \(type): \(reason)\(path.isEmpty ? "" : " at \(path)"). This app may need an update."
        }
    }
}

/// The API has one response format: JSON responses are
/// `{"data": <dto>, "messages": [...]}`, errors are RFC 9457 problem details,
/// streams carry bare DTOs. Send no version header; the JS and Python SDKs and
/// the CLIs send none either (see js/sdk-js/src/http/client.ts).
public struct InferenceClient: Sendable {
    public var baseURL: URL
    /// Source of the bearer token for every request to `baseURL`'s host: an
    /// API key (`StaticAuthProvider`), OAuth sign-in (`RefreshingAuthProvider`)
    /// or your own. Asked on every request, stream connect and reconnect.
    public var auth: any InferenceAuthProvider
    /// Called with any warnings or notices the server attached to a response.
    public var onMessage: (@Sendable ([ResponseMessage]) -> Void)?
    /// Called with every HTTP error the API answers, requests and stream
    /// connects alike, before it is thrown: one place to notice a refused
    /// account (403 `account_deactivated` / `account_banned`, see
    /// `InferenceError.problem`) or a 401 that a forced refresh did not cure.
    /// A 401 the refresh cures is not reported. Nor is one whose refresh
    /// throws (a revoked refresh token): that comes out as the provider's
    /// error, and `RefreshingAuthProvider`'s `onSignedOut` already saw it.
    /// Cancelled requests are not reported. Errors from other hosts
    /// (presigned storage, CDN downloads) are not the account's and are not
    /// reported either. Called on whatever task made the request.
    public var onFailure: (@Sendable (InferenceError) -> Void)?
    /// Answers 403 `otp_required` (a step-up, or a re-auth an admin route
    /// asks for) by asking the person to confirm it is them
    /// (`InferenceStepUpHandler`); the request or stream connect is then
    /// sent again once, with the `X-Step-Up` token when there is one. A
    /// second refusal is thrown as it is: there is no loop. nil: the
    /// refusal is thrown. Only requests to `baseURL`'s host are answered.
    public var stepUp: (any InferenceStepUpHandler)?
    /// URLSession plumbing. Internal so tests can swap in a stub.
    var transport: HTTPTransport = .shared
    /// Sent as `X-Client-Source` on every API request: the app the requests
    /// come from, as `name/version`. The server records it on the chats a
    /// request starts, and treats `mac`, `ios`, `watch`, `web` and `cli` as a
    /// person's own sessions; anything else, this default included, as the
    /// API.
    public var clientSource = "inference-sdk-swift"
    /// The workspace (team id) requests act in, sent as `X-Team-ID` on every
    /// API request and stream; nil sends none, and the credential acts as
    /// its own team. Which credentials honor it is the API's rule: a sign-in
    /// of the platform's own apps (maku's OAuth token) acts in any workspace
    /// its person belongs to and is refused (403 `workspace_not_member`,
    /// `InferenceError.isWorkspaceNotMember`) in any other; a CLI login and a
    /// device-auth key too; an API key made by hand and other OAuth clients
    /// stay on their own team whatever it says. `teams.list()` lists the
    /// workspaces. A client per workspace: copies are independent.
    public var teamId: String?
    /// Each sandbox's remote id, as `sandboxes.exec` last found it. A
    /// reference, so copies of the client share it (as the JS client's one
    /// SandboxesAPI does).
    let sandboxRemoteIds = SandboxRemoteIDs()

    public init(baseURL: URL = URL(string: "https://api.inference.sh")!, apiKey: String,
                onMessage: (@Sendable ([ResponseMessage]) -> Void)? = nil) {
        self.init(baseURL: baseURL, auth: StaticAuthProvider(apiKey), onMessage: onMessage)
    }

    public init(baseURL: URL = URL(string: "https://api.inference.sh")!, auth: any InferenceAuthProvider,
                onMessage: (@Sendable ([ResponseMessage]) -> Void)? = nil) {
        self.baseURL = baseURL
        self.auth = auth
        self.onMessage = onMessage
    }

    /// The key when `auth` is a `StaticAuthProvider`, else "". Setting it
    /// replaces `auth` with a `StaticAuthProvider`. Kept from 0.2.
    public var apiKey: String {
        get { (auth as? StaticAuthProvider)?.token ?? "" }
        set { auth = StaticAuthProvider(newValue) }
    }

    // MARK: - Agents

    /// POST /agents/run without streaming. Returns immediately; the assistant
    /// message is usually still `pending`.
    public func runAgent(_ body: ApiAgentRunRequest) async throws -> CreateAgentMessageResponse {
        var body = body
        body.stream = false
        return try await decode(send(request("agents/run", body: body)))
    }

    /// POST /agents/run with `stream: true`. Yields assistant message snapshots
    /// (full DTO each time, not deltas) until the message reaches a terminal
    /// status. Uses NDJSON: one object per line, `{"type":"heartbeat"}` every
    /// 10s, aux events wrapped as `{"event":..,"data":..}`.
    public func runAgentStream(_ body: ApiAgentRunRequest) -> AsyncThrowingStream<ChatMessageDTO, Error> {
        producerStream { continuation in
            var body = body
            body.stream = true
            let (stream, contentType) = try await openLineStream(request("agents/run", accept: "application/x-ndjson", body: body))
            defer { stream.cancel() }

            if !contentType.contains("ndjson") {
                let text = try await stream.drain()
                // Plain JSON answer: message queued on a busy chat.
                let resp: CreateAgentMessageResponse = try decode(Data(text.utf8))
                guard let msg = resp.assistantMessage else { throw InferenceError.noAssistantMessage }
                continuation.yield(msg)
                return
            }

            for try await line in stream.lines {
                guard let msg = Self.parseStreamLine(line), msg.role == .assistant else { continue }
                continuation.yield(msg)
                if msg.status.isTerminal { return }
            }
        }
    }

    /// One NDJSON line → ChatMessageDTO, or nil for heartbeats, aux events and
    /// partial-field wrappers. Single parse: the envelope check and the DTO
    /// decode share one decoder pass.
    public static func parseStreamLine(_ line: Data) -> ChatMessageDTO? {
        guard line.first == UInt8(ascii: "{") else { return nil }
        return (try? decoder.decode(StreamLine.self, from: line))?.message
    }

    /// POST /apps/run with `wait: true`: the server blocks until the task is
    /// terminal and returns the slim result. Failed and cancelled tasks come
    /// back as HTTP 422 (`task_failed` / `task_cancelled`, the task under
    /// `meta.task` in the body), surfaced as `InferenceError.http`: a result
    /// a cancelled task returned before it was stopped is only in that body.
    /// Used by the speech helpers below, which have no use for a partial
    /// result; the public way to run an app is `tasks.run`, whose
    /// `TaskRunError.cancelled` carries the task.
    func runAppWaiting(_ body: ApiAppRunRequest) async throws -> TaskResultDTO {
        var body = body
        body.wait = true
        return try await decode(send(request("apps/run", body: body)))
    }

    /// GET an output file (unauthenticated CDN URL as returned in task output).
    public func download(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        return try await send(req)
    }

    // MARK: - Plumbing

    public static let decoder = JSONDecoder()
    public static let encoder = JSONEncoder()

    func request(_ path: String, method: String = "POST", accept: String = "application/json") -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        // Authorization is added at send time (send / openLineStream), from `auth`.
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(clientSource, forHTTPHeaderField: "X-Client-Source")
        setTeamHeader(&req)
        // One connection per call. A reused keep-alive connection that the
        // server has already closed surfaces as "connection reset" on the next
        // POST, and a POST is not safe to retry blindly.
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.timeoutInterval = 300
        return req
    }

    /// `X-Team-ID` from `teamId`, on requests to the API (built by
    /// `request` or by hand for a stream).
    func setTeamHeader(_ req: inout URLRequest) {
        if let teamId, !teamId.isEmpty { req.setValue(teamId, forHTTPHeaderField: "X-Team-ID") }
    }

    /// GET with query items, URLComponents-encoded. One builder for every
    /// endpoint that takes URL parameters (TasksAPI.listFeatured,
    /// fetchMessagesPage) instead of per-file percent-encoding.
    func request(_ path: String, method: String, query: [URLQueryItem]) -> URLRequest {
        var req = request(path, method: method)
        if !query.isEmpty, let url = req.url,
           var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.queryItems = query
            // URLComponents leaves "+" bare in query values, but the server
            // (Go net/url) decodes bare "+" as a space — and cursors are
            // base64, where "+" is data. Escape it explicitly.
            comps.percentEncodedQuery = comps.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
            req.url = comps.url ?? url
        }
        return req
    }

    /// POST {path} with an optional CursorListRequest — the shape of every
    /// list endpoint in the js SDK.
    func cursorList<T: Decodable>(_ path: String, _ params: CursorListRequest?) async throws -> CursorListResponse<T> {
        try await decode(send(request(path, body: params ?? CursorListRequest())))
    }

    func request<B: Encodable>(_ path: String, method: String = "POST", accept: String = "application/json", body: B) throws -> URLRequest {
        var req = request(path, method: method, accept: accept)
        req.httpBody = try Self.encoder.encode(body)
        return req
    }

    /// Unwraps the V3 envelope and forwards its messages. Internal so the chat
    /// endpoint extensions (Agent/AgentAPI.swift) share the same path.
    func decode<T: Decodable>(_ data: Data) throws -> T {
        let envelope: Envelope<T>
        do {
            envelope = try Self.decoder.decode(Envelope<T>.self, from: data)
        } catch let error as DecodingError {
            throw InferenceError(error, reading: T.self)
        }
        if let onMessage, let messages = envelope.messages, !messages.isEmpty { onMessage(messages) }
        return envelope.data
    }

    /// One-shot request. Throws `InferenceError.http` on non-2xx. Honors Swift
    /// task cancellation by cancelling the URL task. A raw body goes through an
    /// upload task (Content-Length, no chunking), which presigned storage
    /// URLs require. `retries` re-sends on transport errors only; pass it for
    /// idempotent calls (GET, presigned PUT). Linux's libcurl 7.81 resets the
    /// first connection to some hosts and succeeds on the next.
    ///
    /// Requests to `baseURL`'s host get `Authorization: Bearer` from `auth`;
    /// a 401 is retried once with a forced refresh (the server rejects a bad
    /// token in middleware, before any handler runs, so a POST is safe to
    /// re-send). Other hosts (presigned storage PUTs, CDN downloads) never
    /// see the token and are not retried on 401.
    func send(_ req: URLRequest, upload: Data? = nil, retries: Int = 0) async throws -> Data {
        guard carriesAuth(req) else { return try await sendRetrying(req, upload: upload, retries: retries) }
        do {
            do {
                return try await sendAuthorized(req, upload: upload, retries: retries)
            } catch let error as InferenceError {
                // A step-up the person answers is sent again once.
                guard let retry = try await steppedUp(req, after: error) else { throw error }
                return try await sendAuthorized(retry, upload: upload, retries: retries)
            }
        } catch let error as InferenceError {
            // Reported here, after the 401 and step-up retries, so a cured
            // refusal never is.
            if case .http = error { onFailure?(error) }
            throw error
        }
    }

    /// `req` to send again after `error`, when it is a 403 `otp_required`
    /// that `stepUp` answered: with the token as `X-Step-Up` (a step-up),
    /// or as it was (a re-auth). nil when there is nothing to answer: no
    /// handler, another error, or `req` already carried a token. Callers
    /// send the retry once and throw its refusal, so nothing loops. Throws
    /// what the handler throws (cancelled).
    func steppedUp(_ req: URLRequest, after error: InferenceError) async throws -> URLRequest? {
        guard let stepUp, req.value(forHTTPHeaderField: StepUpChallenge.header) == nil,
              let challenge = StepUpChallenge(error) else { return nil }
        var plain = self
        plain.stepUp = nil
        var retry = req
        switch try await stepUp.stepUp(challenge, client: plain) {
        case .token(let token):
            retry.setValue(token, forHTTPHeaderField: StepUpChallenge.header)
        case .reauthenticated:
            break
        }
        return retry
    }

    private func sendAuthorized(_ req: URLRequest, upload: Data?, retries: Int) async throws -> Data {
        var req = req
        let token = try await auth.bearerToken(forceRefresh: false)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            return try await sendRetrying(req, upload: upload, retries: retries)
        } catch InferenceError.http(let status, let body) where status == 401 {
            let fresh = try await auth.bearerToken(forceRefresh: true)
            // Same token again (API key, refresh throttled): re-sending is pointless.
            guard fresh != token else { throw InferenceError.http(status: status, body: body) }
            req.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            return try await sendRetrying(req, upload: upload, retries: retries)
        }
    }

    /// Starts `req` on a fresh HTTPLineStream with a bearer token from
    /// `auth`. A 401 on connect is retried once with a forced refresh. A
    /// non-2xx answer (a 401 included when the provider hands back the same
    /// token) is drained, reported to `onFailure` and thrown as
    /// `InferenceError.http`, so every stream fails the same way. The caller
    /// owns and cancels the returned stream.
    func openLineStream(_ req: URLRequest) async throws -> (stream: HTTPLineStream, contentType: String) {
        var req = req
        let first = try await auth.bearerToken(forceRefresh: false)
        req.setValue("Bearer \(first)", forHTTPHeaderField: "Authorization")
        var (stream, status, contentType) = try await startOrCancel(req)

        if status == 401 {
            let body = try await errorBody(stream)
            let fresh = try await auth.bearerToken(forceRefresh: true)
            guard fresh != first else { throw reportedFailure(status, body) }
            req.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            (stream, status, contentType) = try await startOrCancel(req)
        }
        if status == 403, stepUp != nil {
            let error = InferenceError.http(status: status, body: String(try await errorBody(stream).prefix(2000)))
            guard let retry = try await steppedUp(req, after: error) else {
                onFailure?(error)
                throw error
            }
            req = retry
            (stream, status, contentType) = try await startOrCancel(req)
        }
        guard (200..<300).contains(status) else {
            throw reportedFailure(status, try await errorBody(stream))
        }
        return (stream, contentType)
    }

    /// Drains and cancels a refused connect. A cancel during the drain throws
    /// CancellationError: the caller left, so the (cut short) answer is
    /// neither thrown as the API's error nor reported to `onFailure`.
    private func errorBody(_ stream: HTTPLineStream) async throws -> String {
        let body = (try? await stream.drain()) ?? ""
        stream.cancel()
        try Task.checkCancellation()
        return body
    }

    private func startOrCancel(_ req: URLRequest) async throws -> (HTTPLineStream, Int, String) {
        let stream = HTTPLineStream(router: transport.lineRouter)
        do {
            let (status, contentType) = try await stream.start(req)
            return (stream, status, contentType)
        } catch { stream.cancel(); throw error }
    }

    /// The HTTP error for a stream connect the API refused, after `onFailure` saw it.
    private func reportedFailure(_ status: Int, _ body: String) -> InferenceError {
        let error = InferenceError.http(status: status, body: String(body.prefix(2000)))
        onFailure?(error)
        return error
    }

    /// Same scheme, host and port as `baseURL`.
    func carriesAuth(_ req: URLRequest) -> Bool {
        guard let url = req.url else { return false }
        return url.scheme == baseURL.scheme && url.host == baseURL.host && url.port == baseURL.port
    }

    private func sendRetrying(_ req: URLRequest, upload: Data?, retries: Int) async throws -> Data {
        var attempt = 0
        while true {
            do {
                let (data, status) = try await transport.perform(req, upload: upload)
                guard (200..<300).contains(status) else {
                    throw InferenceError.http(status: status, body: String(decoding: data.prefix(2000), as: UTF8.self))
                }
                return data
            } catch InferenceError.transport(let msg) where attempt < retries && !Task.isCancelled {
                attempt += 1
                if ProcessInfo.processInfo.environment["INFERENCE_DEBUG"] != nil {
                    FileHandle.standardError.write(Data("retry \(attempt) after: \(msg)\n".utf8))
                }
            }
        }
    }
}

/// The URLSessions every request goes through: `session` for one-shot calls,
/// `lineRouter` for streams. `.shared` in production; tests build one with
/// stub URLProtocol classes (URLProtocol.registerClass only reaches
/// URLSession.shared on Apple platforms, not the delegate session streams use).
final class HTTPTransport: @unchecked Sendable {
    static let shared = HTTPTransport(session: .shared, lineRouter: .shared)

    let session: URLSession
    let lineRouter: LineSessionRouter

    init(session: URLSession, lineRouter: LineSessionRouter) {
        self.session = session
        self.lineRouter = lineRouter
    }

    convenience init(protocolClasses: [AnyClass]) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = protocolClasses
        self.init(session: URLSession(configuration: config), lineRouter: LineSessionRouter(configuration: config))
    }

    /// One request, any status. Throws `InferenceError.transport` on
    /// connection failure; cancels the URL task on Swift task cancellation.
    func perform(_ req: URLRequest, upload: Data?) async throws -> (Data, Int) {
        if ProcessInfo.processInfo.environment["INFERENCE_DEBUG"] != nil {
            FileHandle.standardError.write(Data("→ \(req.httpMethod ?? "") \(req.url?.absoluteString ?? "") \(upload?.count ?? req.httpBody?.count ?? 0)B\n".utf8))
        }
        let box = TaskBox()
        let session = self.session
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let handler: @Sendable (Data?, URLResponse?, Error?) -> Void = { data, resp, err in
                    if let err { c.resume(throwing: InferenceError.transport(err.localizedDescription)); return }
                    c.resume(returning: (data ?? Data(), (resp as? HTTPURLResponse)?.statusCode ?? 0))
                }
                let task: URLSessionTask = upload.map { session.uploadTask(with: req, from: $0, completionHandler: handler) }
                    ?? session.dataTask(with: req, completionHandler: handler)
                box.task = task
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

/// V3 response envelope.
struct Envelope<T: Decodable>: Decodable {
    let data: T
    let messages: [ResponseMessage]?
}

final class TaskBox: @unchecked Sendable {
    var task: URLSessionTask?
}

/// Envelope for one NDJSON line of a chat stream: bare ChatMessageDTOs are the
/// payload; `{"type":"heartbeat"}`, `{"event":..}` and `{"data":..,"fields":..}`
/// are skipped without a second parse.
struct StreamLine: Decodable {
    let message: ChatMessageDTO?
    private enum Keys: String, CodingKey { case type, event, fields }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if c.contains(.type) || c.contains(.event) || c.contains(.fields) {
            message = nil
        } else {
            message = try ChatMessageDTO(from: decoder)
        }
    }
}

/// Runs `body` in a task feeding the stream; cancels the task when the
/// consumer stops iterating.
func producerStream<T>(_ body: @escaping @Sendable (AsyncThrowingStream<T, Error>.Continuation) async throws -> Void) -> AsyncThrowingStream<T, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try await body(continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

// MARK: - Convenience on generated types

public extension ChatMessageStatus {
    /// Mirrors ChatMessageStatus.IsTerminal() in Go.
    var isTerminal: Bool { self == .ready || self == .failed || self == .cancelled }
}

public extension TaskStatus {
    /// completed, failed, cancelled or rejected.
    var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled || self == .rejected }
}

public extension TaskResultDTO {
    /// URL of a file output. Apps return either a bare URL string or `{"uri": ...}`.
    func fileURL(_ key: String) -> URL? {
        guard let v = output[key] else { return nil }
        if let s = v.stringValue { return URL(string: s) }
        if let s = v["uri"]?.stringValue { return URL(string: s) }
        return nil
    }
}

public extension ChatMessageDTO {
    /// Concatenated text blocks.
    var text: String {
        (content ?? []).filter { $0.type == .text }.compactMap(\.text).joined()
    }
    var errorText: String? {
        (content ?? []).compactMap(\.error).first
    }
}

// MARK: - Text to speech over any TTS app

/// Runs a text-to-speech app and hands back audio. Input key, output key and
/// text limit are read from the app's schemas once (or passed explicitly), so
/// inworld/*, infsh/kokoro-tts and others work without per-app code.
public actor TextToSpeech {
    public struct Spec: Sendable {
        public var inputKey: String
        public var outputKey: String
        public var maxChars: Int
    }

    public let client: InferenceClient
    public let app: String
    /// Extra app inputs sent with every chunk (voice, language, speed, …).
    public let extraInput: [String: JSONValue]
    private var spec: Spec?
    private let overrides: (inputKey: String?, outputKey: String?, maxChars: Int?)

    public init(client: InferenceClient, app: String, extraInput: [String: JSONValue] = [:],
                inputKey: String? = nil, outputKey: String? = nil, maxChars: Int? = nil) {
        self.client = client
        self.app = app
        self.extraInput = extraInput
        overrides = (inputKey, outputKey, maxChars)
    }

    /// Yields one audio file per chunk, in order. The next chunk is submitted
    /// while the current one downloads, so playback of long replies is not
    /// bounded by synthesis latency per chunk.
    public nonisolated func synthesize(_ text: String) -> AsyncThrowingStream<Data, Error> {
        producerStream { continuation in
            let spec = try await self.resolveSpec()
            let chunks = TextToSpeech.chunk(text, max: spec.maxChars)
            var next = chunks.first.map { c in Task { try await self.synthesizeChunk(c, spec: spec) } }
            defer { next?.cancel() }
            for i in chunks.indices {
                guard let current = next else { break }
                next = i + 1 < chunks.count ? Task { try await self.synthesizeChunk(chunks[i + 1], spec: spec) } : nil
                continuation.yield(try await current.value)
            }
        }
    }

    private func synthesizeChunk(_ chunk: String, spec: Spec) async throws -> Data {
        let input = extraInput.merging([spec.inputKey: .string(chunk)]) { _, chunk in chunk }
        let result = try await client.runAppWaiting(ApiAppRunRequest(app: app, input: .object(input)))
        guard let url = result.fileURL(spec.outputKey) else {
            throw InferenceError.transport("\(app) returned no '\(spec.outputKey)' output: \(result.output)")
        }
        return try await client.download(url)
    }

    public func resolveSpec() async throws -> Spec {
        if let spec { return spec }
        var resolved = Spec(inputKey: overrides.inputKey ?? "", outputKey: overrides.outputKey ?? "", maxChars: overrides.maxChars ?? 0)
        if resolved.inputKey.isEmpty || resolved.outputKey.isEmpty || resolved.maxChars == 0 {
            let version = try await client.apps.getByName(app).version
            let input = version?.inputSchema ?? .null
            if resolved.inputKey.isEmpty { resolved.inputKey = TextToSpeech.inputKey(fromSchema: input) }
            if resolved.outputKey.isEmpty { resolved.outputKey = TextToSpeech.outputKey(fromSchema: version?.outputSchema ?? .null) }
            if resolved.maxChars == 0 {
                let limit = input["properties"]?[resolved.inputKey]?["maxLength"]?.doubleValue
                resolved.maxChars = limit.map(Int.init) ?? TextToSpeech.defaultMaxChars
            }
        }
        spec = resolved
        return resolved
    }

    /// Used when the input schema declares no maxLength.
    public static let defaultMaxChars = 1800

    /// `text`, then `prompt`, then `input`, then the first required string
    /// property, then `text`.
    public static func inputKey(fromSchema schema: JSONValue) -> String {
        let props = schema["properties"]?.objectValue ?? [:]
        for candidate in ["text", "prompt", "input"] where props[candidate] != nil {
            return candidate
        }
        for req in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            if props[req]?["type"]?.stringValue == "string" { return req }
        }
        return "text"
    }

    /// `audio` when present, else the first file-typed property, else `audio`.
    public static func outputKey(fromSchema schema: JSONValue) -> String {
        let props = schema["properties"]?.objectValue ?? [:]
        if props["audio"] != nil { return "audio" }
        for (key, prop) in props.sorted(by: { $0.key < $1.key }) where prop["format"]?.stringValue == "file" {
            return key
        }
        return "audio"
    }

    /// Splits on sentence ends, then on whitespace, so no chunk exceeds `max`.
    public static func chunk(_ text: String, max: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > max else { return trimmed.isEmpty ? [] : [trimmed] }
        var pieces: [String] = []
        for s in trimmed.split(omittingEmptySubsequences: true, whereSeparator: { ".!?\n".contains($0) }) {
            let str = String(s).trimmingCharacters(in: .whitespaces)
            if str.count <= max {
                pieces.append(str + ".")
            } else {
                pieces.append(contentsOf: str.split(separator: " ").map(String.init))
            }
        }
        var chunks: [String] = []
        var current = ""
        for piece in pieces {
            if current.count + piece.count + 1 > max, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += current.isEmpty ? piece : " " + piece
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}

// MARK: - Speech to text over any transcription app

/// Uploads audio and runs a transcription app (inworld/speech-to-text,
/// infsh/fast-whisper-large-v3, …). Input key is the first file-typed property
/// of the input schema, output key is `text`; both overridable.
public actor SpeechToText {
    public struct Spec: Sendable {
        public var inputKey: String
        public var outputKey: String
    }

    public let client: InferenceClient
    public let app: String
    /// Extra app inputs (language hint, diarize, …). Formats are per app:
    /// elevenlabs/stt `language_code: "eng"`, inworld `language: "en-US"`,
    /// whisper `language: "english"`.
    public let extraInput: [String: JSONValue]
    private var spec: Spec?
    private let overrides: (inputKey: String?, outputKey: String?)

    public init(client: InferenceClient, app: String, extraInput: [String: JSONValue] = [:],
                inputKey: String? = nil, outputKey: String? = nil) {
        self.client = client
        self.app = app
        self.extraInput = extraInput
        overrides = (inputKey, outputKey)
    }

    /// Upload, run with wait, return the transcript.
    public func transcribe(_ audio: Data, filename: String = "audio.wav", contentType: String = "audio/wav") async throws -> String {
        let spec = try await resolveSpec()
        let file = try await client.files.upload(audio, filename: filename, contentType: contentType)
        let input = extraInput.merging([spec.inputKey: .string(file.uri)]) { _, uri in uri }
        let result = try await client.runAppWaiting(ApiAppRunRequest(app: app, input: .object(input)))
        guard let text = result.output[spec.outputKey]?.stringValue else {
            throw InferenceError.transport("\(app) returned no '\(spec.outputKey)' output: \(result.output)")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func resolveSpec() async throws -> Spec {
        if let spec { return spec }
        var resolved = Spec(inputKey: overrides.inputKey ?? "", outputKey: overrides.outputKey ?? "text")
        if resolved.inputKey.isEmpty {
            let version = try await client.apps.getByName(app).version
            resolved.inputKey = SpeechToText.inputKey(fromSchema: version?.inputSchema ?? .null)
        }
        spec = resolved
        return resolved
    }

    /// `audio` when present, else the first file-typed property, else `audio`.
    public static func inputKey(fromSchema schema: JSONValue) -> String {
        let props = schema["properties"]?.objectValue ?? [:]
        if props["audio"] != nil { return "audio" }
        for (key, prop) in props.sorted(by: { $0.key < $1.key }) where prop["format"]?.stringValue == "file" {
            return key
        }
        return "audio"
    }
}

/// Parses "namespace/name key=value key=value" as typed by a user into an app
/// ref plus extra inputs. Values that parse as numbers or booleans are typed.
public func parseAppSpec(_ text: String) -> (app: String, extraInput: [String: JSONValue]) {
    var parts = text.split(separator: " ").map(String.init)
    guard !parts.isEmpty else { return ("", [:]) }
    let app = parts.removeFirst()
    var extra: [String: JSONValue] = [:]
    for part in parts {
        guard let eq = part.firstIndex(of: "=") else { continue }
        let key = String(part[..<eq]), raw = String(part[part.index(after: eq)...])
        if let b = Bool(raw) { extra[key] = .bool(b) }
        else if let d = Double(raw) { extra[key] = .number(d) }
        else { extra[key] = .string(raw) }
    }
    return (app, extra)
}

// MARK: - Line-oriented HTTP body stream
//
// Delegate based so it works on Linux (no URLSession.bytes there). One shared
// session keeps the connection pool warm across turns; the router hands each
// task's callbacks to the HTTPLineStream that owns it.

final class HTTPLineStream: @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let lineContinuation: AsyncThrowingStream<Data, Error>.Continuation
    private var buffer = Data()
    private var headerContinuation: CheckedContinuation<(Int, String), Error>?
    private var task: URLSessionDataTask?
    private let router: LineSessionRouter

    init(router: LineSessionRouter = .shared) {
        self.router = router
        (lines, lineContinuation) = AsyncThrowingStream.makeStream(of: Data.self)
    }

    /// Starts the request and resolves with (status, content-type) once headers arrive.
    func start(_ request: URLRequest) async throws -> (Int, String) {
        let task = router.session.dataTask(with: request)
        self.task = task
        router.register(self, for: task)
        return try await withCheckedThrowingContinuation { c in
            headerContinuation = c
            task.resume()
        }
    }

    func cancel() { task?.cancel() }

    /// Reads the remaining body as text (error bodies, non-stream answers).
    func drain() async throws -> String {
        var all = Data()
        for try await line in lines { all.append(line) }
        return String(decoding: all, as: UTF8.self)
    }

    fileprivate func didReceive(response: URLResponse) {
        let http = response as? HTTPURLResponse
        let ct = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        headerContinuation?.resume(returning: (http?.statusCode ?? 0, ct))
        headerContinuation = nil
    }

    fileprivate func didReceive(data: Data) {
        buffer.append(data)
        var start = buffer.startIndex
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            var end = nl
            if end > start, buffer[end - 1] == 0x0D { end -= 1 }
            lineContinuation.yield(Data(buffer[start..<end]))
            start = nl + 1
        }
        buffer.removeSubrange(buffer.startIndex..<start)
    }

    fileprivate func didComplete(error: Error?) {
        if let error {
            let err = InferenceError.transport(error.localizedDescription)
            headerContinuation?.resume(throwing: err)
            headerContinuation = nil
            lineContinuation.finish(throwing: err)
        } else {
            if !buffer.isEmpty { lineContinuation.yield(buffer) }
            lineContinuation.finish()
        }
    }
}

final class LineSessionRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = LineSessionRouter()

    private let configuration: URLSessionConfiguration
    private(set) lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

    init(configuration: URLSessionConfiguration = .default) {
        self.configuration = configuration
    }
    private let lock = NSLock()
    private var sinks: [Int: HTTPLineStream] = [:]

    func register(_ sink: HTTPLineStream, for task: URLSessionTask) {
        lock.lock(); defer { lock.unlock() }
        sinks[task.taskIdentifier] = sink
    }

    private func sink(_ task: URLSessionTask, remove: Bool = false) -> HTTPLineStream? {
        lock.lock(); defer { lock.unlock() }
        return remove ? sinks.removeValue(forKey: task.taskIdentifier) : sinks[task.taskIdentifier]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        sink(dataTask)?.didReceive(response: response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        sink(dataTask)?.didReceive(data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        sink(task, remove: true)?.didComplete(error: error)
    }
}

extension InferenceError {
    /// Names the field instead of Foundation's "The data couldn't be read
    /// because it is missing." The envelope's `data.` prefix is dropped.
    init<T>(_ error: DecodingError, reading: T.Type) {
        func path(_ context: DecodingError.Context, _ key: CodingKey? = nil) -> String {
            let keys = context.codingPath + (key.map { [$0] } ?? [])
            var out = ""
            for k in keys {
                if let i = k.intValue { out += "[\(i)]" } else { out += (out.isEmpty ? "" : ".") + k.stringValue }
            }
            return out.hasPrefix("data.") ? String(out.dropFirst(5)) : out == "data" ? "" : out
        }
        let type = String(describing: T.self)
        switch error {
        case .keyNotFound(let key, let context):
            self = .decoding(type: type, path: path(context), reason: "`\(key.stringValue)` missing")
        case .valueNotFound(_, let context):
            self = .decoding(type: type, path: path(context), reason: "null where a value is required")
        case .typeMismatch(let expected, let context):
            self = .decoding(type: type, path: path(context), reason: "not a \(expected)")
        case .dataCorrupted(let context):
            self = .decoding(type: type, path: path(context), reason: context.debugDescription)
        @unknown default:
            self = .decoding(type: type, path: "", reason: String(describing: error))
        }
    }
}
