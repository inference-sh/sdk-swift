// The sandbox handle: request a sandbox and run things on it in a few
// lines. Built on the id-based SandboxesAPI (SandboxesAPI.swift). Mirrors
// js/sdk-js src/api/sandbox.ts (sdk-js#839) so the SDKs behave the same.
//
//     let sb = try await client.sandboxes.create(name: "build", vcpus: 2)
//     let r = try await sb.run("ls -la")      // r.stdout, r.exitCode, r.ok
//     try await sb.files.write("/work/a.py", "print(1)")
//     try await sb.stop()
//
// Divergences from JS: Swift has no async dispose, so `await using` is
// `client.sandboxes.withSandbox { sb in ... }`; `run(..., background: true)`
// is `spawn` (a different return type than `run`); `Result` is
// `CommandResult` (Swift.Result is taken).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A finished command.
public struct CommandResult: Sendable {
    public var stdout: String
    public var stderr: String
    /// The run as the API reports it.
    public var run: SandboxExecRun

    public init(run: SandboxExecRun, stdout: String, stderr: String) {
        self.run = run
        self.stdout = stdout
        self.stderr = stderr
    }

    /// The command's exit code; -1 when it was killed or never ran.
    public var exitCode: Int { run.status == .exited ? run.exitCode ?? -1 : -1 }
    /// It exited 0.
    public var ok: Bool { run.status == .exited && exitCode == 0 }
    /// It was killed for running past its timeout.
    public var timedOut: Bool { run.timedOut == true }

    /// Throws `CommandError` unless `ok`; returns the result otherwise.
    @discardableResult
    public func check() throws -> CommandResult {
        guard ok else { throw CommandError(self) }
        return self
    }
}

/// One piece of a background command's output, in the order it was written.
public struct SandboxOutputChunk: Sendable {
    /// "stdout" or "stderr".
    public var stream: String
    public var text: String
}

/// Decodes a run's chunks into text per stream, keeping a character split
/// across chunks whole.
struct OutputDecoder {
    private var pending: [String: Data] = [:]

    mutating func decode(_ chunk: SandboxExecOutput) -> String {
        var bytes = (pending[chunk.stream] ?? Data()) + chunk.data
        // Hold back an incomplete UTF-8 sequence at the end.
        var cut = bytes.count
        var i = bytes.count - 1
        var back = 0
        while i >= 0, back < 4 {
            let b = bytes[bytes.startIndex + i]
            if b & 0xC0 != 0x80 {
                let need = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
                if need > back + 1 { cut = i }
                break
            }
            i -= 1
            back += 1
        }
        pending[chunk.stream] = Data(bytes[(bytes.startIndex + cut)...])
        bytes = Data(bytes[..<(bytes.startIndex + cut)])
        return String(decoding: bytes, as: UTF8.self)
    }
}

private func wrap(_ error: Error, _ what: String) -> Error {
    if error is SandboxError || error is CancellationError { return error }
    if let e = error as? InferenceError {
        var status: Int?
        if case .http(let s, _) = e { status = s }
        return SandboxError("\(what): \(e.localizedDescription)", statusCode: status, cause: e)
    }
    return SandboxError("\(what): \(error.localizedDescription)", cause: error)
}

private func call<T>(_ what: String, _ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch { throw wrap(error, what) }
}

private func sleep(seconds: TimeInterval) async throws {
    try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
}

/// The client made from the environment: INFERENCE_API_KEY and, if set,
/// INFERENCE_API_BASE_URL.
private func environmentClient() throws -> InferenceClient {
    let env = ProcessInfo.processInfo.environment
    guard let key = env["INFERENCE_API_KEY"], !key.isEmpty else {
        throw SandboxError("set INFERENCE_API_KEY, or pass a client: Sandbox.create(client: client)")
    }
    if let base = env["INFERENCE_API_BASE_URL"], !base.isEmpty, let url = URL(string: base) {
        return InferenceClient(baseURL: url, apiKey: key)
    }
    return InferenceClient(apiKey: key)
}

/// A command string runs through `sh -c`; an array runs as given (program, then args).
private func execOptions(_ argv: [String], cwd: String?, env: [String: String]?, stdin: String?,
                         timeout: TimeInterval?) throws -> (String, SandboxExecOptions) {
    guard let program = argv.first else { throw SandboxError("run needs a command") }
    if let timeout, !(timeout > 0) { throw SandboxError("timeout is seconds above 0, not \(timeout)") }
    return (program, SandboxExecOptions(
        args: Array(argv.dropFirst()), cwd: cwd,
        env: env.map { $0.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } },
        stdin: stdin, timeoutMs: timeout.map { Int(($0 * 1000).rounded(.up)) }))
}

