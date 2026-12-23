// Step-up (go/api internal/auth/stepup.go): a second factor proved for one
// action, spent by the one request that performs it.
//
//  1. The route refuses 403 otp_required with meta {methods, action, target,
//     step_up: true}.
//  2. The person proves a factor for that action and target
//     (POST /auth/otp/verify {method, code|assertion, action, target}); the
//     answer is a single-use token good for five minutes.
//  3. The request is sent again with the token as the X-Step-Up header.
//
// A refusal without meta.step_up asks for a re-auth instead (an admin route
// whose session has not proved its authenticator): proving a factor opens
// the session's window and the request is sent again as it was.
//
// The SDK does steps 1 and 3 for every request and stream connect when
// `InferenceClient.stepUp` is set. Step 2 is the app's: it asks the person.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A 403 `otp_required` refusal: what the person is asked to confirm.
/// Read off the problem's `meta` (go/api stepUpRequiredMeta).
public struct StepUpChallenge: Sendable, Equatable {
    /// The header a stepped-up request carries its token in.
    public static let header = "X-Step-Up"

    /// The refusal's `meta`, as sent.
    public var meta: [String: JSONValue]
    /// The refusal's `detail` ("Confirm this action").
    public var detail: String?

    /// A step-up for one action (meta.step_up): the answer is a token for
    /// the retry. False: a re-auth, answered without a token.
    public var isStepUp: Bool { meta["step_up"]?.boolValue == true }
    /// The action, when the refusal named one.
    public var action: StepUpAction? { meta["action"]?.stringValue.flatMap { $0.isEmpty ? nil : StepUpAction(rawValue: $0) } }
    /// The target the step-up is bound to (the request, a run and scope), if any.
    public var target: String? { meta["target"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
    /// The factors that may answer, the account's default first.
    public var methods: [SecondFactor] { (meta["methods"]?.arrayValue ?? []).compactMap { $0.stringValue.map(SecondFactor.init) } }
    /// For an account answered with an emailed code: whether this refusal
    /// sent one (false: one is pending, or codes were asked for too often).
    public var codeSent: Bool? { meta["code_sent"]?.boolValue }
    /// Seconds until another emailed code may be asked for.
    public var retryAfter: Int? { meta["retry_after"]?.doubleValue.map { Int($0.rounded(.up)) } }

    public init(meta: [String: JSONValue], detail: String? = nil) {
        self.meta = meta
        self.detail = detail
    }

    /// The challenge in an API error: 403 with problem type `…/otp_required`.
    /// nil for anything else.
    public init?(_ error: Error) {
        guard let error = error as? InferenceError, case .http(403, let body) = error,
              error.problem?.code == ErrorCode.otpRequired.rawValue else { return nil }
        let object = try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        self.init(meta: object?["meta"]?.objectValue ?? [:], detail: object?["detail"]?.stringValue)
    }
}

/// What the person's confirmation gave the request to send again with.
public enum StepUpAnswer: Sendable, Equatable {
    /// A step-up token: sent as `X-Step-Up` on the retry.
    case token(String)
    /// A re-auth: the session's window is open; the retry carries nothing new.
    case reauthenticated
}

/// Answers `otp_required` for a client: asks the person to prove a factor
/// (a passkey, an authenticator code) and returns what the retry sends.
/// Throw to fail the request (the person cancelled): the error is what the
/// caller gets.
///
/// `client` is the client whose request was refused, with `stepUp` cleared,
/// for the verify calls the handler makes.
public protocol InferenceStepUpHandler: Sendable {
    func stepUp(_ challenge: StepUpChallenge, client: InferenceClient) async throws -> StepUpAnswer
}

public extension InferenceClient {
    /// Calls an API endpoint the SDK has no typed method for, with a JSON
    /// body, and returns the envelope's `data` as JSON. Same auth, headers,
    /// 401 refresh, failure reporting and step-up as every other call.
    func call(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> JSONValue {
        var req = request(path, method: method)
        if let body { req.httpBody = try Self.encoder.encode(body) }
        let data = try await send(req)
        if data.isEmpty { return .null }
        return try decode(data)
    }
}
