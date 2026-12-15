import Foundation
import XCTest
@testable import InferenceSDK

/// Artifacts (js/app packages/ui/src/artifact): the frame URL and the page
/// runtime's calls: paths, methods, bodies and decoding.
final class ArtifactsAPITests: XCTestCase {
    func testFrame() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { _, _ in
            .json(#"{"data":{"artifact_id":"a1","version_id":"v1","version_short_id":"s1","embed_url":"https://a1.content.test/_t?t=x","top_url":"https://a1-top.content.test/_t?t=x","exchange":true}}"#)
        }
        let frame = try await client.artifacts.frame("a1", version: "v1", theme: "dark")
        XCTAssertEqual(frame.embedUrl, "https://a1.content.test/_t?t=x")
        XCTAssertTrue(frame.exchange)
        let r = StubProtocol.recorded
        XCTAssertEqual(r.first?.path, "/artifacts/a1/frame")
        XCTAssertEqual(r.first?.request.httpMethod, "GET")
        let query = r.first?.request.url?.query ?? ""
        XCTAssertTrue(query.contains("version=v1"))
        XCTAssertTrue(query.contains("theme=dark"))
    }

    func testRuntimeCalls() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { req, _ in
            if req.url?.path.hasSuffix("/viewer") == true { return .json(#"{"data":{"id":"u1","name":"Ada"}}"#) }
            return .json(#"{"data":{"documents":[],"next_cursor":""}}"#)
        }
        let list = try await client.artifacts.runtimeCall("a1", method: "db.list", params: [
            "collection": .string("todos"), "limit": .number(5), "cursor": .null, "evil": .string("x"),
        ])
        XCTAssertEqual(list, .object(["documents": .array([]), "next_cursor": .string("")]))
        let user = try await client.artifacts.runtimeCall("a1", method: "user.get", params: [:])
        XCTAssertEqual(user, .object(["id": .string("u1"), "name": .string("Ada")]))
        do {
            _ = try await client.artifacts.runtimeCall("a1", method: "fs.read", params: [:])
            XCTFail("expected unknownMethod")
        } catch let e as ArtifactRuntimeError {
            XCTAssertEqual(e, .unknownMethod("fs.read"))
        }
        let r = StubProtocol.recorded
        XCTAssertEqual(r.map(\.path), ["/artifacts/a1/data/list", "/artifacts/a1/viewer"])
        XCTAssertEqual(r.map { $0.request.httpMethod }, ["POST", "GET"])
        let body = try JSONSerialization.jsonObject(with: r[0].body) as? [String: Any]
        XCTAssertEqual(body?["collection"] as? String, "todos")
        XCTAssertEqual(body?["limit"] as? Int, 5)
        XCTAssertNil(body?["evil"])
        XCTAssertNil(body?["cursor"])
    }
}
