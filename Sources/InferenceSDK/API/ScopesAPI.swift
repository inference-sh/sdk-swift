// GET /scopes: the scope catalogue, the same for everyone (go/api
// auth.Public). Asked before sign-in, so it sends no credential.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public extension InferenceClient {
    /// GET /scopes on `baseURL` without a credential: every scope, the
    /// presets, the account scopes and `loginPreset`, what a sign-in asks
    /// for. Throws `InferenceError.http` on non-2xx.
    static func scopes(baseURL: URL = URL(string: "https://api.inference.sh")!) async throws -> ScopesResponse {
        try await scopes(baseURL: baseURL, transport: .shared)
    }

    internal static func scopes(baseURL: URL, transport: HTTPTransport) async throws -> ScopesResponse {
        var req = URLRequest(url: baseURL.appendingPathComponent("scopes"))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, status) = try await transport.perform(req, upload: nil)
        guard (200..<300).contains(status) else {
            throw InferenceError.http(status: status, body: String(decoding: data.prefix(2000), as: UTF8.self))
        }
        do {
            return try decoder.decode(Envelope<ScopesResponse>.self, from: data).data
        } catch let error as DecodingError {
            throw InferenceError(error, reading: ScopesResponse.self)
        }
    }
}
