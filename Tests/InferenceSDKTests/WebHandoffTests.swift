import XCTest
@testable import InferenceSDK

final class WebHandoffTests: XCTestCase {
    private let ok = #"{"data":{"code":"c1","url":"https://app.inference.sh/auth/handoff#code=c1","expires_at":"2026-12-16T12:01:00Z"}}"#

    func testPostsRedirectWithBearerAndDecodes() async throws {
        var client = InferenceClient(apiKey: "k1")
        client.transport = StubProtocol.start { [ok] _, _ in .json(ok) }
        let r = try await client.webHandoff(redirectTo: "/chats/abc")
        XCTAssertEqual(r.code, "c1")
        XCTAssertEqual(r.url, "https://app.inference.sh/auth/handoff#code=c1")
        XCTAssertEqual(r.expiresAt, "2026-12-16T12:01:00Z")
        let rec = try XCTUnwrap(StubProtocol.recorded.first)
        XCTAssertEqual(rec.request.httpMethod, "POST")
        XCTAssertEqual(rec.path, "/auth/web-handoff")
        XCTAssertEqual(rec.authorization, "Bearer k1")
        let body = try JSONSerialization.jsonObject(with: rec.body) as? [String: Any]
        XCTAssertEqual(body?["redirect_to"] as? String, "/chats/abc")
    }

    func testNilRedirectSendsEmptyBody() async throws {
        var client = InferenceClient(apiKey: "k1")
        client.transport = StubProtocol.start { [ok] _, _ in .json(ok) }
        _ = try await client.webHandoff()
        let body = try JSONSerialization.jsonObject(with: StubProtocol.recorded[0].body) as? [String: Any]
        XCTAssertEqual(body?.count, 0)
    }

    func test401RefreshesAndRetries() async throws {
        let provider = RefreshingAuthProvider(
            tokens: OAuthTokens(accessToken: "old", refreshToken: "infrt-1", expiresAt: Date().addingTimeInterval(600)),
            refresh: { _ in OAuthTokens(accessToken: "new", refreshToken: "infrt-2", expiresAt: Date().addingTimeInterval(600)) })
        var client = InferenceClient(auth: provider)
        client.transport = StubProtocol.start { [ok] req, _ in
            req.value(forHTTPHeaderField: "Authorization") == "Bearer new"
                ? .json(ok)
                : .json(#"{"title":"unauthorized","status":401}"#, status: 401)
        }
        let r = try await client.webHandoff(redirectTo: "/")
        XCTAssertEqual(r.code, "c1")
        XCTAssertEqual(StubProtocol.recorded.map(\.authorization), ["Bearer old", "Bearer new"])
        XCTAssertEqual(StubProtocol.recorded.map(\.path), ["/auth/web-handoff", "/auth/web-handoff"])
    }

    func test403And404SurfaceAsHTTPErrors() async {
        for status in [403, 404] {
            var client = InferenceClient(apiKey: "k1")
            client.transport = StubProtocol.start { _, _ in .json(#"{"title":"no"}"#, status: status) }
            do {
                _ = try await client.webHandoff(redirectTo: "/")
                XCTFail("expected \(status)")
            } catch InferenceError.http(let got, _) {
                XCTAssertEqual(got, status)
            } catch {
                XCTFail("unexpected \(error)")
            }
            XCTAssertEqual(StubProtocol.recorded.count, 1)
        }
    }

    func testQueryValue() {
        let url = URL(string: "https://app.inference.sh/login?redirect=%2Fchats&x=&redirect=2")!
        XCTAssertEqual(url.queryValue("redirect"), "/chats")
        XCTAssertEqual(url.queryValue("x"), "")
        XCTAssertNil(url.queryValue("missing"))
    }
}