private func shell(_ command: String) -> [String] { ["sh", "-c", command] }

/// A command running in the background: follow its output, kill it, or wait for it.
public struct SandboxProcess: Sendable {
    let api: SandboxesAPI
    /// The run's id.
    public let id: String

    init(_ api: SandboxesAPI, _ id: String) {
        self.api = api
        self.id = id
    }

    /// Its stdout and stderr as written, from the start, until it ends.
    /// Each call reads from the start again.
    public func output() -> AsyncThrowingStream<SandboxOutputChunk, Error> {
        let api = self.api, id = self.id
        return producerStream { continuation in
            var decoder = OutputDecoder()
            var after = 0
            while true {
                let chunks = try await call("reading output") { try await api.execOutput(id, afterSeq: after) }
                for c in chunks {
                    after = max(after, c.seq)
                    let text = decoder.decode(c)
                    if !text.isEmpty { continuation.yield(SandboxOutputChunk(stream: c.stream, text: text)) }
                }
                if !chunks.isEmpty { continue }
                let run = try await call("reading the run") { try await api.getExec(id) }
                if run.status.isTerminal {
                    // Chunks written just before it ended may land after the empty read.
                    let rest = try await call("reading output") { try await api.execOutput(id, afterSeq: after) }
                    for c in rest {
                        let text = decoder.decode(c)
                        if !text.isEmpty { continuation.yield(SandboxOutputChunk(stream: c.stream, text: text)) }
                    }
                    return
                }
                try await sleep(seconds: Sandbox.pollInterval)
            }
        }
    }

    /// Kill the command.
    public func kill() async throws {
        try await call("killing the command") { try await api.killExec(id) }
    }

    /// The run as it is now.
    public func refresh() async throws -> SandboxExecRun {
        try await call("reading the run") { try await api.getExec(id) }
    }

    /// Wait for it to end and return its whole output.
    public func wait() async throws -> CommandResult {
        try await finish(refresh())
    }

    /// Follows `run` (this process's run as last read) until it ends, then
    /// reads its whole output.
    func finish(_ run: SandboxExecRun) async throws -> CommandResult {
        let api = self.api, id = self.id
        let ended = try await call("reading the run") { try await api.follow(run) }
        let out = try await call("reading output") { try await api.output(id) }
        return CommandResult(run: ended, stdout: String(decoding: out["stdout"] ?? Data(), as: UTF8.self),
                             stderr: String(decoding: out["stderr"] ?? Data(), as: UTF8.self))
    }
}

/// Files on a running sandbox. Paths are absolute.
public struct SandboxFiles: Sendable {
    let sandbox: Sandbox

    /// The file's bytes.
    public func read(_ path: String) async throws -> Data {
        try await sandbox.ready()
        return try await call("reading \(path)") { try await sandbox.api.readFile(sandbox.id, path: path) }
    }

    /// The file as UTF-8 text.
    public func readText(_ path: String) async throws -> String {
        try await sandbox.ready()
        return try await call("reading \(path)") { try await sandbox.api.readTextFile(sandbox.id, path: path) }
    }

    /// Write the file as UTF-8, making its directory.
    public func write(_ path: String, _ text: String) async throws {
        try await write(path, Data(text.utf8))
    }

