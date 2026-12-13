import Foundation
import XCTest
@testable import InferenceSDK

/// Projects (sdk-js projects.ts), pins (js/app internal/pins.ts) and filing
/// a chat: paths, methods, bodies and decoding.
final class ProjectsPinsTests: XCTestCase {
    private let project = #"{"id":"p1","short_id":"p1","created_at":"","updated_at":"","user_id":"u","team_id":"t","visibility":"team","name":"Launch","description":"","type":"other"}"#

    func testProjectsEndpoints() async throws {
        var client = InferenceClient(apiKey: "k")
        let project = self.project
        client.transport = StubProtocol.start { req, _ in
            if req.url?.path == "/projects/list" {
                return .json(#"{"data":{"items":[\#(project)],"next_cursor":"","prev_cursor":"","has_next":false,"has_previous":false,"items_per_page":20}}"#)
            }
            if req.httpMethod == "DELETE" { return .json(#"{"data":null}"#) }
            return .json(#"{"data":\#(project)}"#)
        }

        let page = try await client.projects.list(CursorListRequest(limit: 20))
        XCTAssertEqual(page.items?.first?.name, "Launch")
        let got = try await client.projects.get("p1")
        XCTAssertEqual(got.type, .other)
        _ = try await client.projects.create(ProjectCreateRequest(name: "Launch", type: .other))
        _ = try await client.projects.update("p1", ProjectUpdateRequest(name: "Launch v2"))
        try await client.projects.delete("p1")

        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/projects/list", "/projects/p1", "/projects", "/projects/p1", "/projects/p1"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["POST", "GET", "POST", "PATCH", "DELETE"])
        let created = try JSONSerialization.jsonObject(with: r[2].body) as? [String: String]
        XCTAssertEqual(created, ["name": "Launch", "type": "other"])
        XCTAssertEqual(String(decoding: r[3].body, as: UTF8.self), #"{"name":"Launch v2"}"#)
    }

    func testPinsEndpoints() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { req, _ in
            if req.httpMethod == "GET" { return .json(#"{"data":null}"#) }
            return .json(#"{"data":{"chats":["c2","c1"],"projects":["p1"]}}"#)
        }

        let none = try await client.pins.get()
        XCTAssertEqual(none, [:])
        let pinned = try await client.pins.pin("chats", "c2")
        XCTAssertEqual(pinned["chats"], ["c2", "c1"])
        try await client.pins.unpin("chats", "c3")
        try await client.pins.order("chats", ["c2", "c1"])

        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/pins", "/pins/chats/c2", "/pins/chats/c3", "/pins/chats"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["GET", "PUT", "DELETE", "PUT"])
        XCTAssertEqual(String(decoding: r[3].body, as: UTF8.self), #"{"ids":["c2","c1"]}"#)
    }

    func testSetProject() async throws {
        var client = InferenceClient(apiKey: "k")
        let chat = ChatDTO(id: "c1", updatedAt: "2026-12-09T10:00:00Z", visibility: .private, projectId: "p1",
                           status: .idle, name: "n", agentData: ChatData(), origin: .ui,
                           lastMessage: ChatLastMessageDTO(role: .user, text: "hi", createdAt: "2026-12-09T10:00:00Z"))
        let body = String(decoding: try InferenceClient.encoder.encode(chat), as: UTF8.self)
        client.transport = StubProtocol.start { _, _ in .json(#"{"data":\#(body)}"#) }

        let filed = try await client.chats.setProject("c1", projectId: "p1")
        XCTAssertEqual(filed.projectId, "p1")
        XCTAssertEqual(filed.lastMessage?.role, .user)
        try await client.chats.setProject("c1", projectId: nil)

        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/chats/c1/project", "/chats/c1/project"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["POST", "POST"])
        XCTAssertEqual(String(decoding: r[0].body, as: UTF8.self), #"{"project_id":"p1"}"#)
        // Out of its project: no project_id, which the api reads as null.
        XCTAssertEqual(String(decoding: r[1].body, as: UTF8.self), "{}")
    }
}
