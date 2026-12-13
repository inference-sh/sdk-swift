// Mirrors js/sdk-js/src/api/projects.ts. Access as `client.projects`.
//
// Divergence from JS, beyond the Response<T> unwrap shared by every API
// struct here (see ChatsAPI.swift): create and update take the generated
// ProjectCreateRequest / ProjectUpdateRequest (go/api apitypes), where js
// takes its hand-written ProjectCreateBody / ProjectUpdateBody.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ProjectsAPI: Sendable {
    let client: InferenceClient
    init(_ client: InferenceClient) { self.client = client }

    /// POST /projects/list: cursor-paginated projects.
    public func list(_ params: CursorListRequest? = nil) async throws -> CursorListResponse<ProjectDTO> {
        try await client.cursorList("projects/list", params)
    }

    /// GET /projects/{id}.
    public func get(_ projectId: String) async throws -> ProjectDTO {
        try await client.decode(client.send(client.request("projects/\(projectId)", method: "GET")))
    }

    /// POST /projects.
    public func create(_ data: ProjectCreateRequest) async throws -> ProjectDTO {
        try await client.decode(client.send(client.request("projects", body: data)))
    }

    /// PATCH /projects/{id}: only the fields sent are written.
    public func update(_ projectId: String, _ data: ProjectUpdateRequest) async throws -> ProjectDTO {
        try await client.decode(client.send(client.request("projects/\(projectId)", method: "PATCH", body: data)))
    }

    /// DELETE /projects/{id}.
    public func delete(_ projectId: String) async throws {
        _ = try await client.send(client.request("projects/\(projectId)", method: "DELETE"))
    }
}

public extension InferenceClient {
    var projects: ProjectsAPI { ProjectsAPI(self) }
}
