// The sandbox handle: request a sandbox and run things on it in a few
// lines. Built on the id-based SandboxesAPI (SandboxesAPI.swift); the same
// shape as the JS and Python handles (create/get/list, run, files, stop,
// start, delete, refresh).
//
//     let sb = try await client.sandboxes.create(name: "build", vcpus: 2)
//     let r = try await sb.run("ls -la")      // r.stdout, r.exitCode, r.ok
//     try await sb.files.write("/work/a.py", "print(1)")
//     try await sb.stop()
//
// Divergences from the shared spec: Swift has no async context exit, so
// the "stops on exit" form is `client.sandboxes.withSandbox { sb in ... }`;
// a background run is `spawn` (a different return type than `run`).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a finished command left: its run, output and exit code.
public struct CommandResult: Sendable {
    public var run: SandboxExecRun
    public var stdout: String
    public var stderr: String

    public init(run: SandboxExecRun, stdout: String, stderr: String) {
        self.run = run
        self.stdout = stdout
        self.stderr = stderr
    }

    /// nil when the run was killed or denied before it exited.
    public var exitCode: Int? { run.exitCode }
    /// The command exited 0.
    public var ok: Bool { run.status == .exited && run.exitCode == 0 }

    /// Throws `SandboxError.command(self)` unless the command exited 0.
    @discardableResult
    public func check() throws -> CommandResult {
        guard ok else { throw SandboxError.command(self) }
        return self
    }
}

/// A sandbox you hold: its record, and the commands and files on it.
/// Make one with `client.sandboxes.create(name:)`, `Sandbox.get` or
/// `Sandbox.list`.
public final class Sandbox: @unchecked Sendable {
    public let client: InferenceClient
    private let lock = NSLock()
    private var _info: SandboxDTO

    init(_ client: InferenceClient, _ info: SandboxDTO) {
        self.client = client
        self._info = info
    }

    /// The record as last read (create, get, refresh, start, stop).
    public var info: SandboxDTO {
        lock.lock(); defer { lock.unlock() }
        return _info
    }
    public var id: String { info.id }
    public var name: String { info.name }
    public var status: SandboxStatus { info.status }

    private func set(_ dto: SandboxDTO) {
        lock.lock(); _info = dto; lock.unlock()
    }

    private var api: SandboxesAPI { client.sandboxes }

    // MARK: Requesting one

    /// Create a sandbox and wait until it runs (up to `timeout`). Sizes
    /// left out take the defaults.
    public static func create(_ client: InferenceClient, _ request: CreateSandboxRequest,
                              timeout: Duration = .seconds(300)) async throws -> Sandbox {
        let sb = Sandbox(client, try await client.sandboxes.create(request))
        try await sb.waitUntilRunning(timeout: timeout)
        return sb
    }

    /// The sandbox with this id.
    public static func get(_ client: InferenceClient, _ id: String) async throws -> Sandbox {
        Sandbox(client, try await client.sandboxes.get(id))
    }

    /// The caller's sandboxes (one page).
    public static func list(_ client: InferenceClient, _ params: CursorListRequest? = nil) async throws -> [Sandbox] {
        try await client.sandboxes.list(params).items.map { Sandbox(client, $0) }
    }

    /// Read the record again.
    @discardableResult
    public func refresh() async throws -> SandboxDTO {
        let dto = try await api.get(id)
        set(dto)
        return dto
    }

    /// Start it again after a stop, and wait until it runs.
    public func start(timeout: Duration = .seconds(300)) async throws {
        set(try await api.start(id))
        try await waitUntilRunning(timeout: timeout)
    }

    /// Stop it. The record, its remote and (for a while) its disk stay.
    public func stop() async throws {
        set(try await api.stop(id))
    }

    /// Stop it and remove the record and its remote.
    public func delete() async throws {
        try await api.delete(id)
    }

    /// Polls the record until it runs with its remote connected.
    func waitUntilRunning(timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        let id = self.id
        try await pollUntil(interval: .seconds(1), poll: { try await self.refresh() }) { dto -> Bool? in
            if dto.status == .running, let r = dto.remoteId, !r.isEmpty { return true }
            if dto.status == .failed { throw SandboxError.failed(id: id, reason: dto.statusReason ?? "") }
            if dto.desiredState != .sandboxDesiredRunning {
                throw SandboxError.notRunning(id: id, status: dto.status)
            }
            if ContinuousClock.now >= deadline {
                throw SandboxError.timedOut("sandbox \(id) is still \(dto.status.rawValue) after \(timeout)")
            }
            return nil
        }
    }

