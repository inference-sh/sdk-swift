// The person's pins (go/api routes.go: /pins). Access as `client.pins`.
//
// sdk-js has no pins API: the web app keeps its own in
// js/app src/lib/internal/pins.ts. This mirrors that one.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the person pinned in the current workspace (go/api shared.Pins): per
/// kind (the resource's table: "chats", "agents", "apps", "projects",
/// "flows", "knowledge"), ids in their order, newest first. A list takes
/// `Filter(field: "pinned", operator: .opEqual, value: true)` to list the
/// pinned rows; ids the person can no longer see list nothing.
public typealias Pins = [String: [String]]

public struct PinsAPI: Sendable {
    let client: InferenceClient
    init(_ client: InferenceClient) { self.client = client }

    /// GET /pins.
    public func get() async throws -> Pins {
        try await pins(client.request("pins", method: "GET"))
    }

    /// PUT /pins/{kind}/{id}: pins id first in its kind, moving it if
    /// already pinned. Answers with all the pins.
    @discardableResult
    public func pin(_ kind: String, _ id: String) async throws -> Pins {
        try await pins(client.request("pins/\(kind)/\(id)", method: "PUT"))
    }

    /// DELETE /pins/{kind}/{id}. Answers with all the pins.
    @discardableResult
    public func unpin(_ kind: String, _ id: String) async throws -> Pins {
        try await pins(client.request("pins/\(kind)/\(id)", method: "DELETE"))
    }

    /// PUT /pins/{kind}: sets the kind's pins to ids, in that order (reorders,
    /// and pins or unpins in bulk). Answers with all the pins.
    @discardableResult
    public func order(_ kind: String, _ ids: [String]) async throws -> Pins {
        try await pins(client.request("pins/\(kind)", method: "PUT", body: PinsOrderRequest(ids: ids)))
    }

    /// The api answers `{"data": null}` when nothing is pinned.
    private func pins(_ req: URLRequest) async throws -> Pins {
        let pins: Pins? = try await client.decode(client.send(req))
        return pins ?? [:]
    }
}

public extension InferenceClient {
    var pins: PinsAPI { PinsAPI(self) }
}
