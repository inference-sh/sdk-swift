import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import InferenceSDK

/// `InferenceClient.stepUp`: a 403 otp_required is answered by the handler
/// and the request sent again once, with the X-Step-Up token.
final class StepUpTests: XCTestCase {
    static let refusal = #"""
    {"type":"https://inference.sh/errors/otp_required","title":"Forbidden","status":403,"detail":"Confirm this action",
     "meta":{"methods":["passkey","totp"],"action":"run_scope_grant","target":"run1|store:pricing","step_up":true}}
    """#
    static let reauth = #"""
    {"type":"https://inference.sh/errors/otp_required","title":"Forbidden","status":403,"detail":"Confirmation required",
     "meta":{"methods":["totp"]}}
    """#
    static let interrupt = #"""
    {"data":{"id":"i1","short_id":"i1","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","user_id":"u1","team_id":"t1",
     "visibility":"private","run_id":"run1","chat_id":"c1","reason":"run_scope","source":"api","status":"resolved"}}
    """#

    final class Handler: InferenceStepUpHandler, @unchecked Sendable {
        let lock = NSLock()
        var seen: [StepUpChallenge] = []
        var clientHadHandler: [Bool] = []
        let answer: Result<StepUpAnswer, Error>
        init(_ answer: Result<StepUpAnswer, Error>) { self.answer = answer }
        func stepUp(_ challenge: StepUpChallenge, client: InferenceClient) async throws -> StepUpAnswer {
            lock.lock()
            seen.append(challenge)
            clientHadHandler.append(client.stepUp != nil)
            lock.unlock()
            return try answer.get()
        }
    }

    struct Cancelled: Error {}

    func testChallengeReadsTheMeta() throws {
        let challenge = try XCTUnwrap(StepUpChallenge(InferenceError.http(status: 403, body: Self.refusal)))
        XCTAssertTrue(challenge.isStepUp)
        XCTAssertEqual(challenge.action, .stepUpRunScopeGrant)
        XCTAssertEqual(challenge.target, "run1|store:pricing")
        XCTAssertEqual(challenge.methods, [.passkey, .totp])
        XCTAssertEqual(challenge.detail, "Confirm this action")
        XCTAssertNil(StepUpChallenge(InferenceError.http(status: 401, body: Self.refusal)))
        XCTAssertNil(StepUpChallenge(InferenceError.http(status: 403, body: #"{"type":"https://inference.sh/errors/browser_session_required"}"#)))
        let reauth = try XCTUnwrap(StepUpChallenge(InferenceError.http(status: 403, body: Self.reauth)))
        XCTAssertFalse(reauth.isStepUp)
        XCTAssertNil(reauth.action)
    }

    func testRetriedOnceWithTheToken() async throws {
        let handler = Handler(.success(.token("tok-1")))
        var client = InferenceClient(apiKey: "k")
        client.stepUp = handler
        client.transport = StubProtocol.start { req, _ in
            req.value(forHTTPHeaderField: "X-Step-Up") == "tok-1" ? .json(Self.interrupt) : .json(Self.refusal, status: 403)
        }
        let resolved = try await client.resolveInterrupt("i1", decision: "allow")
        XCTAssertEqual(resolved.id, "i1")
        XCTAssertEqual(StubProtocol.recorded.map { $0.request.value(forHTTPHeaderField: "X-Step-Up") }, [nil, "tok-1"])
        XCTAssertEqual(StubProtocol.recorded.map(\.body), Array(repeating: StubProtocol.recorded[0].body, count: 2))
        XCTAssertEqual(handler.seen.map(\.action), [.stepUpRunScopeGrant])
        // The handler's own calls (verify) are not stepped up again.
        XCTAssertEqual(handler.clientHadHandler, [false])
    }

    func testSecondRefusalIsThrownNotAnswered() async throws {
        let handler = Handler(.success(.token("tok-1")))
        var client = InferenceClient(apiKey: "k")
        client.stepUp = handler
        let failures = Failures()
        client.onFailure = { failures.append($0) }
        client.transport = StubProtocol.start { _, _ in .json(Self.refusal, status: 403) }
        do {
            _ = try await client.resolveInterrupt("i1", decision: "allow")
            XCTFail("expected the refusal")
        } catch {
            XCTAssertNotNil(StepUpChallenge(error))
        }
        XCTAssertEqual(StubProtocol.recorded.count, 2)
        XCTAssertEqual(handler.seen.count, 1)
        XCTAssertEqual(failures.count, 1)
    }

    func testHandlerErrorFailsTheRequest() async throws {
        let handler = Handler(.failure(Cancelled()))
        var client = InferenceClient(apiKey: "k")
        client.stepUp = handler
        client.transport = StubProtocol.start { _, _ in .json(Self.refusal, status: 403) }
        do {
            _ = try await client.resolveInterrupt("i1", decision: "allow")
            XCTFail("expected the handler's error")
        } catch {
            XCTAssertTrue(error is Cancelled, "\(error)")
        }
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testReauthIsRetriedWithoutAToken() async throws {
        let handler = Handler(.success(.reauthenticated))
        var client = InferenceClient(apiKey: "k")
        client.stepUp = handler
        var calls = 0
        client.transport = StubProtocol.start { _, _ in
            calls += 1
            return calls == 1 ? .json(Self.reauth, status: 403) : .json(Self.interrupt)
        }
        _ = try await client.resolveInterrupt("i1", decision: "allow")
        XCTAssertEqual(StubProtocol.recorded.map { $0.request.value(forHTTPHeaderField: "X-Step-Up") }, [nil, nil])
    }

    func testWithoutAHandlerTheRefusalIsThrown() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { _, _ in .json(Self.refusal, status: 403) }
        do {
            _ = try await client.resolveInterrupt("i1", decision: "allow")
            XCTFail("expected the refusal")
        } catch {
            XCTAssertNotNil(StepUpChallenge(error))
        }
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testStreamConnectIsSteppedUp() async throws {
        let handler = Handler(.success(.token("tok-s")))
        var client = InferenceClient(apiKey: "k")
        client.stepUp = handler
        client.transport = StubProtocol.start { req, _ in
            req.value(forHTTPHeaderField: "X-Step-Up") == "tok-s"
                ? .json(#"{"type":"about:blank","title":"Not found","status":404}"#, status: 404)
                : .json(Self.refusal, status: 403)
        }
        do { for try await _ in client.chatStream(chatId: "c1") {} } catch {}
        let connects = StubProtocol.recorded.filter { $0.path.hasSuffix("/chats/c1/stream") }
        XCTAssertGreaterThanOrEqual(connects.count, 2)
        XCTAssertEqual(connects.prefix(2).map { $0.request.value(forHTTPHeaderField: "X-Step-Up") }, [nil, "tok-s"])
        XCTAssertEqual(handler.seen.count >= 1, true)
    }

    func testCallReturnsTheEnvelopeData() async throws {
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { _, _ in .json(#"{"data":{"step_up_token":"t","action":"export"}}"#) }
        let data = try await client.call("POST", "auth/otp/verify", body: ["method": "totp", "code": "123456"])
        XCTAssertEqual(data["step_up_token"]?.stringValue, "t")
        let sent = try JSONDecoder().decode(JSONValue.self, from: StubProtocol.recorded[0].body)
        XCTAssertEqual(sent, ["method": "totp", "code": "123456"])
        XCTAssertEqual(StubProtocol.recorded[0].path, "/auth/otp/verify")
        XCTAssertEqual(StubProtocol.recorded[0].authorization, "Bearer k")
    }

    func testScopesSendNoCredential() async throws {
        let transport = StubProtocol.start { _, _ in
            .json(#"{"data":{"login_preset":{"id":"login","label":"Login","description":"","scopes":["agents:read","approvals:write"]},"account_scopes":[{"value":"user:read","label":"read","description":"","group":"user"}]}}"#)
        }
        let scopes = try await InferenceClient.scopes(baseURL: URL(string: "https://api.example")!, transport: transport)
        XCTAssertEqual(scopes.loginPreset.scopes?.map(\.rawValue), ["agents:read", "approvals:write"])
        XCTAssertNil(StubProtocol.recorded[0].authorization)
        XCTAssertEqual(StubProtocol.recorded[0].request.httpMethod, "GET")
    }
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [InferenceError] = []
    func append(_ e: InferenceError) { lock.lock(); errors.append(e); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return errors.count }
}