    // MARK: Commands

    /// Run a shell command line (`sh -c`) and wait for it to finish.
    /// `timeout` kills it after that long; without one the wait is as long
    /// as the command runs.
    public func run(_ command: String, cwd: String? = nil, env: [String: String]? = nil,
                    stdin: String? = nil, timeout: Duration? = nil) async throws -> CommandResult {
        try await run(["sh", "-c", command], cwd: cwd, env: env, stdin: stdin, timeout: timeout)
    }

    /// Run a program with its arguments, as given (no shell), and wait for it.
    public func run(_ argv: [String], cwd: String? = nil, env: [String: String]? = nil,
                    stdin: String? = nil, timeout: Duration? = nil) async throws -> CommandResult {
        let options = try Self.options(argv, cwd: cwd, env: env, stdin: stdin, timeout: timeout, waitSeconds: SandboxesAPI.execWaitMax)
        let res = try await whenConnected { try await self.api.exec(self.id, argv[0], options) }
        if res.done { return CommandResult(run: res.run, stdout: res.stdout, stderr: res.stderr) }
        // Still running past the longest held wait: follow the run.
        return try await SandboxProcess(api, res.run).wait()
    }

    /// Start a shell command line (`sh -c`) and return at once; read its
    /// output as it comes with `output()`, end it with `kill()`.
    public func spawn(_ command: String, cwd: String? = nil, env: [String: String]? = nil,
                      stdin: String? = nil, timeout: Duration? = nil) async throws -> SandboxProcess {
        try await spawn(["sh", "-c", command], cwd: cwd, env: env, stdin: stdin, timeout: timeout)
    }

    /// Start a program with its arguments, as given (no shell), and return at once.
    public func spawn(_ argv: [String], cwd: String? = nil, env: [String: String]? = nil,
                      stdin: String? = nil, timeout: Duration? = nil) async throws -> SandboxProcess {
        let options = try Self.options(argv, cwd: cwd, env: env, stdin: stdin, timeout: timeout, waitSeconds: 1)
        let run = try await whenConnected { try await self.api.dispatch(self.id, argv[0], options) }
        return SandboxProcess(api, run)
    }

