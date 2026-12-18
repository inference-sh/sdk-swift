import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import InferenceSDK

/// `InferenceClient.teamId` names the workspace requests act in (X-Team-ID,
/// go/api auth oauthWorkspace): on every request and on the chat stream,
/// and nothing when it is nil.
final class WorkspaceTests: XCTestCase {
    private static let teams = #"""
    {"data":[
      {"id":"t-personal","short_id":"p","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","type":"personal","name":"Ada","username":"ada","avatar_url":"","email":"","setup_completed":true,"max_concurrency":1,"status":"active","role":"owner"},
      {"id":"t-acme","short_id":"a","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","type":"team","name":"Acme","username":"acme","avatar_url":"https://x/a.png","email":"","setup_completed":true,"max_concurrency":1,"status":"active","role":"member","org_name":"Acme Inc"}
    ]}
    """#

    func testHeaderOnEveryRequest() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { _, _ in .json(Self.teams) }

        let listed = try await client.teams.list()
        XCTAssertEqual(listed.map(\.id), ["t-personal", "t-acme"])
        XCTAssertEqual(listed.last?.role, .member)

        client.teamId = "t-acme"
        _ = try await client.teams.list()
        var copy = client
        copy.teamId = nil
        _ = try await copy.teams.list()
        client.teamId = ""
        _ = try await client.teams.list()

        XCTAssertEqual(StubProtocol.recorded.map { $0.request.value(forHTTPHeaderField: "X-Team-ID") },
                       [nil, "t-acme", nil, nil])
    }

    func testHeaderOnTheChatStream() async throws {
        var client = InferenceClient(apiKey: "k")
        client.teamId = "t-acme"
        client.transport = StubProtocol.start { _, _ in
            .json(#"{"type":"about:blank","title":"Not found","status":404}"#, status: 404)
        }
        do {
            for try await _ in client.chatStream(chatId: "c1") {}
        } catch {}
        let stream = try XCTUnwrap(StubProtocol.recorded.first { $0.path.hasSuffix("/chats/c1/stream") })
        XCTAssertEqual(stream.request.value(forHTTPHeaderField: "X-Team-ID"), "t-acme")
    }

    func testWorkspaceNotMember() async throws {
        var client = InferenceClient(apiKey: "k")
        client.teamId = "t-gone"
        client.transport = StubProtocol.start { _, _ in
            .json(#"{"type":"https://inference.sh/errors/workspace_not_member","title":"Forbidden","status":403,"detail":"You are not a member of this workspace. Pick another workspace."}"#,
                  status: 403)
        }
        do {
            _ = try await client.teams.me()
            XCTFail("expected a refusal")
        } catch let error as InferenceError {
            XCTAssertTrue(error.isWorkspaceNotMember)
        }
        XCTAssertFalse(InferenceError.http(status: 403, body: #"{"type":"x/forbidden"}"#).isWorkspaceNotMember)
        XCTAssertFalse(InferenceError.http(status: 401, body: #"{"type":"x/workspace_not_member"}"#).isWorkspaceNotMember)
    }
}
