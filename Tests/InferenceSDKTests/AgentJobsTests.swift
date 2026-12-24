import Foundation
import XCTest
@testable import InferenceSDK

/// A chat's background jobs (js/app internal/agent-jobs.ts): paths, methods
/// and decoding.
final class AgentJobsTests: XCTestCase {
    private let running = #"{"id":"job_full_1","short_id":"j1","chat_id":"c1","kind":"agent","status":"running","description":"researcher: find the quote","resource_id":"c9","resource_type":"chat","tool_invocation_id":"ti1","started_at":"2026-12-18T10:00:00Z","ended_at":null}"#
    private let stopped = #"{"id":"job_full_1","short_id":"j1","chat_id":"c1","kind":"agent","status":"cancelled","description":"researcher: find the quote","resource_id":"c9","resource_type":"chat","tool_invocation_id":"ti1","started_at":"2026-12-18T10:00:00Z","ended_at":"2026-12-18T10:02:00Z"}"#

    func testListAndStop() async throws {
        var client = InferenceClient(apiKey: "k")
        let running = self.running, stopped = self.stopped
        client.transport = StubProtocol.start { req, _ in
            if req.httpMethod == "GET" { return .json(#"{"data":{"jobs":[\#(running)]}}"#) }
            return .json(#"{"data":\#(stopped)}"#)
        }

        let jobs = try await client.chats.agentJobs("c1")
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].shortId, "j1")
        XCTAssertEqual(jobs[0].kind, .agent)
        XCTAssertEqual(jobs[0].status, .running)
        XCTAssertEqual(jobs[0].toolInvocationId, "ti1")
        XCTAssertNil(jobs[0].endedAt)
        let job = try await client.chats.stopAgentJob("job_full_1")
        XCTAssertEqual(job.status, .cancelled)
        XCTAssertEqual(job.endedAt, "2026-12-18T10:02:00Z")

        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/chats/c1/agent-jobs", "/agent-jobs/job_full_1/stop"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["GET", "POST"])
    }

    /// A running call moved to the background answers with the job it became.
    func testMoveToBackground() async throws {
        var client = InferenceClient(apiKey: "k")
        let running = self.running
        client.transport = StubProtocol.start { _, _ in .json(#"{"data":\#(running)}"#) }
        let job = try await client.chats.moveToBackground("c1", callId: "ti1")
        XCTAssertEqual(job.status, .running)
        XCTAssertEqual(job.toolInvocationId, "ti1")
        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/chats/c1/tool-invocations/ti1/background"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["POST"])
    }

    /// A chat with no jobs: the api's `jobs` is null or empty.
    func testEmptyList() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { _, _ in .json(#"{"data":{"jobs":null}}"#) }
        let jobs = try await client.chats.agentJobs("c1")
        XCTAssertEqual(jobs.count, 0)
    }
}