    /// Write the file, making its directory.
    public func write(_ path: String, _ data: Data) async throws {
        try await sandbox.ready()
        if data.isEmpty {
            // Storage takes no empty upload: make the empty file on the box.
            try await sandbox.run(["sh", "-c", #"mkdir -p "$(dirname "$1")" && : > "$1""#, "sh", path]).check()
            return
        }
        _ = try await call("writing \(path)") { try await sandbox.api.writeFile(sandbox.id, path: path, data: data) }
    }

    /// The entries of a directory.
    public func list(_ path: String) async throws -> [SandboxFileEntry] {
        try await sandbox.ready()
        return try await call("listing \(path)") { try await sandbox.api.listFiles(sandbox.id, path: path) }
    }

    /// Delete a file (not a directory).
    public func delete(_ path: String) async throws {
        try await sandbox.ready()
        try await call("deleting \(path)") { try await sandbox.api.deleteFile(sandbox.id, path: path) }
    }
}

/// The sandbox's logins (its egress grants). The owner adds and revokes
/// them; the box itself can only ask for one (`request`). None of these
/// wait for the sandbox to run.
public struct SandboxCredentials: Sendable {
    let sandbox: Sandbox

    /// Every grant: provider, mode, state; an asked one carries `interruptId`.
    public func list() async throws -> [EgressGrantDTO] {
        try await call("listing logins") { try await sandbox.api.listGrants(sandbox.id) }
    }

    /// Add logins, in the shape create takes (`SandboxCredential(slug:mode:)`;
    /// `.sandboxCredentialAsk` gives it on first use, once approved). A
    /// running box gets them without a restart. Owner only.
    @discardableResult
    public func add(_ credentials: [SandboxCredential]) async throws -> [EgressGrantDTO] {
        guard !credentials.isEmpty else {
            throw SandboxError("add needs a login: a provider slug or SandboxCredential(slug:mode:)")
        }
        return try await call("adding logins") { try await sandbox.api.addGrants(sandbox.id, credentials) }
    }

    /// Add providers' logins by slug, all with `mode` (default auto).
    @discardableResult
    public func add(_ slugs: String..., mode: SandboxCredentialMode? = nil) async throws -> [EgressGrantDTO] {
        try await add(slugs.map { SandboxCredential(slug: $0, mode: mode) })
    }

    /// Take a provider's login away from the sandbox. Owner only.
    @discardableResult
    public func revoke(_ provider: String) async throws -> EgressGrantDTO {
        try await call("revoking \(provider)") { try await sandbox.api.revokeGrant(sandbox.id, provider: provider) }
    }

    /// Ask the owner for a provider's login. Works only with the sandbox's
    /// own token (inside the box); it never grants. The answer is asked (with
    /// `interruptId`) while the owner decides, allowed if the box has it.
    public func request(_ provider: String) async throws -> EgressGrantDTO {
        try await call("requesting \(provider)") { try await sandbox.api.requestGrant(sandbox.id, provider: provider) }
    }
}

/// A sandbox: a box on our engines you run commands on. Make one with
/// `client.sandboxes.create` (or `Sandbox.create`), find one with
/// `Sandbox.get` or `Sandbox.list`. Without a client these use
/// INFERENCE_API_KEY.
public final class Sandbox: @unchecked Sendable {
    /// How often `ready` and `SandboxProcess.output` poll, in seconds. A
    /// command's run is polled from 250 ms, backing off to 2 s.
    public static var pollInterval: TimeInterval = 1
    /// Seconds `create`, `start` and `ready` wait by default.
    public static let defaultReadyTimeout: TimeInterval = 300

    public let client: InferenceClient
    /// Left running by `withSandbox`.
    public let keep: Bool
    private let lock = NSLock()
    private var dto: SandboxDTO

    init(_ client: InferenceClient, _ dto: SandboxDTO, keep: Bool = false) {
        self.client = client
        self.dto = dto
        self.keep = keep
    }

    var api: SandboxesAPI { client.sandboxes }

    /// The sandbox record as last read.
    public var info: SandboxDTO {
        lock.lock(); defer { lock.unlock() }
        return dto
    }
    public var id: String { info.id }
    public var name: String { info.name }
    /// The status as last read; `refresh` reads it again.
    public var status: SandboxStatus { info.status }
    public var remoteId: String? { info.remoteId.flatMap { $0.isEmpty ? nil : $0 } }

    private func set(_ dto: SandboxDTO) {
        lock.lock(); self.dto = dto; lock.unlock()
    }

    /// Files on the sandbox.
    public var files: SandboxFiles { SandboxFiles(sandbox: self) }

    /// The sandbox's logins: list, add, revoke, request.
    public var credentials: SandboxCredentials { SandboxCredentials(sandbox: self) }

    // MARK: Finding one

    /// Create a sandbox and wait until commands can run on it (`wait: false`
    /// returns at once). With no name it is `sandbox-<random>`. A failed wait
    /// stops it unless `keep`.
    public static func create(_ request: CreateSandboxRequest = CreateSandboxRequest(), keep: Bool = false,
                              wait: Bool = true, timeout: TimeInterval = defaultReadyTimeout,
                              client: InferenceClient? = nil) async throws -> Sandbox {
        let client = try client ?? environmentClient()
        var request = request
        if request.name.isEmpty { request.name = "sandbox-\(randomSuffix())" }
        let dto = try await call("creating the sandbox") { try await client.sandboxes.create(request) }
        let sb = Sandbox(client, dto, keep: keep)
        if wait {
            do {
                try await sb.ready(timeout: timeout)
            } catch {
                if !keep { _ = try? await sb.stop() }
                throw error
            }
        }
        return sb
    }

    /// A sandbox by its id, its remote id or its name. It is not started or waited for.
    public static func get(_ ref: String, client: InferenceClient? = nil) async throws -> Sandbox {
        let client = try client ?? environmentClient()
        do {
            return Sandbox(client, try await client.sandboxes.get(ref))
        } catch InferenceError.http(let status, _) where status == 404 || status == 400 {
        } catch {
            throw wrap(error, "getting sandbox \(ref)")
        }
        for field in ["name", "remote_id"] {
            let items: [SandboxDTO]
            do {
                items = try await client.sandboxes.list(CursorListRequest(
                    limit: 100, filters: [Filter(field: field, operator: .opEqual, value: .string(ref))])).items ?? []
            } catch {
                if field == "remote_id" { break } // a list that cannot filter by remote: ref is no remote id it knows
                throw wrap(error, "finding sandbox \(ref)")
            }
            let hits = items.filter { field == "name" ? $0.name == ref : $0.remoteId == ref }
            if hits.count == 1 { return Sandbox(client, hits[0]) }
            if hits.count > 1 {
                throw SandboxError("\(hits.count) sandboxes are named \(ref); use an id: \(hits.map(\.id).joined(separator: ", "))")
            }
        }
        throw SandboxError("no sandbox with id, remote id or name \(ref)", statusCode: 404)
    }

    /// Your sandboxes, every page.
    public static func list(_ params: CursorListRequest = CursorListRequest(), client: InferenceClient? = nil) async throws -> [Sandbox] {
        let client = try client ?? environmentClient()
        var out: [Sandbox] = []
        var params = params
        while true {
            let req = params
            let page = try await call("listing sandboxes") { try await client.sandboxes.list(req) }
            out += (page.items ?? []).map { Sandbox(client, $0) }
            guard page.hasNext, !page.nextCursor.isEmpty, page.nextCursor != params.cursor else { return out }
            params.cursor = page.nextCursor
        }
    }

    private static func randomSuffix() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<8).map { _ in chars.randomElement()! })
    }

    // MARK: State

    /// Read the sandbox again.
    @discardableResult
    public func refresh() async throws -> Sandbox {
        let id = self.id
        set(try await call("reading sandbox \(id)") { try await api.get(id) })
        return self
    }

    private var isReady: Bool { status == .running && remoteId != nil }

    /// Wait until the sandbox runs and has its remote. Returns at once when
    /// the last read says so; run waits on its own.
    @discardableResult
    public func ready(timeout: TimeInterval = defaultReadyTimeout) async throws -> Sandbox {
        if isReady { return self }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try await refresh()
            if isReady { return self }
            let d = info
            if d.status == .failed {
                throw SandboxError("sandbox \(name) failed: \(d.statusReason.flatMap { $0.isEmpty ? nil : $0 } ?? "no reason given")")
            }
            if (d.status == .stopped || d.status == .stopping) && d.desiredState != .sandboxDesiredRunning {
                throw SandboxError("sandbox \(name) is \(d.status.rawValue); start() starts it")
            }
            if Date() >= deadline {
                throw SandboxError("sandbox \(name) not ready after \(Int(timeout))s (status \(d.status.rawValue))")
            }
            try await sleep(seconds: Self.pollInterval)
        }
    }

    /// Start a stopped sandbox and wait until it is ready (`wait: false` returns at once).
    @discardableResult
    public func start(wait: Bool = true, timeout: TimeInterval = defaultReadyTimeout) async throws -> Sandbox {
        let id = self.id
        set(try await call("starting sandbox \(id)") { try await api.start(id) })
        if wait { try await ready(timeout: timeout) }
        return self
    }

    /// Stop the sandbox. The record stays; start() runs it again. Running
    /// commands finish first, for up to 2 minutes; `force: true` stops it at
    /// once, ending them.
    @discardableResult
    public func stop(force: Bool = false, keepDisk: Bool? = nil) async throws -> Sandbox {
        let id = self.id
        set(try await call("stopping sandbox \(id)") { try await api.stop(id, force: force, keepDisk: keepDisk) })
        return self
    }

    /// Stop the sandbox and remove it.
    public func delete() async throws {
        let id = self.id
        try await call("deleting sandbox \(id)") { try await api.delete(id) }
    }

    // MARK: Commands

    /// Run a command line through `sh -c` and wait for it. `timeout` kills
    /// it after that many seconds.
    public func run(_ command: String, cwd: String? = nil, env: [String: String]? = nil,
                    timeout: TimeInterval? = nil, stdin: String? = nil) async throws -> CommandResult {
        try await run(shell(command), cwd: cwd, env: env, timeout: timeout, stdin: stdin)
    }

    /// Run a program with its arguments, as given (no shell), and wait for it.
    public func run(_ argv: [String], cwd: String? = nil, env: [String: String]? = nil,
                    timeout: TimeInterval? = nil, stdin: String? = nil) async throws -> CommandResult {
        let (command, options) = try execOptions(argv, cwd: cwd, env: env, stdin: stdin, timeout: timeout)
        // Start it, then follow the run until it ends and read its output.
        let id = self.id
        let started = try await dispatch { try await self.api.startExec(id, command, options) }
        return try await SandboxProcess(api, started.id).finish(started)
    }

    /// Start a command line through `sh -c` and return at once (JS:
    /// `run(cmd, { background: true })`).
    public func spawn(_ command: String, cwd: String? = nil, env: [String: String]? = nil,
                      timeout: TimeInterval? = nil, stdin: String? = nil) async throws -> SandboxProcess {
        try await spawn(shell(command), cwd: cwd, env: env, timeout: timeout, stdin: stdin)
    }

    /// Start a program with its arguments, as given (no shell), and return at once.
    public func spawn(_ argv: [String], cwd: String? = nil, env: [String: String]? = nil,
                      timeout: TimeInterval? = nil, stdin: String? = nil) async throws -> SandboxProcess {
        let (command, options) = try execOptions(argv, cwd: cwd, env: env, stdin: stdin, timeout: timeout)
        let id = self.id
        let run = try await dispatch { try await self.api.startExec(id, command, options) }
        return SandboxProcess(api, run.id)
    }

    /// Dispatch, waiting for the sandbox first and once more if its remote
    /// is still connecting (409).
    private func dispatch<T>(_ body: () async throws -> T) async throws -> T {
        try await ready()
        let deadline = Date().addingTimeInterval(Self.defaultReadyTimeout)
        while true {
            if let remoteId { api.rememberRemote(id, remoteId) }
            do {
                return try await body()
            } catch InferenceError.http(let status, _) where status == 409 && Date() < deadline {
            } catch {
                throw wrap(error, "running the command")
            }
            try await sleep(seconds: Self.pollInterval)
            try await refresh()
            if !isReady { try await ready() }
        }
    }
}

