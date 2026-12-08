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
// - `SandboxFileTransferDTO.run` is added to the generated type by hand
//   (Types.swift), as `SandboxExecRun`, until the models release has it.
//
// Nothing here relies on the API holding a request open: exec starts the
// run and follows it (GET /execs/{id}, then its output), and a file import
// or export follows the run the API answers with. An API that still holds
// those requests answers the same calls without `wait` at once with the
// run, and a transfer with its finished result, so both work.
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
    /// running. Read from `run.status`.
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

public struct SandboxExecOptions: Sendable {
    public var args: [String]?
    public var cwd: String?
    /// KEY=VALUE entries.
    public var env: [String]?
    /// Written to the command's standard input, which is then closed.
    public var stdin: String?
    /// Kill the command after this long (ms).
    public var timeoutMs: Int?
    /// How long `exec` follows it before returning, whole seconds from 1 to
    /// 600. Default 60. The client polls the run; the request is not held.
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

    /// The longest `SandboxExecOptions.waitSeconds`.
    public static let execWaitMax = 600
    /// The bytes of each stream `exec` returns: the last MiB.
    static let execOutputTail = 1 << 20
    /// The most chunks GET /execs/{id}/output answers at once.
    static let outputPageMax = 2000
    /// Seconds between reads of a run being followed: the first wait, and
    /// the longest it doubles up to.
    static var pollFirst: TimeInterval = 0.25
    static var pollMax: TimeInterval = 2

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
    /// `waitSeconds`, default 60): it is started, then its run is polled
    /// until it ends or the wait runs out. Returns the run with the last MiB
    /// of stdout and stderr; `done` is false when it is still running (it
    /// keeps running). The command runs as given, not through a shell.
    public func exec(_ id: String, _ command: String, _ options: SandboxExecOptions = SandboxExecOptions()) async throws -> SandboxExecResult {
        let wait = options.waitSeconds
        guard wait >= 1, wait <= Self.execWaitMax else {
            throw SandboxError("waitSeconds is whole seconds from 1 to \(Self.execWaitMax), not \(wait)")
        }
        let deadline = Date().addingTimeInterval(TimeInterval(wait))
        let started = try await startExec(id, command, options)
        let run = try await follow(started, until: deadline)
        let out = try await output(run.id, keepLast: Self.execOutputTail)
        return SandboxExecResult(run: run, stdout: String(decoding: out["stdout"] ?? Data(), as: UTF8.self),
                                 stderr: String(decoding: out["stderr"] ?? Data(), as: UTF8.self))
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

    /// Reads `run` again until it has ended or `deadline` (if any) passed,
    /// waiting `pollFirst` seconds at first and doubling up to `pollMax`.
    /// Returns the run as last read.
    func follow(_ run: SandboxExecRun, until deadline: Date? = nil) async throws -> SandboxExecRun {
        var run = run
        var delay = Self.pollFirst
        while !run.status.isTerminal {
            var pause = delay
            if let deadline {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { break }
                pause = min(pause, left)
            }
            try await Task.sleep(nanoseconds: UInt64(max(0, pause) * 1_000_000_000))
            run = try await getExec(run.id)
            delay = min(delay * 2, Self.pollMax)
        }
        return run
    }

    /// A run's output so far, by stream ("stdout", "stderr"), read page by
    /// page until a page is short. With `keepLast`, only that many of each
    /// stream's last bytes, starting on a whole character.
    func output(_ runId: String, keepLast: Int? = nil) async throws -> [String: Data] {
        var out: [String: Data] = [:]
        var cut: Set<String> = []
        var after = 0
        while true {
            let page = try await execOutput(runId, afterSeq: after)
            for chunk in page {
                after = max(after, chunk.seq)
                out[chunk.stream, default: Data()].append(chunk.data)
                if let keepLast, let bytes = out[chunk.stream], bytes.count > 2 * keepLast {
                    out[chunk.stream] = Data(bytes.suffix(keepLast))
                    cut.insert(chunk.stream)
                }
            }
            if page.count < Self.outputPageMax { break }
        }
        guard let keepLast else { return out }
        for (stream, bytes) in out where bytes.count > keepLast || cut.contains(stream) {
            var tail = Data(bytes.suffix(keepLast))
            // Drop the rest of a character the cut split.
            while let b = tail.first, b & 0xC0 == 0x80 { tail = Data(tail.dropFirst()) }
            out[stream] = tail
        }
        return out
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
    /// Returns once the box has the file: the API answers with the run that
    /// moves it, which is followed until it ends; a run that did not exit 0
    /// throws `SandboxError` with the reason from its stderr.
    public func importFile(_ id: String, path: String, fileId: String) async throws -> SandboxFileTransferDTO {
        try await settle(startImport(id, path: path, fileId: fileId), "importing")
    }

    /// Have a running sandbox upload the file at an absolute path into a new
    /// platform file of yours; returns once it is uploaded (the run that
    /// moves it followed as in `importFile`). `downloadUrl` fetches it until
    /// 15 minutes after the export started.
    public func exportFile(_ id: String, path: String) async throws -> SandboxFileTransferDTO {
        try await settle(startExport(id, path: path), "exporting")
    }

    private func startImport(_ id: String, path: String, fileId: String) async throws -> SandboxFileTransferDTO {
        try await startTransfer(path, "importing", client.request(
            "sandboxes/\(id)/files/import", body: SandboxFileImportRequest(path: path, fileId: fileId)))
    }

    private func startExport(_ id: String, path: String) async throws -> SandboxFileTransferDTO {
        try await startTransfer(path, "exporting", client.request(
            "sandboxes/\(id)/files/export", body: SandboxFileExportRequest(path: path)))
    }

    /// Sends a transfer. The API answers with its run to follow; an API that
    /// holds the request answers the finished transfer (a file, no run), or,
    /// when it failed after answering 200, a body that is neither.
    private func startTransfer(_ path: String, _ what: String, _ req: URLRequest) async throws -> SandboxFileTransferDTO {
        let data = try await client.send(req)
        guard let t = try? client.decode(data) as SandboxFileTransferDTO, t.run != nil || t.file != nil else {
            let body = String(decoding: data.prefix(2000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SandboxError("\(what) \(path) failed: \(body.isEmpty ? "the API answered no transfer" : body)")
        }
        return t
    }

    /// Follows a transfer's run until it ends. Exited 0 is done; any other
    /// end throws `SandboxError` naming the path, how it ended and its
    /// stderr. No run: done already.
    private func settle(_ t: SandboxFileTransferDTO, _ what: String) async throws -> SandboxFileTransferDTO {
        guard let started = t.run else { return t }
        let run = try await follow(started)
        var done = t
        done.run = run
        if run.status == .exited && run.exitCode == 0 { return done }
        let how = run.status == .exited ? "exited with code \(run.exitCode.map { String($0) } ?? "?")" : "was \(run.status.rawValue)"
        // The transfer scripts print why they failed on stderr.
        let tail: Data? = try? await output(run.id, keepLast: 4096)["stderr"]
        let stderr = tail.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let reason: String? = !stderr.isEmpty ? stderr : run.error.flatMap { $0.isEmpty ? nil : $0 }
        throw SandboxError("\(what) \(t.path.isEmpty ? "the file" : t.path) failed: the transfer \(how)\(reason.map { ": \($0)" } ?? "")")
    }

    /// Read a file from a running sandbox. It goes through your file storage
    /// (an export, then a download once the export's run has exited 0); the
    /// storage copy is deleted after.
    public func readFile(_ id: String, path: String) async throws -> Data {
        let started = try await startExport(id, path: path)
        let result: Result<Data, Error>
        do {
            let t = try await settle(started, "exporting")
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
        if let fileId = started.file?.id, !fileId.isEmpty {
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
    /// as large as one upload; the storage copy is deleted once the import's
    /// run has ended. When the run cannot be followed to its end (a network
    /// error, a cancel), the copy is kept, since the box may still be
    /// reading it. Storage takes no empty upload: make an empty file with
    /// `exec` (`touch`).
    public func writeFile(_ id: String, path: String, data: Data) async throws -> SandboxFileTransferDTO {
        guard !data.isEmpty else {
            throw SandboxError("\(path): an empty file is not uploaded; make it with exec(\"touch\")")
        }
        let name = path.split(separator: "/").last.map(String.init) ?? "file"
        let file = try await client.files.upload(data, filename: name, contentType: "application/octet-stream")
        let started: SandboxFileTransferDTO
        do {
            started = try await startImport(id, path: path, fileId: file.id)
        } catch {
            // No run started, or a held import that has ended.
            try? await client.files.delete(file.id)
            throw error
        }
        do {
            let done = try await settle(started, "importing")
            try? await client.files.delete(file.id)
            return done
        } catch let error as SandboxError {
            // The run ended without the file.
            try? await client.files.delete(file.id)
            throw error
        }
    }

    /// Write a UTF-8 text file on a running sandbox (see `writeFile(_:path:data:)`).
    public func writeFile(_ id: String, path: String, text: String) async throws -> SandboxFileTransferDTO {
        try await writeFile(id, path: path, data: Data(text.utf8))
    }

    // MARK: Logins (egress grants)

    /// GET /sandboxes/{id}/grants: the sandbox's logins, each provider with
    /// its mode and state. An asked grant carries `interruptId`, the owner's
    /// open ask.
    public func listGrants(_ id: String) async throws -> [EgressGrantDTO] {
        let grants: [EgressGrantDTO]? = try await client.decode(client.send(client.request("sandboxes/\(id)/grants", method: "GET")))
        return grants ?? []
    }

    /// POST /sandboxes/{id}/grants: add logins to a sandbox made already, in
    /// the shape create takes. Owner only. A running box gets them without a
    /// restart. Returns the sandbox's grants of them.
    public func addGrants(_ id: String, _ credentials: [SandboxCredential]) async throws -> [EgressGrantDTO] {
        let grants: [EgressGrantDTO]? = try await client.decode(client.send(
            client.request("sandboxes/\(id)/grants", body: AddSandboxGrantsBody(credentials: credentials))))
        return grants ?? []
    }

    /// DELETE /sandboxes/{id}/grants/{provider}: take a provider's login (its
    /// slug) away from a sandbox. Owner only. Returns the ended grant.
    public func revokeGrant(_ id: String, provider: String) async throws -> EgressGrantDTO {
        try await client.decode(client.send(client.request("sandboxes/\(id)/grants/\(provider)", method: "DELETE")))
    }

    /// POST /sandboxes/{id}/grants/requests: ask the sandbox's owner for a
    /// provider's login. Only with the sandbox's own token (from inside the
    /// box); it never grants. Returns the grant: allowed when the box has
    /// the login already, asked (with `interruptId`) while the owner decides.
    /// Asking again while an ask is open returns the same one.
    public func requestGrant(_ id: String, provider: String) async throws -> EgressGrantDTO {
        try await client.decode(client.send(
            client.request("sandboxes/\(id)/grants/requests", body: SandboxGrantRequestBody(provider: provider))))
    }

    /// GET /sandboxes/limits: what the team may run now, and the sizes one sandbox may ask for.
    public func limits() async throws -> SandboxLimitsDTO {
        try await client.decode(client.send(client.request("sandboxes/limits", method: "GET")))
    }

    private func filesRequest(_ id: String, _ path: String, method: String) -> URLRequest {
        client.request("sandboxes/\(id)/files", method: method, query: [URLQueryItem(name: "path", value: path)])
    }
}

// TODO(models): the generated AddSandboxGrantsRequest and
// SandboxGrantRequestBody once the models release exports them to the SDKs.
struct AddSandboxGrantsBody: Encodable {
    let credentials: [SandboxCredential]
}

struct SandboxGrantRequestBody: Encodable {
    let provider: String
}

public extension InferenceClient {
    var sandboxes: SandboxesAPI { SandboxesAPI(self) }
}
