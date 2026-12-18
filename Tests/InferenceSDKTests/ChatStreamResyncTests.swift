import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import InferenceSDK

/// The stream drops mid-turn and the turn's last events (the run completing,
/// the final message) go out while it is down. The API does not replay them:
/// the session refetches the chat on reconnect (js onReconnect resync), or it
/// would show the turn as running forever.
final class ChatStreamResyncTests: XCTestCase {
    /// What the stub serves, switched from "busy" to "done" by the test.
    private final class Server: @unchecked Sendable {
        let lock = NSLock()
        var done = false
        var streams = 0

        func chat() -> ChatDTO {
            lock.lock(); defer { lock.unlock() }
            var chat = ChatDTO(id: "c1", visibility: .private, status: done ? .idle : .busy,
                               agentData: ChatData(), origin: .ui)
            if !done { chat.activeRun = AgentRunDTO(id: "r1", visibility: .private, state: .working) }
            chat.chatMessages = [
                ChatMessageDTO(id: "m1", visibility: .private, order: 1, status: .ready, role: .user,
                               content: [ChatMessageContent(type: .text, text: "make audio")]),
                ChatMessageDTO(id: "m2", visibility: .private, order: 2, status: done ? .ready : .pending,
                               role: .assistant,
                               content: [ChatMessageContent(type: .text, text: done ? "Here is your audio." : "")]),
            ]
            return chat
        }

        func respond(_ req: URLRequest) -> StubProtocol.Response {
            switch req.url?.path {
            case "/chats/c1":
                let data = try! InferenceClient.encoder.encode(["data": chat()])
                return StubProtocol.Response(body: data)
            case "/chats/c1/stream":
                lock.lock()
                streams += 1
                let first = streams == 1
                lock.unlock()
                // The first connection carries a token, then the server closes
                // it; the turn ends before the client is back. Later ones
                // carry an event for another chat, so reconnects never run
                // out (that path refetches too).
                let sse = first
                    ? "event: delta\ndata: {\"resource_id\":\"m2\",\"delta\":{\"response\":\"Here\"}}\n\n"
                    : "event: chats\ndata: {\"data\":{\"id\":\"c2\",\"status\":\"idle\"},\"fields\":[\"id\",\"status\"]}\n\n"
                if first { lock.lock(); done = true; lock.unlock() }
                return StubProtocol.Response(headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            default:
                return .init(status: 404, body: Data())
            }
        }
    }

    @MainActor
    func testReconnectRefetchesTheTurnThatEndedWhileDown() async throws {
        let server = Server()
        var client = InferenceClient(apiKey: "k")
        client.transport = StubProtocol.start { req, _ in server.respond(req) }
        let session = AgentChatSession(client: client, agent: "a/b")
        var turnEnded = false
        session.callbacks.onTurnEnd = { _ in turnEnded = true }
        session.setChatId("c1")
        defer { session.reset() }

        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, session.state.chat?.isBusy ?? true {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(session.state.chat?.isBusy, false, "still busy after the reconnect")
        XCTAssertNil(session.state.chat?.activeRun)
        XCTAssertTrue(turnEnded)
        let reply = try XCTUnwrap(session.state.messages.first { $0.id == "m2" })
        XCTAssertEqual(reply.status, .ready)
        XCTAssertEqual(reply.content?.first?.text, "Here is your audio.")
        XCTAssertEqual(session.state.messages.map(\.id), ["m1", "m2"])
    }

    // MARK: Streamed text vs the server's saved copy (reducer.test.ts keepStreamedBlocks)

    private func reply(_ status: ChatMessageStatus, _ text: String?) -> ChatMessageDTO {
        ChatMessageDTO(id: "m2", visibility: .private, order: 2, status: status, role: .assistant,
                       content: text.map { [ChatMessageContent(type: .text, text: $0)] })
    }

    /// Mid-turn the server sends the message as saved (still pending, no
    /// text yet) while deltas have built most of it: the shown text stays.
    /// The ready message's text then wins.
    func testServerCopyBehindTheStreamKeepsTheStreamedText() {
        var state = chatReducer(.initial, .updateMessage(reply(.pending, "")))
        state = chatReducer(state, .deltaToken(messageId: "m2", ["response": .string("Here is your audio, generated")]))
        state = chatReducer(state, .updateMessage(reply(.pending, "")))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio, generated")
        state = chatReducer(state, .updateMessage(reply(.pending, nil)))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio, generated")
        state = chatReducer(state, .mergeMessageFields(FieldUpdate(fields: ["id", "status", "content"],
            values: ["id": "m2", "status": "pending", "content": .array([.object(["type": "text", "text": "Here"])])])))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio, generated")
        state = chatReducer(state, .updateMessage(reply(.ready, "Here is your audio.")))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio.")
        XCTAssertEqual(state.messages.first?.status, .ready)
    }

    /// A delta behind the text shown (a stream joined mid-message) keeps it.
    func testDeltaBehindTheShownTextKeepsIt() {
        var state = chatReducer(.initial, .updateMessage(reply(.pending, "Here is your audio")))
        state = chatReducer(state, .deltaToken(messageId: "m2", ["response": .string("Here")]))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio")
        state = chatReducer(state, .deltaToken(messageId: "m2", ["response": .string("Here is your audio, done")]))
        XCTAssertEqual(state.messages.first?.content?.first?.text, "Here is your audio, done")
    }
}