    private static func options(_ argv: [String], cwd: String?, env: [String: String]?, stdin: String?,
                                timeout: Duration?, waitSeconds: Int) throws -> SandboxExecOptions {
        guard !(argv.first ?? "").isEmpty else {
            throw SandboxError.invalidArgument("no command to run")
        }
        let ms = timeout.map { Int($0.components.seconds * 1000 + $0.components.attoseconds / 1_000_000_000_000_000) }
        return SandboxExecOptions(args: Array(argv.dropFirst()), cwd: cwd,
                                  env: env.map { $0.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } },
                                  stdin: stdin, timeoutMs: ms, waitSeconds: waitSeconds)
    }

    /// Runs `body`; while the sandbox is still starting, or its remote not
    /// yet connected (409), waits for it (up to a minute) and tries again.
    /// A refused dispatch did not run, so trying again is safe.
    private func whenConnected<T>(_ body: () async throws -> T) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(60)
        while true {
            do {
                return try await body()
            } catch SandboxError.notRunning(_, let status) where status == .pending || status == .starting {
                if ContinuousClock.now >= deadline { throw SandboxError.notRunning(id: id, status: status) }
                try await waitUntilRunning(timeout: .seconds(60))
            } catch SandboxError.noRemote(let id) {
                if ContinuousClock.now >= deadline { throw SandboxError.noRemote(id: id) }
                try await waitUntilRunning(timeout: .seconds(60))
            } catch let error as InferenceError {
                guard case .http(409, _) = error, error.problem?.code == ErrorCode.remoteOffline.rawValue,
                      ContinuousClock.now < deadline else { throw error }
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Files

    /// The files on the sandbox: read, write, list, delete.
    public var files: SandboxFiles { SandboxFiles(api: api, id: id) }
}

/// The files on one sandbox. Reads and writes go through your file storage;
/// the storage copy is deleted after.
public struct SandboxFiles: Sendable {
    let api: SandboxesAPI
    let id: String

    /// The bytes of the file at an absolute path.
    public func read(_ path: String) async throws -> Data {
        try await api.readFile(id, path: path)
    }

    /// The file at an absolute path, as UTF-8 text.
    public func readText(_ path: String) async throws -> String {
        try await api.readTextFile(id, path: path)
    }

    /// Write text (UTF-8) to an absolute path, making its directory.
    @discardableResult
    public func write(_ path: String, _ text: String) async throws -> SandboxFileTransferDTO {
        try await api.writeFile(id, path: path, text: text)
    }

    /// Write bytes to an absolute path, making its directory.
    @discardableResult
    public func write(_ path: String, _ data: Data) async throws -> SandboxFileTransferDTO {
        try await api.writeFile(id, path: path, data: data)
    }

    /// The directory at an absolute path.
    public func list(_ path: String) async throws -> [SandboxFileEntry] {
        try await api.listFiles(id, path: path)
    }

    /// Delete a file (not a directory).
    public func delete(_ path: String) async throws {
        try await api.deleteFile(id, path: path)
    }
}

/// A command started with `Sandbox.spawn`: still running, or finished.
public struct SandboxProcess: Sendable {
    let api: SandboxesAPI
    /// The run as it was started.
    public let run: SandboxExecRun
    public var id: String { run.id }

    init(_ api: SandboxesAPI, _ run: SandboxExecRun) {
        self.api = api
        self.run = run
    }

    /// The run as it is now.
    public func refresh() async throws -> SandboxExecRun {
        try await api.execRun(id)
    }

    /// Kill it.
    public func kill() async throws {
        try await api.signalExec(id)
    }

    /// Its output, stdout and stderr chunks in order, from the start, as it
    /// comes; ends when the run has finished and all its output is read.
    public func output(interval: Duration = .milliseconds(500)) -> AsyncThrowingStream<SandboxOutputChunk, Error> {
        let api = self.api, id = self.id
        return producerStream { continuation in
            var seq = 0
            while true {
                let chunks = try await api.execOutput(id, afterSeq: seq)
                for c in chunks {
                    continuation.yield(c)
                    seq = max(seq, c.seq)
                }
                if chunks.count >= Self.outputPage { continue }
                let run = try await api.execRun(id)
                if run.status.isTerminal {
                    if (run.lastSeq ?? 0) <= seq { return }
                    continue
                }
                try await Task.sleep(for: interval)
            }
        }
    }

    /// Wait for it to finish; its whole kept output, by stream.
    public func wait(interval: Duration = .seconds(1)) async throws -> CommandResult {
        var stdout = Data(), stderr = Data()
        var last: SandboxExecRun = run
        var seq = 0
        while true {
            let chunks = try await api.execOutput(id, afterSeq: seq)
            for c in chunks {
                if c.stream == "stderr" { stderr.append(c.data) } else { stdout.append(c.data) }
                seq = max(seq, c.seq)
            }
            if chunks.count >= Self.outputPage { continue }
            last = try await api.execRun(id)
            if last.status.isTerminal, (last.lastSeq ?? 0) <= seq { break }
            if !last.status.isTerminal { try await Task.sleep(for: interval) }
        }
        return CommandResult(run: last, stdout: String(decoding: stdout, as: UTF8.self),
                             stderr: String(decoding: stderr, as: UTF8.self))
    }

    /// The most chunks one GET /execs/{id}/output answers.
    static let outputPage = 2000
}

public extension SandboxesAPI {
    /// Create a sandbox and wait until it runs; returns the handle. Sizes
    /// left out take the defaults.
    func create(name: String, vcpus: Int? = nil, memoryMib: Int? = nil, diskMib: Int? = nil,
                idleTimeoutSeconds: Int? = nil, credentials: [SandboxCredential]? = nil,
                timeout: Duration = .seconds(300)) async throws -> Sandbox {
        try await Sandbox.create(client, CreateSandboxRequest(
            name: name, vcpus: vcpus, memoryMib: memoryMib, diskMib: diskMib,
            credentials: credentials, idleTimeoutSeconds: idleTimeoutSeconds), timeout: timeout)
    }

    /// The handle of the sandbox with this id.
    func sandbox(_ id: String) async throws -> Sandbox {
        try await Sandbox.get(client, id)
    }

    /// Create a sandbox, hand it to `body`, and stop it after (also when
    /// `body` throws). `keep: true` leaves it running.
    func withSandbox<T>(name: String, vcpus: Int? = nil, memoryMib: Int? = nil, diskMib: Int? = nil,
                        keep: Bool = false, _ body: (Sandbox) async throws -> T) async throws -> T {
        let sb = try await create(name: name, vcpus: vcpus, memoryMib: memoryMib, diskMib: diskMib)
        let result: T
        do {
            result = try await body(sb)
        } catch {
            if !keep { try? await sb.stop() }
            throw error
        }
        if !keep { try await sb.stop() }
        return result
    }
}