public extension SandboxesAPI {
    /// Create a sandbox and wait until commands can run on it; returns the
    /// handle. See `Sandbox.create`.
    func create(name: String? = nil, vcpus: Int? = nil, memoryMib: Int? = nil, diskMib: Int? = nil,
                idleTimeoutSeconds: Int? = nil, credentials: [SandboxCredential]? = nil,
                keep: Bool = false, wait: Bool = true,
                timeout: TimeInterval = Sandbox.defaultReadyTimeout) async throws -> Sandbox {
        try await Sandbox.create(CreateSandboxRequest(
            name: name ?? "", vcpus: vcpus, memoryMib: memoryMib, diskMib: diskMib,
            credentials: credentials, idleTimeoutSeconds: idleTimeoutSeconds),
            keep: keep, wait: wait, timeout: timeout, client: client)
    }

    /// A sandbox handle by its id, its remote id or its name. See `Sandbox.get`.
    func sandbox(_ ref: String) async throws -> Sandbox {
        try await Sandbox.get(ref, client: client)
    }

    /// Create a sandbox, hand it to `body`, and stop it after (also when
    /// `body` throws), unless `keep`.
    func withSandbox<T>(name: String? = nil, vcpus: Int? = nil, memoryMib: Int? = nil, diskMib: Int? = nil,
                        keep: Bool = false, _ body: (Sandbox) async throws -> T) async throws -> T {
        let sb = try await create(name: name, vcpus: vcpus, memoryMib: memoryMib, diskMib: diskMib, keep: keep)
        let result: T
        do {
            result = try await body(sb)
        } catch {
            if !sb.keep { _ = try? await sb.stop() }
            throw error
        }
        if !sb.keep { try await sb.stop() }
        return result
    }
}
