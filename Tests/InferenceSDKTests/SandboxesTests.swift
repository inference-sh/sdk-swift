// Mirrors js/sdk-js/src/api/sandboxes.test.ts (SandboxesAPI), plus the
// Sandbox handle (Sandbox.swift). Exec and file transfers start a run and
// follow it; an API that still holds a transfer answers its finished result
// (a file, no run), which is also covered.

import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import InferenceSDK

/// Answers requests in order, one reply each; a request past the last gets 599.
final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [StubProtocol.Response]
    init(_ list: [StubProtocol.Response]) { self.list = list }
    func next() -> StubProtocol.Response {
        lock.lock(); defer { lock.unlock() }
        return list.isEmpty ? StubProtocol.Response(status: 599) : list.removeFirst()
    }
}

final class SandboxesTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Sandbox.pollInterval = 0.01
        SandboxesAPI.pollFirst = 0.01
        SandboxesAPI.pollMax = 0.01
    }

    private func client(_ replies: [StubProtocol.Response]) -> InferenceClient {
        var client = InferenceClient(baseURL: URL(string: "https://api.test")!, apiKey: "k")
        let queue = Replies(replies)
        client.transport = StubProtocol.start { _, _ in queue.next() }
        return client
    }

    private static func data(_ json: String) -> StubProtocol.Response { .json(#"{"data":\#(json)}"#) }
    private static let null = data("null")

    static func sandbox(id: String = "sb1", status: String = "running", remoteId: String? = "rm1",
                        desired: String = "running", reason: String? = nil) -> String {
        """
        {"id":"\(id)","short_id":"\(id)","created_at":"x","updated_at":"x","user_id":"u","team_id":"t",
         "visibility":"private","name":"dev","image":"img","vcpus":2,"memory_mib":4096,"disk_mib":10240,
         "infra":"cloud","desired_state":"\(desired)","status":"\(status)","generation":1,"disk_kept":false,"keep_disk":false,
         "idle_timeout_seconds":900\(remoteId.map { #","remote_id":"\#($0)""# } ?? "")\(reason.map { #","status_reason":"\#($0)""# } ?? "")}
        """
    }

    static func file(_ id: String, size: Int = 3) -> String {
        """
        {"id":"\(id)","short_id":"\(id)","created_at":"x","updated_at":"x","user_id":"u","team_id":"t",
         "visibility":"private","path":"","remote_path":"","upload_url":"https://store.test/put/\(id)","uri":"",
         "content_type":"application/octet-stream","size":\(size),"filename":"a","category":"","rating":"safe"}
        """
    }

    private static func run(_ id: String, _ status: String, exitCode: Int? = nil, lastSeq: Int? = nil) -> String {
        var s = #"{"id":"\#(id)","status":"\#(status)""#
        if let exitCode { s += #","exit_code":\#(exitCode)"# }
        if let lastSeq { s += #","last_seq":\#(lastSeq)"# }
        return s + "}"
    }

    /// One page of output: (stream, base64 data) chunks numbered from `from`.
    private static func output(_ chunks: [(String, String)], from: Int = 1) -> StubProtocol.Response {
        data("[" + chunks.enumerated().map { i, c in
            #"{"seq":\#(from + i),"stream":"\#(c.0)","data":"\#(c.1)"}"#
        }.joined(separator: ",") + "]")
    }
    private static let noOutput = data("[]")

    private func url(_ i: Int) -> String { StubProtocol.recorded[i].request.url?.absoluteString ?? "" }
    private func method(_ i: Int) -> String { StubProtocol.recorded[i].request.httpMethod ?? "" }
    private func body(_ i: Int) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: StubProtocol.recorded[i].body) as? [String: Any]) ?? [:]
    }
    private func query(_ i: Int, _ name: String) -> String? {
        URLComponents(string: url(i))?.queryItems?.first { $0.name == name }?.value
    }

    private func assertThrows<T>(_ contains: String, file: StaticString = #filePath, line: UInt = #line,
                                 _ body: () async throws -> T) async -> Error? {
        do {
            _ = try await body()
            XCTFail("no error; wanted one with \(contains)", file: file, line: line)
            return nil
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(contains), error.localizedDescription, file: file, line: line)
            return error
        }
    }

    // MARK: SandboxesAPI

    func testList() async throws {
        let c = client([.json(#"{"data":{"items":[\#(Self.sandbox())],"next_cursor":"c2","prev_cursor":"","has_next":true,"has_previous":false,"items_per_page":1,"total_items":2}}"#)])
        let page = try await c.sandboxes.list(CursorListRequest(limit: 1))
        XCTAssertEqual(page.items?.first?.id, "sb1")
        XCTAssertEqual(page.nextCursor, "c2")
        XCTAssertEqual(url(0), "https://api.test/sandboxes/list")
        XCTAssertEqual(method(0), "POST")
        XCTAssertEqual(body(0)["limit"] as? Int, 1)
    }

    func testGetCreateStartStopDelete() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data(Self.sandbox(id: "sb-new")),
                        Self.data(Self.sandbox()), Self.data(Self.sandbox()), Self.null])
        let got = try await c.sandboxes.get("sb1")
        XCTAssertEqual(got.remoteId, "rm1")
        _ = try await c.sandboxes.create(CreateSandboxRequest(
            name: "dev", vcpus: 4, credentials: [SandboxCredential(slug: "github-app", mode: .sandboxCredentialAsk)]))
        _ = try await c.sandboxes.start("sb1")
        _ = try await c.sandboxes.stop("sb1")
        try await c.sandboxes.delete("sb1")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["GET /sandboxes/sb1", "POST /sandboxes", "POST /sandboxes/sb1/start",
                               "POST /sandboxes/sb1/stop", "DELETE /sandboxes/sb1"])
        XCTAssertEqual(body(1)["name"] as? String, "dev")
        XCTAssertEqual(body(1)["vcpus"] as? Int, 4)
        let cred = (body(1)["credentials"] as? [[String: Any]])?.first
        XCTAssertEqual(cred?["slug"] as? String, "github-app")
        XCTAssertEqual(cred?["mode"] as? String, "ask")
    }

    func testStopSendsKeepDiskAndUpdatePatches() async throws {
        let c = client([Self.data(Self.sandbox(status: "stopped", desired: "stopped")),
                        Self.data(Self.sandbox(status: "stopped", desired: "stopped")),
                        Self.data(Self.sandbox(status: "stopped", desired: "stopped"))])
        _ = try await c.sandboxes.stop("sb1", keepDisk: false)
        _ = try await c.sandboxes.stop("sb1", force: true, keepDisk: true)
        _ = try await c.sandboxes.update("sb1", UpdateSandboxRequest(keepDisk: true))
        XCTAssertEqual(body(0) as NSDictionary, ["keep_disk": false] as NSDictionary)
        XCTAssertEqual(body(1) as NSDictionary, ["force": true, "keep_disk": true] as NSDictionary)
        XCTAssertEqual(StubProtocol.recorded[2].request.httpMethod, "PATCH")
        XCTAssertEqual(StubProtocol.recorded[2].path, "/sandboxes/sb1")
        XCTAssertEqual(body(2) as NSDictionary, ["keep_disk": true] as NSDictionary)
    }

    func testExecStartsTheRunAndFollowsIt() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data(Self.run("ex1", "queued")),
                        Self.data(Self.run("ex1", "running")), Self.data(Self.run("ex1", "exited", exitCode: 0, lastSeq: 2)),
                        Self.data(Self.chunks)])
        let res = try await c.sandboxes.exec("sb1", "echo", SandboxExecOptions(args: ["hi"], timeoutMs: 5000, waitSeconds: 30))
        XCTAssertTrue(res.done)
        XCTAssertEqual(res.run.exitCode, 0)
        XCTAssertEqual(res.stdout, "hi\n")
        XCTAssertEqual(res.stderr, "oops\n")
        // No wait query: the API answers the run at once.
        XCTAssertEqual(url(1), "https://api.test/remotes/rm1/execs")
        XCTAssertEqual(method(1), "POST")
        XCTAssertEqual(Set(body(1).keys), ["command", "args", "timeout_ms"])
        XCTAssertEqual(body(1)["command"] as? String, "echo")
        XCTAssertEqual(body(1)["args"] as? [String], ["hi"])
        XCTAssertEqual(body(1)["timeout_ms"] as? Int, 5000)
        XCTAssertEqual(url(2), "https://api.test/execs/ex1")
        XCTAssertEqual(url(3), "https://api.test/execs/ex1")
        XCTAssertEqual(url(4), "https://api.test/execs/ex1/output?after_seq=0")
        XCTAssertEqual(StubProtocol.recorded.count, 5, "a short page is the last")
    }

    func testExecReturnsWhenTheWaitRunsOut() async throws {
        var c = InferenceClient(baseURL: URL(string: "https://api.test")!, apiKey: "k")
        c.transport = StubProtocol.start { req, _ in
            switch req.url?.path ?? "" {
            case "/sandboxes/sb1": return Self.data(Self.sandbox())
            case "/execs/ex1/output": return Self.data(Self.chunks)
            default: return Self.data(Self.run("ex1", "running"))
            }
        }
        SandboxesAPI.pollMax = 0.1
        let began = Date()
        let res = try await c.sandboxes.exec("sb1", "sleep", SandboxExecOptions(args: ["999"], waitSeconds: 1))
        XCTAssertFalse(res.done)
        XCTAssertEqual(res.stdout, "hi\n")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.9)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        XCTAssertFalse(StubProtocol.recorded.contains { $0.request.url?.query?.contains("wait") == true })
    }

    func testExecPagesTheOutputAndKeepsTheLastMiB() async throws {
        let kib = Data(repeating: UInt8(ascii: "a"), count: 1024).base64EncodedString()
        let c = client([Self.data(Self.sandbox()), Self.data(Self.run("ex1", "exited", exitCode: 0)),
                        Self.output(Array(repeating: ("stdout", kib), count: 2000)),
                        Self.output([("stdout", "ZW5k")], from: 2001)])
        let res = try await c.sandboxes.exec("sb1", "yes")
        XCTAssertEqual(res.stdout.utf8.count, 1 << 20)
        XCTAssertTrue(res.stdout.hasSuffix("aend"))
        XCTAssertEqual(res.stderr, "")
        XCTAssertEqual(url(2), "https://api.test/execs/ex1/output?after_seq=0")
        XCTAssertEqual(url(3), "https://api.test/execs/ex1/output?after_seq=2000")
    }

    // A cut tail starts on a whole character.
    func testOutputTailDropsASplitCharacter() async throws {
        let c = client([Self.output([("stdout", "YcOpYg==")])])  // "aéb": 61 C3 A9 62
        let out = try await c.sandboxes.output("ex1", keepLast: 2)
        XCTAssertEqual(out["stdout"], Data("b".utf8))
    }

    func testExecRefusesWaitSecondsBeforeAnyRequest() async throws {
        for wait in [0, 601, -1] {
            let c = client([])
            let error = await assertThrows("waitSeconds") { try await c.sandboxes.exec("sb1", "ls", SandboxExecOptions(waitSeconds: wait)) }
            XCTAssertTrue(error is SandboxError, "\(String(describing: error))")
            XCTAssertTrue(StubProtocol.recorded.isEmpty)
        }
    }

    func testExecKeepsTheRemoteId() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data(Self.run("ex1", "exited")), Self.noOutput,
                        Self.data(Self.run("ex2", "killed")), Self.noOutput])
        _ = try await c.sandboxes.exec("sb1", "true")
        let second = try await c.sandboxes.exec("sb1", "true")
        XCTAssertTrue(second.done)
        XCTAssertEqual(StubProtocol.recorded.count, 5)
        XCTAssertEqual(url(3), "https://api.test/remotes/rm1/execs")
    }

    func testExecLooksTheRemoteUpAgainOn404And409() async throws {
        for status in [404, 409] {
            let c = client([
                Self.data(Self.sandbox()), Self.data(Self.run("ex1", "exited")), Self.noOutput,
                .json(#"{"title":"gone","status":\#(status),"detail":"remote gone"}"#, status: status),
                Self.data(Self.sandbox(remoteId: "rm2")), Self.data(Self.run("ex2", "exited")),
                Self.output([("stdout", "b2s=")]),
            ])
            _ = try await c.sandboxes.exec("sb1", "true")
            let res = try await c.sandboxes.exec("sb1", "true")
            XCTAssertEqual(res.stdout, "ok")
            XCTAssertEqual(url(4), "https://api.test/sandboxes/sb1")
            XCTAssertEqual(url(5), "https://api.test/remotes/rm2/execs")
        }
    }

    func testExecRefusesASandboxThatIsNotRunning() async throws {
        let c = client([Self.data(Self.sandbox(status: "stopped", desired: "stopped"))])
        _ = await assertThrows("stopped, not running") { try await c.sandboxes.exec("sb1", "ls") }
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testExecRefusesASandboxWithNoRemote() async throws {
        let c = client([Self.data(Self.sandbox(remoteId: nil))])
        _ = await assertThrows("no remote yet") { try await c.sandboxes.exec("sb1", "ls") }
    }

    func testListFilesEscapesThePath() async throws {
        let c = client([Self.data(#"[{"name":"a b","kind":"file","size":1,"mode":"644"}]"#)])
        let entries = try await c.sandboxes.listFiles("sb1", path: "/home/user/a b")
        XCTAssertEqual(entries.first?.name, "a b")
        XCTAssertEqual(entries.first?.kind, .file)
        XCTAssertEqual(StubProtocol.recorded[0].path, "/sandboxes/sb1/files")
        XCTAssertEqual(query(0, "path"), "/home/user/a b")
        XCTAssertTrue(url(0).contains("a%20b"), url(0))
    }

    func testReadFileFollowsTheExportThenDownloadsAndDeletesTheStorageCopy() async throws {
        let bytes = Data([0, 255, 10, 128])
        let c = client([
            Self.data(#"{"path":"/bin/x","file":\#(Self.file("f1", size: 4)),"download_url":"https://store.test/f1?sig=1","run":\#(Self.run("ex1", "running"))}"#),
            Self.data(Self.run("ex1", "running")),
            Self.data(Self.run("ex1", "exited", exitCode: 0)),
            StubProtocol.Response(status: 200, headers: [:], body: bytes),
            Self.null,
        ])
        let got = try await c.sandboxes.readFile("sb1", path: "/bin/x")
        XCTAssertEqual(got, bytes)
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["POST /sandboxes/sb1/files/export", "GET /execs/ex1", "GET /execs/ex1",
                               "GET /f1", "DELETE /files/f1"])
    }

    // An API that holds the export answers its finished result: no run.
    // So does an empty file's export.
    func testReadFileFromAHeldExport() async throws {
        let bytes = Data([0, 255, 10, 128])
        let c = client([
            Self.data(#"{"path":"/bin/x","file":\#(Self.file("f1", size: 4)),"download_url":"https://store.test/f1?sig=1"}"#),
            StubProtocol.Response(status: 200, headers: [:], body: bytes),
            Self.null,
        ])
        let got = try await c.sandboxes.readFile("sb1", path: "/bin/x")
        XCTAssertEqual(got, bytes)
        XCTAssertEqual(url(0), "https://api.test/sandboxes/sb1/files/export")
        XCTAssertEqual(body(0) as? [String: String], ["path": "/bin/x"])
        XCTAssertEqual(url(1), "https://store.test/f1?sig=1")
        XCTAssertNil(StubProtocol.recorded[1].authorization)
        XCTAssertEqual(url(2), "https://api.test/files/f1")
        XCTAssertEqual(method(2), "DELETE")
    }

    func testReadTextFileKeepsABOM() async throws {
        let c = client([
            Self.data(#"{"path":"/a.txt","file":\#(Self.file("f1", size: 8)),"download_url":"https://store.test/f1"}"#),
            StubProtocol.Response(status: 200, headers: [:], body: Data("\u{feff}héllo".utf8)),
            Self.null,
        ])
        let text = try await c.sandboxes.readTextFile("sb1", path: "/a.txt")
        XCTAssertEqual(Array(text.unicodeScalars), Array("\u{feff}héllo".unicodeScalars))
    }

    func testARefusedReadThrowsTheAPIMessage() async throws {
        let c = client([.json(#"{"error":{"code":"not_found","message":"no such path: /nope"}}"#, status: 404)])
        _ = await assertThrows("no such path") { try await c.sandboxes.readFile("sb1", path: "/nope") }
    }

    // A held export that failed after its 200: the body is no transfer.
    func testAnAnswerWithNeitherRunNorFileThrows() async throws {
        var c = client([.json(#"{"type":"about:blank","title":"Conflict","status":409,"detail":"/a changed size during the transfer; try again"}"#)])
        var error = await assertThrows("changed size") { try await c.sandboxes.exportFile("sb1", path: "/a") }
        XCTAssertTrue(error is SandboxError, "\(String(describing: error))")
        c = client([Self.data(#"{"path":"/a"}"#)])
        error = await assertThrows("exporting /a failed") { try await c.sandboxes.exportFile("sb1", path: "/a") }
        XCTAssertTrue(error is SandboxError, "\(String(describing: error))")
    }

    func testAFailedExportRunThrowsItsStderr() async throws {
        let c = client([
            Self.data(#"{"path":"/a","file":\#(Self.file("f1")),"download_url":"https://store.test/f1","run":\#(Self.run("ex1", "running"))}"#),
            Self.data(Self.run("ex1", "exited", exitCode: 3, lastSeq: 1)),
            Self.output([("stderr", "bm8gc3VjaCBmaWxlOiAvYQo=")]),
            Self.null,
        ])
        let error = await assertThrows("exporting /a failed: the transfer exited with code 3: no such file: /a") {
            try await c.sandboxes.readFile("sb1", path: "/a")
        }
        XCTAssertTrue(error is SandboxError, "\(String(describing: error))")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["POST /sandboxes/sb1/files/export", "GET /execs/ex1", "GET /execs/ex1/output", "DELETE /files/f1"])
    }

    // The storage copy is deleted only once the import's run has ended.
    func testWriteFileFollowsTheImportThenDeletesTheStorageCopy() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 200, headers: [:], body: Data()),
            Self.data(#"{"path":"/tmp/a","file":\#(Self.file("f9")),"run":\#(Self.run("ex1", "queued"))}"#),
            Self.data(Self.run("ex1", "running")),
            Self.data(Self.run("ex1", "exited", exitCode: 0)),
            Self.null,
        ])
        let t = try await c.sandboxes.writeFile("sb1", path: "/tmp/a", data: Data([1, 2, 3]))
        XCTAssertEqual(t.run?.status, .exited)
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["POST /files", "PUT /put/f9", "POST /sandboxes/sb1/files/import",
                               "GET /execs/ex1", "GET /execs/ex1", "DELETE /files/f9"])
    }

    func testAFailedImportRunThrowsAndDeletesTheStorageCopy() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 200, headers: [:], body: Data()),
            Self.data(#"{"path":"/tmp/a","file":\#(Self.file("f9")),"run":\#(Self.run("ex1", "killed"))}"#),
            Self.noOutput,
            Self.null,
        ])
        _ = await assertThrows("importing /tmp/a failed: the transfer was killed") {
            try await c.sandboxes.writeFile("sb1", path: "/tmp/a", text: "hi")
        }
        XCTAssertEqual(url(4), "https://api.test/files/f9")
        XCTAssertEqual(method(4), "DELETE")
    }

    // The box may still be reading the copy: it is kept.
    func testAnImportThatCannotBeFollowedKeepsTheStorageCopy() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 200, headers: [:], body: Data()),
            Self.data(#"{"path":"/tmp/a","file":\#(Self.file("f9")),"run":\#(Self.run("ex1", "running"))}"#),
            .json(#"{"title":"Internal","status":500,"detail":"db down"}"#, status: 500),
        ])
        _ = await assertThrows("db down") { try await c.sandboxes.writeFile("sb1", path: "/tmp/a", text: "hi") }
        XCTAssertEqual(StubProtocol.recorded.count, 4)
        XCTAssertFalse(StubProtocol.recorded.contains { $0.request.httpMethod == "DELETE" })
    }

    // An API that holds the import answers its finished result: no run.
    func testWriteFileToAHeldImport() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 200, headers: [:], body: Data()),
            Self.data(#"{"path":"/tmp/a","file":\#(Self.file("f9"))}"#),
            Self.null,
        ])
        let t = try await c.sandboxes.writeFile("sb1", path: "/tmp/a", data: Data([1, 2, 3]))
        XCTAssertEqual(t.path, "/tmp/a")
        XCTAssertEqual(t.file?.id, "f9")
        let created = (body(0)["files"] as? [[String: Any]])?.first
        XCTAssertEqual(created?["filename"] as? String, "a")
        XCTAssertEqual(created?["size"] as? Int, 3)
        XCTAssertEqual(url(1), "https://store.test/put/f9")
        XCTAssertEqual(method(1), "PUT")
        XCTAssertEqual(url(2), "https://api.test/sandboxes/sb1/files/import")
        XCTAssertEqual(body(2) as? [String: String], ["path": "/tmp/a", "file_id": "f9"])
        XCTAssertEqual(url(3), "https://api.test/files/f9")
        XCTAssertEqual(method(3), "DELETE")
    }

    func testWriteFileDeletesTheStorageCopyWhenTheImportFails() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 200, headers: [:], body: Data()),
            .json(#"{"error":{"code":"conflict","message":"the sandbox is not running; start it first"}}"#, status: 409),
            Self.null,
        ])
        _ = await assertThrows("not running") { try await c.sandboxes.writeFile("sb1", path: "/tmp/a", text: "hi") }
        XCTAssertEqual(url(3), "https://api.test/files/f9")
        XCTAssertEqual(method(3), "DELETE")
    }

    func testUploadDeletesTheRecordWhenThePUTFails() async throws {
        let c = client([
            Self.data("[\(Self.file("f9"))]"),
            StubProtocol.Response(status: 403, headers: [:], body: Data("Forbidden".utf8)),
            Self.null,
        ])
        _ = await assertThrows("Forbidden") { try await c.sandboxes.writeFile("sb1", path: "/tmp/a", text: "hi") }
        XCTAssertEqual(StubProtocol.recorded.count, 3)
        XCTAssertEqual(url(2), "https://api.test/files/f9")
        XCTAssertEqual(method(2), "DELETE")
    }

    func testRefusesAnEmptyWriteBeforeSendingIt() async throws {
        let c = client([])
        let error = await assertThrows("empty file") { try await c.sandboxes.writeFile("sb1", path: "/tmp/empty", text: "") }
        XCTAssertTrue(error is SandboxError, "\(String(describing: error))")
        XCTAssertTrue(StubProtocol.recorded.isEmpty)
    }

    func testDeleteFile() async throws {
        let c = client([Self.null])
        try await c.sandboxes.deleteFile("sb1", path: "/tmp/a")
        XCTAssertEqual(StubProtocol.recorded[0].path, "/sandboxes/sb1/files")
        XCTAssertEqual(query(0, "path"), "/tmp/a")
        XCTAssertEqual(method(0), "DELETE")
    }

    func testLimits() async throws {
        let c = client([Self.data("""
            {"limits":[
              {"resource":"sandbox_vcpus","label":"vCPUs","type":"limit","usage":2,"limit":0,"unlimited":true,"enabled":true,"mode":"block"},
              {"resource":"sandboxes","label":"Sandboxes","type":"limit","usage":1,"limit":5,"unlimited":false,"enabled":true,"mode":"block"}],
             "vcpus_per_sandbox":{"default":2,"max":8},"memory_mib":{"default":4096,"max":16384},
             "disk_mib":{"default":10240,"max":51200},"gpus_per_sandbox":{"default":0,"max":0},"gpu_default":{"vcpus":4,"memory_mib":16384},"idle_timeout_default":900,"idle_timeout_min":60,
             "idle_timeout_max":2592000,"disk_kept_for":604800}
            """)])
        let limits = try await c.sandboxes.limits()
        XCTAssertEqual(limits.limits?.first { $0.resource.rawValue == "sandboxes" }?.limit, 5)
        XCTAssertEqual(limits.limits?.first { $0.resource.rawValue == "sandbox_vcpus" }?.unlimited, true)
        XCTAssertEqual(limits.vcpusPerSandbox.max, 8)
        XCTAssertEqual(url(0), "https://api.test/sandboxes/limits")
    }

    static func grant(provider: String = "github-app", state: String = "allowed", interruptId: String? = nil) -> String {
        """
        {"id":"g1","scope":"sandbox","scope_id":"sb1","provider":"\(provider)","mode":"auto","state":"\(state)",
         "source":"owner_added","created_at":"x","updated_at":"x"\(interruptId.map { #","interrupt_id":"\#($0)""# } ?? "")}
        """
    }

    func testGrants() async throws {
        let c = client([Self.data("[\(Self.grant())]"), Self.data("[\(Self.grant())]"),
                        Self.data(Self.grant(state: "revoked")),
                        Self.data(Self.grant(provider: "gcp", state: "asked", interruptId: "int1"))])
        let listed = try await c.sandboxes.listGrants("sb1")
        XCTAssertEqual(listed.first?.provider, "github-app")
        _ = try await c.sandboxes.addGrants("sb1", [SandboxCredential(slug: "github-app", mode: .sandboxCredentialAsk)])
        let revoked = try await c.sandboxes.revokeGrant("sb1", provider: "github-app")
        XCTAssertEqual(revoked.state.rawValue, "revoked")
        let asked = try await c.sandboxes.requestGrant("sb1", provider: "gcp")
        XCTAssertEqual(asked.interruptId, "int1")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["GET /sandboxes/sb1/grants", "POST /sandboxes/sb1/grants",
                               "DELETE /sandboxes/sb1/grants/github-app", "POST /sandboxes/sb1/grants/requests"])
        let cred = (body(1)["credentials"] as? [[String: Any]])?.first
        XCTAssertEqual(cred?["slug"] as? String, "github-app")
        XCTAssertEqual(cred?["mode"] as? String, "ask")
        XCTAssertEqual(body(3)["provider"] as? String, "gcp")
    }

    // MARK: Sandbox handle (js sandbox.test.ts)

    private static let chunks = #"[{"seq":1,"stream":"stdout","data":"aGkK"},{"seq":2,"stream":"stderr","data":"b29wcwo="}]"#

    func testCreateWaitsUntilReadyThenRuns() async throws {
        let c = client([
            Self.data(Self.sandbox(status: "pending", remoteId: nil)),    // POST /sandboxes
            Self.data(Self.sandbox(status: "running", remoteId: "rm1")),  // ready() reads it again
            Self.data(Self.run("ex1", "exited", exitCode: 0)),
            Self.output([("stdout", "Mgo=")]),
        ])
        let sb = try await c.sandboxes.create(name: "build", vcpus: 2)
        XCTAssertEqual(sb.id, "sb1")
        XCTAssertEqual(sb.status, .running)
        XCTAssertEqual(sb.remoteId, "rm1")
        XCTAssertEqual(body(0)["name"] as? String, "build")
        let r = try await sb.run("echo $((1+1))", env: ["B": "2", "A": "1"], timeout: 1.5)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertEqual(r.stdout, "2\n")
        XCTAssertNoThrow(try r.check())
        // The handle hands its remote to the exec: no lookup.
        XCTAssertEqual(url(2), "https://api.test/remotes/rm1/execs")
        XCTAssertEqual(Set(body(2).keys), ["command", "args", "env", "timeout_ms"])
        XCTAssertEqual(body(2)["command"] as? String, "sh")
        XCTAssertEqual(body(2)["args"] as? [String], ["-c", "echo $((1+1))"])
        XCTAssertEqual(body(2)["env"] as? [String], ["A=1", "B=2"])
        XCTAssertEqual(body(2)["timeout_ms"] as? Int, 1500)
    }

    func testCreateWithNoNameNamesItAndWaitFalseReturnsAtOnce() async throws {
        let c = client([Self.data(Self.sandbox(status: "pending", remoteId: nil))])
        let sb = try await c.sandboxes.create(wait: false)
        XCTAssertEqual(sb.status, .pending)
        XCTAssertEqual(StubProtocol.recorded.count, 1)
        let name = body(0)["name"] as? String ?? ""
        XCTAssertTrue(name.hasPrefix("sandbox-") && name.count == "sandbox-".count + 8, name)
    }

    func testCreateThrowsAndStopsWhenTheSandboxFails() async throws {
        let c = client([Self.data(Self.sandbox(status: "pending", remoteId: nil)),
                        Self.data(Self.sandbox(status: "failed", remoteId: nil, reason: "no capacity")),
                        Self.data(Self.sandbox(status: "stopped", remoteId: nil, desired: "stopped"))])
        let error = await assertThrows("no capacity") { try await c.sandboxes.create(name: "build") }
        XCTAssertTrue(error is SandboxError)
        XCTAssertEqual(StubProtocol.recorded.last?.path, "/sandboxes/sb1/stop")
    }

    func testRunTimeoutMustBePositive() async throws {
        let c = client([Self.data(Self.sandbox())])
        let sb = try await c.sandboxes.sandbox("sb1")
        _ = await assertThrows("timeout is seconds above 0") { try await sb.run("ls", timeout: 0) }
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testCheckThrowsCommandErrorWithTheResult() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data(Self.run("ex1", "exited", exitCode: 2)),
                        Self.output([("stderr", "Ym9vbQ==")])])
        let sb = try await c.sandboxes.sandbox("sb1")
        let r = try await sb.run(["false"])
        XCTAssertFalse(r.ok)
        XCTAssertEqual(body(1)["command"] as? String, "false")
        XCTAssertThrowsError(try r.check()) { error in
            guard let e = error as? CommandError else { return XCTFail("\(error)") }
            XCTAssertTrue(error is SandboxError)
            XCTAssertEqual(e.result.exitCode, 2)
            XCTAssertEqual(e.result.stderr, "boom")
            XCTAssertEqual(e.localizedDescription, "command exited with code 2: boom")
        }
    }

    func testRunTriesAgainWhileTheRemoteIsConnecting() async throws {
        let c = client([
            Self.data(Self.sandbox()),
            .json(#"{"type":"https://inference.sh/problems/remote_offline","title":"Conflict","status":409,"detail":"the remote is not connected"}"#, status: 409),
            Self.data(Self.sandbox()),
            Self.data(Self.run("ex1", "exited", exitCode: 0)),
            Self.noOutput,
        ])
        let sb = try await c.sandboxes.sandbox("sb1")
        let r = try await sb.run("true")
        XCTAssertTrue(r.ok)
        XCTAssertEqual(url(3), "https://api.test/remotes/rm1/execs")
    }

    func testRunFollowsTheRunUntilItEnds() async throws {
        let c = client([
            Self.data(Self.sandbox()),
            Self.data(Self.run("ex1", "pending")),
            Self.data(Self.run("ex1", "running")),
            Self.data(Self.run("ex1", "exited", exitCode: 0, lastSeq: 2)),
            Self.data(Self.chunks),
        ])
        let sb = try await c.sandboxes.sandbox("sb1")
        let r = try await sb.run("echo hi; echo oops >&2")
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.stdout, "hi\n")
        XCTAssertEqual(r.stderr, "oops\n")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["GET /sandboxes/sb1", "POST /remotes/rm1/execs", "GET /execs/ex1",
                               "GET /execs/ex1", "GET /execs/ex1/output"])
    }

    func testGetFallsBackToTheNameThenTheRemoteId() async throws {
        let page = #"{"items":[\#(Self.sandbox())],"next_cursor":"","prev_cursor":"","has_next":false,"has_previous":false,"items_per_page":100}"#
        let empty = #"{"items":[],"next_cursor":"","prev_cursor":"","has_next":false,"has_previous":false,"items_per_page":100}"#
        var c = client([.json(#"{"title":"Not Found","status":404}"#, status: 404), Self.data(page)])
        var sb = try await Sandbox.get("dev", client: c)
        XCTAssertEqual(sb.id, "sb1")
        var filter = (body(1)["filters"] as? [[String: Any]])?.first
        XCTAssertEqual(filter?["field"] as? String, "name")
        XCTAssertEqual(filter?["operator"] as? String, "eq")
        XCTAssertEqual(filter?["value"] as? String, "dev")

        c = client([.json(#"{"title":"Not Found","status":404}"#, status: 404), Self.data(empty), Self.data(page)])
        sb = try await Sandbox.get("rm1", client: c)
        XCTAssertEqual(sb.id, "sb1")
        filter = (body(2)["filters"] as? [[String: Any]])?.first
        XCTAssertEqual(filter?["field"] as? String, "remote_id")

        c = client([.json(#"{"title":"Not Found","status":404}"#, status: 404), Self.data(empty), Self.data(empty)])
        let error = await assertThrows("no sandbox with id, remote id or name nope") { try await Sandbox.get("nope", client: c) }
        XCTAssertEqual((error as? SandboxError)?.statusCode, 404)
    }

    func testFilesAndStop() async throws {
        let c = client([
            Self.data(Self.sandbox()),
            Self.data("[\(Self.file("f9"))]"), StubProtocol.Response(status: 200, headers: [:], body: Data()),
            Self.data(#"{"path":"/work/a.py","file":\#(Self.file("f9"))}"#), Self.null,
            Self.data("[]"),
            Self.data(Self.sandbox(status: "stopping", desired: "stopped")),
        ])
        let sb = try await c.sandboxes.sandbox("sb1")
        try await sb.files.write("/work/a.py", "print(1)")
        let entries = try await sb.files.list("/work")
        XCTAssertEqual(entries.count, 0)
        try await sb.stop()
        XCTAssertEqual(sb.status.rawValue, "stopping")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["GET /sandboxes/sb1", "POST /files", "PUT /put/f9", "POST /sandboxes/sb1/files/import",
                               "DELETE /files/f9", "GET /sandboxes/sb1/files", "POST /sandboxes/sb1/stop"])
    }

    func testCredentialsOnTheHandle() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data("[\(Self.grant())]"), Self.data("[\(Self.grant())]"),
                        Self.data(Self.grant(state: "revoked")),
                        Self.data(Self.grant(provider: "gcp", state: "asked", interruptId: "int1"))])
        let sb = try await c.sandboxes.sandbox("sb1")
        let listed = try await sb.credentials.list()
        XCTAssertEqual(listed.count, 1)
        try await sb.credentials.add("github-app", "gcp", mode: .sandboxCredentialAsk)
        try await sb.credentials.revoke("github-app")
        let asked = try await sb.credentials.request("gcp")
        XCTAssertEqual(asked.interruptId, "int1")
        let calls = StubProtocol.recorded.map { "\($0.request.httpMethod ?? "") \($0.path)" }
        XCTAssertEqual(calls, ["GET /sandboxes/sb1", "GET /sandboxes/sb1/grants", "POST /sandboxes/sb1/grants",
                               "DELETE /sandboxes/sb1/grants/github-app", "POST /sandboxes/sb1/grants/requests"])
        let creds = body(2)["credentials"] as? [[String: Any]]
        XCTAssertEqual(creds?.map { $0["slug"] as? String }, ["github-app", "gcp"])
        XCTAssertEqual(creds?.map { $0["mode"] as? String }, ["ask", "ask"])
    }

    func testCredentialsAddNothingAndARefusal() async throws {
        let c = client([Self.data(Self.sandbox()), .json(#"{"error":{"code":"forbidden","message":"only the owner adds logins"}}"#, status: 403)])
        let sb = try await c.sandboxes.sandbox("sb1")
        let none = await assertThrows("add needs a login") { try await sb.credentials.add([]) }
        XCTAssertTrue(none is SandboxError)
        XCTAssertEqual(StubProtocol.recorded.count, 1)
        let refused = await assertThrows("adding logins") { try await sb.credentials.add("gcp") }
        XCTAssertEqual((refused as? SandboxError)?.statusCode, 403)
    }

    // Storage takes no empty upload: the empty file is made on the box.
    func testAnEmptyWriteGoesThroughACommand() async throws {
        let c = client([Self.data(Self.sandbox()), Self.data(Self.run("ex1", "exited", exitCode: 0)), Self.noOutput])
        let sb = try await c.sandboxes.sandbox("sb1")
        try await sb.files.write("/tmp/dir/empty", "")
        XCTAssertEqual(StubProtocol.recorded.count, 3)
        XCTAssertEqual(body(1)["command"] as? String, "sh")
        XCTAssertEqual(body(1)["args"] as? [String], ["-c", #"mkdir -p "$(dirname "$1")" && : > "$1""#, "sh", "/tmp/dir/empty"])
    }

    func testStopSendsForceOnlyWhenAsked() async throws {
        let stopping = Self.data(Self.sandbox(status: "stopping", desired: "stopped"))
        let c = client([stopping, stopping, Self.data(Self.sandbox()), stopping])
        _ = try await c.sandboxes.stop("sb1")
        _ = try await c.sandboxes.stop("sb1", force: true)
        let sb = try await c.sandboxes.sandbox("sb1")
        try await sb.stop(force: true)
        XCTAssertEqual(StubProtocol.recorded.map(\.path),
                       ["/sandboxes/sb1/stop", "/sandboxes/sb1/stop", "/sandboxes/sb1", "/sandboxes/sb1/stop"])
        XCTAssertTrue(StubProtocol.recorded[0].body.isEmpty, "a plain stop sends no body")
        for i in [1, 3] {
            XCTAssertEqual(body(i).count, 1)
            XCTAssertEqual(body(i)["force"] as? Bool, true)
        }
    }

    func testWithSandboxStopsAfterTheClosureThrows() async throws {
        struct Boom: Error {}
        let c = client([Self.data(Self.sandbox()),
                        Self.data(Self.sandbox(status: "stopping", desired: "stopped"))])
        do {
            try await c.sandboxes.withSandbox(name: "build") { (_: Sandbox) async throws -> Void in throw Boom() }
            XCTFail("no error")
        } catch is Boom {}
        XCTAssertEqual(StubProtocol.recorded.last?.path, "/sandboxes/sb1/stop")
    }

    func testWithSandboxKeepLeavesItRunning() async throws {
        let c = client([Self.data(Self.sandbox())])
        let id = try await c.sandboxes.withSandbox(name: "build", keep: true) { $0.id }
        XCTAssertEqual(id, "sb1")
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testSpawnStreamsOutputAndKills() async throws {
        let c = client([
            Self.data(Self.sandbox()),
            Self.data(Self.run("ex1", "running")),           // POST /remotes/rm1/execs
            Self.data(Self.chunks),                          // output after 0
            Self.data("[]"),                                 // output after 2
            Self.data(Self.run("ex1", "killed", lastSeq: 2)),
            Self.data("[]"),                                 // the rest
            .json(#"{"ok":true}"#),
        ])
        let sb = try await c.sandboxes.sandbox("sb1")
        let p = try await sb.spawn("npm run dev")
        XCTAssertEqual(p.id, "ex1")
        XCTAssertEqual(url(1), "https://api.test/remotes/rm1/execs")
        var chunks: [SandboxOutputChunk] = []
        for try await chunk in p.output() { chunks.append(chunk) }
        XCTAssertEqual(chunks.map(\.text), ["hi\n", "oops\n"])
        XCTAssertEqual(chunks.map(\.stream), ["stdout", "stderr"])
        XCTAssertEqual(url(2), "https://api.test/execs/ex1/output?after_seq=0")
        XCTAssertEqual(url(3), "https://api.test/execs/ex1/output?after_seq=2")
        XCTAssertEqual(url(4), "https://api.test/execs/ex1")
        try await p.kill()
        XCTAssertEqual(url(6), "https://api.test/execs/ex1/signal")
        XCTAssertEqual(method(6), "POST")
    }

    func testProcessWaitCollectsOutputByStream() async throws {
        let c = client([
            Self.data(Self.run("ex1", "running")),
            Self.data(Self.run("ex1", "exited", exitCode: 0, lastSeq: 2)),
            Self.data(Self.chunks),
            Self.data("[]"),
        ])
        let r = try await SandboxProcess(c.sandboxes, "ex1").wait()
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.stdout, "hi\n")
        XCTAssertEqual(r.stderr, "oops\n")
    }

    func testOutputKeepsACharacterSplitAcrossChunksWhole() {
        var decoder = OutputDecoder()
        let e = Array("é!".utf8)  // C3 A9 21
        XCTAssertEqual(decoder.decode(SandboxExecOutput(seq: 1, stream: "stdout", data: Data([e[0]]))), "")
        XCTAssertEqual(decoder.decode(SandboxExecOutput(seq: 2, stream: "stderr", data: Data("x".utf8))), "x")
        XCTAssertEqual(decoder.decode(SandboxExecOutput(seq: 3, stream: "stdout", data: Data(e[1...]))), "é!")
    }
}
