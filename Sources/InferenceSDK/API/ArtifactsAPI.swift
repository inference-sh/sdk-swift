// Published artifact pages (go/api routes.go: /artifacts). Access as
// `client.artifacts`.
//
// The two calls a host that shows a page needs, as js/app does
// (packages/ui/src/artifact): the frame URL on the user-content domain, and
// the page's runtime calls (window.inferencesh.db / .user), performed with the
// viewer's session because the page itself has no credential.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ArtifactsAPI: Sendable {
    let client: InferenceClient
    init(_ client: InferenceClient) { self.client = client }

    /// GET /artifacts/{id}/frame: where to embed the page. `version` is a
    /// version id (or short id), nil for the live one; `theme` is "light" or
    /// "dark", so the page opens in it.
    public func frame(_ id: String, version: String? = nil, theme: String? = nil) async throws -> ArtifactFrameDTO {
        var query: [URLQueryItem] = []
        if let version, !version.isEmpty { query.append(URLQueryItem(name: "version", value: version)) }
        if theme == "light" || theme == "dark" { query.append(URLQueryItem(name: "theme", value: theme)) }
        return try await client.decode(client.send(client.request("artifacts/\(id)/frame", method: "GET", query: query)))
    }

    /// The page runtime's calls a host answers (js createArtifactRuntimeHandler):
    /// db.get, db.list, db.set, db.update, db.delete and user.get. Anything else
    /// throws `ArtifactRuntimeError.unknownMethod`.
    public func runtimeCall(_ id: String, method: String, params: [String: JSONValue]) async throws -> JSONValue {
        let ops = ["db.get": "get", "db.list": "list", "db.set": "set", "db.update": "update", "db.delete": "delete"]
        if let op = ops[method] {
            let req = try client.request("artifacts/\(id)/data/\(op)", body: Self.dataRequest(params))
            let data: JSONValue? = try await client.decode(client.send(req))
            return data ?? .null
        }
        if method == "user.get" {
            let data: JSONValue? = try await client.decode(client.send(client.request("artifacts/\(id)/viewer", method: "GET")))
            return data ?? .null
        }
        throw ArtifactRuntimeError.unknownMethod(method)
    }

    /// js artifactDataRequest: the page's params as the generated
    /// ArtifactDataRequest (the fields a data call takes, nothing else).
    static func dataRequest(_ params: [String: JSONValue]) -> ArtifactDataRequest {
        var req = ArtifactDataRequest()
        switch params["collection"] {
        case .string(let s): req.collection = s
        case .number(let n): req.collection = n == n.rounded() ? String(Int(n)) : String(n)
        default: break
        }
        if case .string(let s) = params["doc_id"], !s.isEmpty { req.docId = s }
        if case .object(let o) = params["data"] { req.data = o }
        if case .number(let n) = params["limit"] { req.limit = Int(n) }
        if case .string(let s) = params["cursor"] { req.cursor = s }
        if case .string(let s) = params["order"] { req.order = s }
        if case .object(let o) = params["where"] { req.where = o }
        return req
    }
}

/// A page runtime call the host doesn't answer.
public enum ArtifactRuntimeError: Error, LocalizedError, Equatable {
    case unknownMethod(String)

    public var errorDescription: String? {
        switch self {
        case .unknownMethod(let method): return "This app can't answer \(method)."
        }
    }
}

public extension InferenceClient {
    var artifacts: ArtifactsAPI { ArtifactsAPI(self) }
}
