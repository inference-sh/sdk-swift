// Mirrors js/sdk-js/src/api/sandboxes.ts. Access as `client.sandboxes`.
// The handle built on it (`Sandbox`, `client.sandboxes.create(name:)`) is in
// Sandbox.swift.
//
// Divergences from JS, beyond the Response<T> unwrap shared by every API
// struct here (see ChatsAPI.swift):
// - The exec run types (`SandboxExecRun`, `ExecRunStatus`) are declared
//   here: the models release the generated Types.swift follows does not
//   carry ExecRunDTO yet (the JS file has the same TODO).
// - SandboxesAPI always reaches the files API through its client, so the
//   JS refusal of readFile/writeFile on a bare SandboxesAPI has no case here.
// - The kept remote ids live on the client (`sandboxRemoteIds`), shared by
//   its copies, since `client.sandboxes` is a new value on every access.
// - `SandboxExecOptions.stdin` is added (ExecRunCreateRequest.stdin).
// - Errors JS throws as Error / RangeError are `SandboxError`.
// - startExec, getExec, execOutput, killExec and rememberRemote follow the
//   JS handle's additions to SandboxesAPI (sdk-js#839).
//
// Scopes: reads need `sandboxes:read`, writes `sandboxes:write`; exec
// needs `remotes:execute` (go/api routes.go).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// TODO(models): use the generated types once the models release carries them.

/// Where an exec run stands (go/models ExecRunStatus).
public struct ExecRunStatus: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Waiting for one of its remote's running slots.
    public static let queued = ExecRunStatus(rawValue: "queued")
    /// Given a slot and sent; the host's ack not yet in.
    public static let pending = ExecRunStatus(rawValue: "pending")
    /// The host took it; output is streaming.
    public static let running = ExecRunStatus(rawValue: "running")
    /// The process ended; `exitCode` is set.
    public static let exited = ExecRunStatus(rawValue: "exited")
    /// Terminated by a signal, its timeout or a cancel.
    public static let killed = ExecRunStatus(rawValue: "killed")
    /// The host refused to run it.
    public static let denied = ExecRunStatus(rawValue: "denied")

    /// A run's statuses once it has finished.
    public var isTerminal: Bool { self == .exited || self == .killed || self == .denied }
}

/// One command run on a remote (the API's ExecRunDTO, the fields read here).
public struct SandboxExecRun: Codable, Sendable {
    public var id: String
    public var remoteId: String?
    public var command: String?
    public var args: [String]?
    public var cwd: String?
    public var status: ExecRunStatus
    public var exitCode: Int?
    public var error: String?
    public var timedOut: Bool?
    public var startedAt: String?
    public var endedAt: String?
    public var durationMs: Int?
    /// The seq of the run's last output chunk.
    public var lastSeq: Int?
    /// The run printed more than its output budget; the chunks past it were not kept.
    public var outputTruncated: Bool?

    public init(id: String, status: ExecRunStatus, remoteId: String? = nil, command: String? = nil,
                args: [String]? = nil, cwd: String? = nil, exitCode: Int? = nil, error: String? = nil,
                timedOut: Bool? = nil, startedAt: String? = nil, endedAt: String? = nil,
                durationMs: Int? = nil, lastSeq: Int? = nil, outputTruncated: Bool? = nil) {
        self.id = id
        self.status = status
        self.remoteId = remoteId
        self.command = command
        self.args = args
        self.cwd = cwd
        self.exitCode = exitCode
        self.error = error
        self.timedOut = timedOut
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.durationMs = durationMs
        self.lastSeq = lastSeq
        self.outputTruncated = outputTruncated
    }

    enum CodingKeys: String, CodingKey {
        case id, command, args, cwd, status, error
        case remoteId = "remote_id"
        case exitCode = "exit_code"
        case timedOut = "timed_out"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMs = "duration_ms"
        case lastSeq = "last_seq"
        case outputTruncated = "output_truncated"
    }
}

/// The result of `SandboxesAPI.exec`: the run, and the last MiB of each stream.
public struct SandboxExecResult: Sendable {
    public var run: SandboxExecRun
    /// false: the command was still running when the wait ran out; it keeps
    /// running. Read from `run.status` (the API answers no `done`).
    public var done: Bool
    public var stdout: String
    public var stderr: String

