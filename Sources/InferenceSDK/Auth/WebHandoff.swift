// Web session handoff (go/api: POST /auth/web-handoff). An app signed in with
// OAuth signs a web view into app.inference.sh with its own credential.
//
// Exposed as `client.webHandoff(redirectTo:)` rather than `client.auth.…`:
// `client.auth` is the token provider.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public extension InferenceClient {
    /// POST /auth/web-handoff: a single-use code (60 s) that signs a browser
    /// into app.inference.sh as this client's user and team. Open the returned
    /// `url` as is in the web view whose cookie store should hold the session;
    /// the page redeems the code and loads `redirectTo`.
    ///
    /// `redirectTo` is a path (`/chats/abc`) or an https://app.inference.sh
    /// URL; nil lets the server pick. The token is the client's usual bearer:
    /// a 401 is retried once after a forced refresh. The server answers 403
    /// for a credential that is not an app's OAuth token, or one without web
    /// scopes. Never cache or log the code or the URL.
    func webHandoff(redirectTo: String? = nil) async throws -> WebHandoffResponse {
        try await decode(send(request("auth/web-handoff", body: WebHandoffRequest(redirectTo: redirectTo))))
    }
}
