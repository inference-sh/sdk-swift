// Mirrors js/sdk-js/src/api/chats.ts. Access as `client.chats`.
//
// Divergence from JS, shared by every API struct here: methods return the
// decoded DTO directly instead of a `Response<T>` envelope — `decode` unwraps
// `{data, messages}` and routes `messages` to `client.onMessage`.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ChatsAPI: Sendable {
    let client: InferenceClient
    init(_ client: InferenceClient) { self.client = client }

    /// POST /chats/list: cursor-paginated chats.
    public func list(_ params: CursorListRequest? = nil) async throws -> CursorListResponse<ChatDTO> {
        try await client.cursorList("chats/list", params)
    }

    /// GET /chats/{id}.
    public func get(_ chatId: String) async throws -> ChatDTO {
        try await client.decode(client.send(client.request("chats/\(chatId)", method: "GET")))
    }

    /// PATCH /chats/{id}: the chat's name and description; only the fields
    /// set are written.
    public func update(_ chatId: String, _ data: ChatUpdateBody) async throws -> ChatDTO {
        try await client.decode(client.send(client.request("chats/\(chatId)", method: "PATCH", body: data)))
    }

    /// POST /chats/{id}/project: files the chat in the project; nil takes it
    /// out of its project. Answers with the chat (`project_id`, and
    /// `updated_at`: filing counts as activity).
    @discardableResult
    public func setProject(_ chatId: String, projectId: String?) async throws -> ChatDTO {
        try await client.decode(client.send(client.request("chats/\(chatId)/project",
                                                           body: ChatProjectRequest(projectId: projectId))))
    }

    /// DELETE /chats/{id}.
    public func delete(_ chatId: String) async throws {
        _ = try await client.send(client.request("chats/\(chatId)", method: "DELETE"))
    }

    /// GET /chats/{id}/status.
    public func getStatus(_ chatId: String) async throws -> ResourceStatusDTO {
        try await client.decode(client.send(client.request("chats/\(chatId)/status", method: "GET")))
    }

    /// POST /chats/{id}/stop: cancel the active run and pending tools. The
    /// stream then ends with a `cancelled` message.
    public func stop(_ chatId: String) async throws {
        _ = try await client.send(client.request("chats/\(chatId)/stop"))
    }

    /// GET /chats/{id}/agent-jobs: the chat's background jobs (work its
    /// agent started and no longer waits on), at most fifty, the running ones
    /// first and the newest first within each. A job the list does not hold
    /// has ended, unless fifty of the chat's jobs are running.
    public func agentJobs(_ chatId: String) async throws -> [AgentJobDTO] {
        let page: AgentJobsResponse = try await client.decode(client.send(client.request("chats/\(chatId)/agent-jobs", method: "GET")))
        return page.jobs ?? []
    }

    /// POST /agent-jobs/{id}/stop, by the job's full id (`AgentJobDTO.id`,
    /// not its short id). A job that had already ended comes back as it
    /// ended. A person's stop leaves a note the agent reads at its next turn.
    @discardableResult
    public func stopAgentJob(_ jobId: String) async throws -> AgentJobDTO {
        try await client.decode(client.send(client.request("agent-jobs/\(jobId)/stop")))
    }

    /// POST /chats/{id}/tool-invocations/{callId}/background: moves a
    /// running sub-agent, app or remote_exec call of the chat to the
    /// background. The call is answered at once, so the agent's turn goes
    /// on, and its work runs on as the job returned. Needs write access to
    /// the chat.
    @discardableResult
    public func moveToBackground(_ chatId: String, callId: String) async throws -> AgentJobDTO {
        try await client.decode(client.send(client.request("chats/\(chatId)/tool-invocations/\(callId)/background")))
    }

    /// POST /chats/{id}/send-now: the chat's turn takes up what the person
    /// queued now. Its running sub-agent, app and remote_exec calls move to
    /// the background and the turn goes on; with none to move the turn is
    /// stopped and the queue starts the next. Background jobs run on. With
    /// nothing queued it does nothing. Needs write access to the chat.
    public func sendNow(_ chatId: String) async throws {
        _ = try await client.send(client.request("chats/\(chatId)/send-now"))
    }

    /// POST /chats/messages/{id}/cancel: cancel a queued message.
    public func cancelMessage(_ messageId: String) async throws {
        _ = try await client.send(client.request("chats/messages/\(messageId)/cancel"))
    }

    /// GET /chats/{id}/stream as typed SSE events (the JS `stream()`; transport
    /// in ChatStream.swift, reconnect and inactivity timeout included).
    public func stream(_ chatId: String) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        client.chatStream(chatId: chatId)
    }
}

// MARK: - Namespaces (js: client.chats / client.tasks / client.agents / …)

public extension InferenceClient {
    var chats: ChatsAPI { ChatsAPI(self) }
}