    public init(run: SandboxExecRun, stdout: String, stderr: String) {
        self.run = run
        self.done = run.status.isTerminal
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// The body under a waited dispatch (the API's ExecRunWaitDTO).
struct ExecRunWait: Decodable {
    let run: SandboxExecRun
    let stdout: String?
    let stderr: String?
}

public struct SandboxExecOptions: Sendable {
    public var args: [String]?
    public var cwd: String?
    /// KEY=VALUE entries.
    public var env: [String]?
    /// Written to the command's standard input, which is then closed.
    public var stdin: String?
    /// Kill the command after this long (ms).
    public var timeoutMs: Int?
    /// How long to wait for it to finish, whole seconds from 1 to 600. Default 60.
    public var waitSeconds: Int

    public init(args: [String]? = nil, cwd: String? = nil, env: [String]? = nil, stdin: String? = nil,
                timeoutMs: Int? = nil, waitSeconds: Int = 60) {
        self.args = args
        self.cwd = cwd
        self.env = env
        self.stdin = stdin
        self.timeoutMs = timeoutMs
        self.waitSeconds = waitSeconds
    }
}

/// POST /remotes/{id}/execs (the API's ExecRunCreateRequest).
struct ExecRunCreateBody: Encodable {
    let command: String
    let args: [String]?
    let cwd: String?
    let env: [String]?
    let stdin: String?
    let timeoutMs: Int?

    init(_ command: String, _ o: SandboxExecOptions) {
        self.command = command
        self.args = o.args
        self.cwd = o.cwd
        self.env = o.env
        self.stdin = o.stdin
        self.timeoutMs = o.timeoutMs
    }

    enum CodingKeys: String, CodingKey {
        case command, args, cwd, env, stdin
        case timeoutMs = "timeout_ms"
    }
}

/// One sequenced chunk of a run's output (the API's ExecRunOutputDTO).
public struct SandboxExecOutput: Codable, Sendable {
    public var seq: Int
    /// "stdout" or "stderr".
    public var stream: String
    public var data: Data

    public init(seq: Int, stream: String, data: Data) {
        self.seq = seq
        self.stream = stream
        self.data = data
    }
}

/// Any failure of the sandbox API and handle besides the API's own
/// `InferenceError` (which the handle wraps in one: `cause`, `statusCode`).
open class SandboxError: Error, LocalizedError, @unchecked Sendable {
    public let message: String
    /// The HTTP status, when the API refused the call.
    public let statusCode: Int?
    /// The underlying error, if any.
    public let cause: Error?

    public init(_ message: String, statusCode: Int? = nil, cause: Error? = nil) {
        self.message = message
        self.statusCode = statusCode
        self.cause = cause
    }

    public var errorDescription: String? { message }
}

/// A command that did not exit 0, thrown by `CommandResult.check`.
public final class CommandError: SandboxError, @unchecked Sendable {
    public let result: CommandResult

    public init(_ result: CommandResult) {
        self.result = result
        let how = result.timedOut ? "timed out"
            : result.run.status == .exited ? "exited with code \(result.exitCode)"
            : "was \(result.run.status.rawValue)"
        let tail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false).suffix(5).joined(separator: "\n")
        super.init("command \(how)\(tail.isEmpty ? "" : ": \(tail)")")
    }
}

/// Each sandbox's remote id, as exec last found it.
final class SandboxRemoteIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String: String] = [:]

    subscript(id: String) -> String? {
        get { lock.lock(); defer { lock.unlock() }; return ids[id] }
        set { lock.lock(); defer { lock.unlock() }; ids[id] = newValue }
    }
}

/// A sandbox is a box on one of our engines that runs belt and connects back
/// as a remote. The owner sets what it should be (running, stopped,
/// deleted); start, stop and delete answer at once and the status follows.
public struct SandboxesAPI: Sendable {
    let client: InferenceClient
    init(_ client: InferenceClient) { self.client = client }

    /// The longest `SandboxExecOptions.waitSeconds` the API holds a request.
    public static let execWaitMax = 600

    /// POST /sandboxes/list: the caller's sandboxes, cursor-paginated.
    public func list(_ params: CursorListRequest? = nil) async throws -> CursorListResponse<SandboxDTO> {
        try await client.cursorList("sandboxes/list", params)
    }

    /// GET /sandboxes/{id}.
    public func get(_ id: String) async throws -> SandboxDTO {
        try await client.decode(client.send(client.request("sandboxes/\(id)", method: "GET")))
    }

    /// POST /sandboxes. Sizes left out take the defaults; it starts on its own.
    /// `create(name:...)` returns a `Sandbox` handle that waits until it runs.
    public func create(_ data: CreateSandboxRequest) async throws -> SandboxDTO {
        try await client.decode(client.send(client.request("sandboxes", body: data)))
    }

    /// POST /sandboxes/{id}/start: start a stopped sandbox. Its remote is the same.
    public func start(_ id: String) async throws -> SandboxDTO {
        try await client.decode(client.send(client.request("sandboxes/\(id)/start")))
    }

    /// POST /sandboxes/{id}/stop. The record and its remote stay. A plain
    /// stop lets running commands finish, for up to 2 minutes, and refuses
    /// new ones meanwhile; `force: true` stops it at once, ending them.
    public func stop(_ id: String, force: Bool = false) async throws -> SandboxDTO {
        client.sandboxRemoteIds[id] = nil
        // A plain stop sends no body.
        // TODO: use the generated StopSandboxRequest once Types.swift has it.
        var req = client.request("sandboxes/\(id)/stop")
        if force { req = try client.request("sandboxes/\(id)/stop", body: ["force": true]) }
        return try await client.decode(client.send(req))
    }

    /// DELETE /sandboxes/{id}: stop it, then remove the record and its remote.
    public func delete(_ id: String) async throws {
        client.sandboxRemoteIds[id] = nil
        _ = try await client.send(client.request("sandboxes/\(id)", method: "DELETE"))
    }

    /// Run a command on a running sandbox and wait for it (up to
    /// `waitSeconds`, default 60). Returns the run with the last MiB of
    /// stdout and stderr; `done` is false when it is still running. The
    /// command runs as given, not through a shell.
    public func exec(_ id: String, _ command: String, _ options: SandboxExecOptions = SandboxExecOptions()) async throws -> SandboxExecResult {
        let wait = options.waitSeconds
        // 0 would answer the bare run, not a result: the API waits only for 1 or more.
        guard wait >= 1, wait <= Self.execWaitMax else {
            throw SandboxError("waitSeconds is whole seconds from 1 to \(Self.execWaitMax), not \(wait)")
        }
        return try await onRemote(id) { remoteId in
            let req = try client.request("remotes/\(remoteId)/execs", body: ExecRunCreateBody(command, options))
            let res: ExecRunWait = try await client.decode(client.send(withQuery(req, [URLQueryItem(name: "wait", value: String(wait))])))
            return SandboxExecResult(run: res.run, stdout: res.stdout ?? "", stderr: res.stderr ?? "")
        }
    }

    /// Start a command on a running sandbox and return at once: the run.
    /// Follow it with `getExec` and `execOutput`; end it with `killExec`.
    /// `options.waitSeconds` is not read.
    public func startExec(_ id: String, _ command: String, _ options: SandboxExecOptions = SandboxExecOptions()) async throws -> SandboxExecRun {
        try await onRemote(id) { remoteId in
            try await client.decode(client.send(client.request("remotes/\(remoteId)/execs", body: ExecRunCreateBody(command, options))))
        }
    }

    /// GET /execs/{id}: a run, its status and, once it has ended, its exit code.
    public func getExec(_ runId: String) async throws -> SandboxExecRun {
        try await client.decode(client.send(client.request("execs/\(runId)", method: "GET")))
    }

    /// GET /execs/{id}/output?after_seq=N: the run's output chunks after seq
    /// `afterSeq` (0 for all), in order, at most 2000 per call.
    public func execOutput(_ runId: String, afterSeq: Int = 0) async throws -> [SandboxExecOutput] {
        let chunks: [SandboxExecOutput]? = try await client.decode(client.send(client.request(
            "execs/\(runId)/output", method: "GET", query: [URLQueryItem(name: "after_seq", value: String(afterSeq))])))
        return chunks ?? []
    }

    /// POST /execs/{id}/signal: kill a running command.
    public func killExec(_ runId: String) async throws {
        _ = try await client.send(client.request("execs/\(runId)/signal"))
    }

    /// Keep `remoteId` as the sandbox's remote for the next exec.
    public func rememberRemote(_ id: String, _ remoteId: String) {
        client.sandboxRemoteIds[id] = remoteId
    }

    /// Calls `body` with the sandbox's kept remote id; when that remote went
    /// away or is not connected (404, 409), looks the sandbox up once again.
    private func onRemote<T>(_ id: String, _ body: (String) async throws -> T) async throws -> T {
        if let cached = client.sandboxRemoteIds[id] {
            do {
                return try await body(cached)
            } catch InferenceError.http(let status, _) where status == 404 || status == 409 {
                client.sandboxRemoteIds[id] = nil
            }
        }
        let looked = try await remoteId(id)
        return try await body(looked)
    }

    /// The remote of a running sandbox, looked up and kept for the next exec.
    private func remoteId(_ id: String) async throws -> String {
        let sandbox = try await get(id)
        guard sandbox.status == .running else {
            throw SandboxError("sandbox \(id) is \(sandbox.status.rawValue), not running; start it first")
        }
        guard let remoteId = sandbox.remoteId, !remoteId.isEmpty else {
            throw SandboxError("sandbox \(id) has no remote yet; wait until it is running")
        }
        client.sandboxRemoteIds[id] = remoteId
        return remoteId
    }

    /// GET /sandboxes/{id}/files?path=: the directory at an absolute path on a running sandbox.
    public func listFiles(_ id: String, path: String) async throws -> [SandboxFileEntry] {
        try await client.decode(client.send(filesRequest(id, path, method: "GET")))
    }

    /// DELETE /sandboxes/{id}/files?path=: a file (not a directory) on a running sandbox.
    public func deleteFile(_ id: String, path: String) async throws {
        _ = try await client.send(filesRequest(id, path, method: "DELETE"))
    }

    /// Have a running sandbox download a platform file (see `files.upload`)
    /// to an absolute path. The bytes go from storage to the box directly.
    public func importFile(_ id: String, path: String, fileId: String) async throws -> SandboxFileTransferDTO {
        try await client.decode(client.send(client.request(
            "sandboxes/\(id)/files/import", body: SandboxFileImportRequest(path: path, fileId: fileId))))
    }

    /// Have a running sandbox upload the file at an absolute path into a new
    /// platform file of yours; `downloadUrl` fetches it for 15 minutes.
    public func exportFile(_ id: String, path: String) async throws -> SandboxFileTransferDTO {
        try await client.decode(client.send(client.request(
            "sandboxes/\(id)/files/export", body: SandboxFileExportRequest(path: path))))
    }

    /// Read a file from a running sandbox. It goes through your file storage
    /// (an export, then a download); the storage copy is deleted after.
    public func readFile(_ id: String, path: String) async throws -> Data {
        let t = try await exportFile(id, path: path)
        let result: Result<Data, Error>
        do {
            guard let s = t.downloadUrl, let url = URL(string: s) else {
                throw InferenceError.transport("the export of \(path) returned no download URL")
            }
            do {
                result = .success(try await client.download(url))
            } catch InferenceError.http(let status, _) {
                throw InferenceError.transport("downloading \(path) from storage: HTTP \(status)")
            }
        } catch {
            result = .failure(error)
        }
        if let fileId = t.file?.id, !fileId.isEmpty {
            try? await client.files.delete(fileId)
        }
        return try result.get()
    }

    /// Read a UTF-8 text file from a running sandbox; a leading BOM is kept.
    public func readTextFile(_ id: String, path: String) async throws -> String {
        String(decoding: try await readFile(id, path: path), as: UTF8.self)
    }

    /// Write a file on a running sandbox, making its directory. It goes
    /// through your file storage (an upload, then an import), so it can be
    /// as large as one upload; the storage copy is deleted after. Storage
    /// takes no empty upload: make an empty file with `exec` (`touch`).
    public func writeFile(_ id: String, path: String, data: Data) async throws -> SandboxFileTransferDTO {
        guard !data.isEmpty else {
            throw SandboxError("\(path): an empty file is not uploaded; make it with exec(\"touch\")")
        }
        let name = path.split(separator: "/").last.map(String.init) ?? "file"
        let file = try await client.files.upload(data, filename: name, contentType: "application/octet-stream")
        let result: Result<SandboxFileTransferDTO, Error>
        do {
            result = .success(try await importFile(id, path: path, fileId: file.id))
        } catch {
            result = .failure(error)
        }
        try? await client.files.delete(file.id)
        return try result.get()
    }

    /// Write a UTF-8 text file on a running sandbox (see `writeFile(_:path:data:)`).
    public func writeFile(_ id: String, path: String, text: String) async throws -> SandboxFileTransferDTO {
        try await writeFile(id, path: path, data: Data(text.utf8))
    }

    /// GET /sandboxes/limits: what the team may run now, and the sizes one sandbox may ask for.
    public func limits() async throws -> SandboxLimitsDTO {
        try await client.decode(client.send(client.request("sandboxes/limits", method: "GET")))
    }

    private func filesRequest(_ id: String, _ path: String, method: String) -> URLRequest {
        client.request("sandboxes/\(id)/files", method: method, query: [URLQueryItem(name: "path", value: path)])
    }

    /// `req` with query items, encoded as `request(_:method:query:)` does.
    private func withQuery(_ req: URLRequest, _ query: [URLQueryItem]) -> URLRequest {
        var req = req
        if let url = req.url, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.queryItems = query
            req.url = comps.url ?? url
        }
        return req
    }
}

public extension InferenceClient {
    var sandboxes: SandboxesAPI { SandboxesAPI(self) }
}
