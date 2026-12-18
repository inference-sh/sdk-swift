import Foundation
import InferenceSDK
#if canImport(Combine)
import Combine
#endif

// The README's code, compiled (never run) so the examples can't drift from
// the API. Keep in sync when either changes.
private enum ReadmeExamples {
    static func workspaces(client: InferenceClient) async throws {
        let workspaces = try await client.teams.list()
        var acme = client
        acme.teamId = workspaces.first { $0.username == "acme" }?.id
        let chats = try await acme.chats.list()
        _ = chats
    }

    static func tasks(client: InferenceClient, taskId: String, imageData: Data) async throws {
        let task = try await client.tasks.run(ApiAppRunRequest(
            app: "infsh/flux-schnell",
            input: ["prompt": "a lighthouse at dawn, watercolor"]
        ))
        print(task.output)

        _ = try await client.tasks.run(ApiAppRunRequest(
            app: "my-app",
            setup: ["model": "schnell"],
            input: ["prompt": "hello"]
        ))

        _ = try await client.tasks.run(
            ApiAppRunRequest(app: "my-app", input: ["prompt": "hello"]),
            options: TaskRunOptions(
                onUpdate: { task in print("status:", task.status.rawValue) },
                onDelta: { delta, seq in print("delta \(seq):", delta) }
            )
        )

        let started = try await client.tasks.run(
            ApiAppRunRequest(app: "my-app", input: ["prompt": "hello"]),
            options: TaskRunOptions(wait: false)
        )
        print("started", started.id)
        _ = try await client.tasks.get(started.id)

        try await client.tasks.cancel(taskId)
        _ = try await client.tasks.getLogs(taskId)
        _ = try await client.tasks.list(CursorListRequest(limit: 20))

        let file = try await client.files.upload(imageData, filename: "photo.jpg", contentType: "image/jpeg")
        _ = try await client.tasks.run(ApiAppRunRequest(
            app: "my-image-app",
            input: ["image": .string(file.uri)]
        ))
    }

    @MainActor
    static func chat(client: InferenceClient) async {
        let session = AgentChatSession(client: client, agent: "my-team/support-agent@latest")
        session.onChange = { state in
            if let last = state.messages.last { print(last.role.rawValue, last.text) }
        }
        session.callbacks.onTurnEnd = { chat in print("agent finished") }
        await session.sendMessage("What can you help me with?")
    }

    #if canImport(Combine)  // ObservableObject: Apple platforms only
    @MainActor
    final class ChatModel: ObservableObject {
        @Published private(set) var state = AgentChatState.initial
        let session: AgentChatSession

        init(client: InferenceClient, agent: String) {
            session = AgentChatSession(client: client, agent: agent)
            session.onChange = { [weak self] in self?.state = $0 }
        }

        func send(_ text: String) { Task { await session.sendMessage(text) } }
        func stop() { session.stopGeneration() }
    }
    #endif

    @MainActor
    static func tools(session: AgentChatSession, invocation: ToolInvocationDTO, existingChatId: String, interruptId: String) async throws {
        try await session.approveTool(invocation.id)
        try await session.rejectTool(invocation.id, reason: "not now")
        if let options = try await session.getAlwaysAllowOptions(invocation.id),
           let narrowest = options.options?.first(where: { $0.key == options.default }) {
            print(narrowest.label)   // "npm test commands on laptop"
            try await session.alwaysAllowTool(invocation.id, option: narrowest.key)
        }
        let explanation = try await session.explainTool(invocation.id)
        print(explanation.riskLevel.rawValue, explanation.explanation)
        try await session.updateChatSettings(ChatSettingsRequest(allowAllTools: true))
        try await session.updateChatSettings(ChatSettingsRequest(disableHooks: true))
        _ = session.state.chat?.agentData.allowAllTools
        try await session.submitToolResult(invocation.id, result: #"{"form_data":{"size":"large"}}"#)
        try await session.resolveInterrupt(interruptId, decision: "allow")
        _ = invocation.widget
        _ = Widget.parse(string: "{}")

        session.setChatId(existingChatId)
        _ = await session.loadOlderMessages()
    }

    static func agents(client: InferenceClient, chatId: String) async throws {
        let request = ApiAgentRunRequest(agent: "my-team/support-agent@latest", input: MessageInput(text: "hello"))
        for try await message in client.runAgentStream(request) {
            print(message.status.rawValue, message.text)
            if message.status.isTerminal { break }
        }

        let agent = try await client.agents.getByName(namespace: "my-team", name: "support-agent")
        _ = try await client.agents.listVersions(agent.id)

        _ = try await client.chats.list(CursorListRequest(limit: 20))
        try await client.chats.stop(chatId)
        for try await event in client.chats.stream(chatId) {
            switch event {
            case .message(let message): print(message.text)
            case .chat(let chat): print("chat", chat.status.rawValue)
            case .delta(let messageId, let delta): print(messageId, delta)
            case .run, .chatFields, .messageFields, .runFields: break
            }
        }
    }

    final class Audio: Sendable {
        func start() {}
        func play(_ pcm: Data) {}
        func flush() {}
    }

    static func live(client: InferenceClient, microphone: Audio, player: Audio, micFrame: Data,
                     show: (String, LiveValue) -> Void) async throws {
        let (task, session) = try await client.live(ApiAppRunRequest(
            app: "xai/grok-voice",
            input: ["voice": "eve"],
            function: "talk"
        ))

        Task {
            for await event in session.events {
                switch event {
                case .state(.live): microphone.start()
                case .state(let state): print(state)
                case .binary(let pcm): player.play(pcm)
                case .patch(let patch): print(patch)
                case .clear: player.flush()
                case .error(let field, let message): print(field ?? "-", message)
                case .text(let text): print(text)
                }
            }
        }

        session.sendBinary(micFrame)
        session.sendPatch(["events": ["type": "text", "text": "hi"]])
        session.close()
        _ = try await client.tasks.watch(task.id)
        _ = try await client.sockets.open(task.id)

        let function = try await client.apps.getByName("xai/grok-voice").version?.functions?["talk"]
        let (form, live) = splitLiveSchema(function?.inputSchema)
        _ = (form, pcmFormat(binaryLiveField(live)?.media))

        let request = ApiAppRunRequest(app: "xai/grok-voice", input: [:], function: "talk")
        let (_, mapped) = try await client.live(request, options: OpenSocketOptions(
            inputSchema: function?.inputSchema,
            outputSchema: function?.outputSchema
        ))
        try mapped.sendField("audio", .binary(micFrame))
        try mapped.sendField("voice", .json("ara"))
        for await event in mapped.events {
            for update in mapped.updates(for: event) { show(update.field, update.value) }
        }
    }

    static func speech(client: InferenceClient, wavData: Data, reply: String) async throws {
        let stt = SpeechToText(client: client, app: "elevenlabs/stt")
        _ = try await stt.transcribe(wavData)
        let tts = TextToSpeech(client: client, app: "infsh/kokoro-tts")
        for try await audio in tts.synthesize(reply) { _ = audio }
    }

    static func authentication(
        openInBrowser: (URL, String?) async throws -> URL,
        saveToKeychain: @escaping @Sendable (OAuthTokens) -> Void,
        showSignIn: @escaping @Sendable () -> Void
    ) async throws {
        _ = InferenceClient(apiKey: "your-api-key")

        let registration = try await InferenceOAuth.register(
            clientName: "My App",
            redirectURIs: ["myapp://oauth/callback"]
        )
        let oauth = InferenceOAuth(clientId: registration.clientId)

        let request = oauth.authorizationRequest(
            redirectURI: "myapp://oauth/callback",
            scope: "agents:read agents:execute conversations:read conversations:write files:read files:write apps:read apps:execute apps:write"
        )
        let callbackURL = try await openInBrowser(request.url, request.callbackScheme)

        let tokens = try await oauth.completeAuthorization(callbackURL: callbackURL, request: request)

        let auth = RefreshingAuthProvider(
            tokens: tokens,
            oauth: oauth,
            onTokens: { saveToKeychain($0) },
            onSignedOut: { _ in showSignIn() }
        )
        _ = InferenceClient(auth: auth)

        if let refreshToken = await auth.tokens?.refreshToken {
            try await oauth.revoke(refreshToken)
        }
        await auth.clear()

        let device = try await oauth.startDeviceAuthorization()
        print("Open \(device.verificationURI) and enter \(device.userCode)")
        let deviceTokens = try await oauth.pollDeviceToken(device)
        _ = InferenceClient(auth: RefreshingAuthProvider(tokens: deviceTokens, oauth: oauth))

        _ = InferenceClient(auth: BackendTokens())
    }

    struct BackendTokens: InferenceAuthProvider {
        func bearerToken(forceRefresh: Bool) async throws -> String {
            try await fetchTokenFromMyBackend(forceRefresh: forceRefresh)
        }
        func fetchTokenFromMyBackend(forceRefresh: Bool) async throws -> String { "" }
    }

    static func sandboxes(client: InferenceClient) async throws {
        let sb = try await client.sandboxes.create(name: "build", vcpus: 2)
        let r = try await sb.run("ls -la /work")
        print(r.stdout, r.stderr, r.exitCode, r.ok)
        try r.check()

        try await sb.files.write("/work/a.py", "print('hi')")
        let out = try await sb.run(["python3", "/work/a.py"], cwd: "/work", env: ["CI": "1"], timeout: 30)
        let source = try await sb.files.readText("/work/a.py")
        let listing = try await sb.files.list("/work")
        _ = (out, source, listing)
        try await sb.stop()

        let stdout = try await client.sandboxes.withSandbox(name: "scratch") { sb in
            try await sb.run("uname -a").check().stdout
        }
        _ = stdout

        let server = try await sb.spawn("npm run dev", cwd: "/work/app")
        for try await chunk in server.output() {
            print(chunk.stream, chunk.text, terminator: "")
            if chunk.text.contains("ready") { break }
        }
        try await server.kill()

        try await sb.start()
        try await sb.refresh()
        _ = try await client.sandboxes.sandbox(sb.id)
        _ = try await Sandbox.list(client: client)
        _ = try await client.sandboxes.limits()
        try await sb.delete()
    }

    static func knowledge(client: InferenceClient, markdown: String) async throws {
        let entry = try await client.knowledge.create(KnowledgeCreateRequest(
            name: "standup-2026-09-27",
            description: "Standup transcript",
            type: .observation,
            version: KnowledgeVersionInput(
                content: KnowledgeFile(content: markdown),
                tags: ["transcript"]
            )
        ))
        _ = try await client.knowledge.getByName(namespace: entry.namespace, name: entry.name)
        _ = try await client.knowledge.list(CursorListRequest(limit: 20))
        _ = try await client.knowledge.listVersions(entry.id)
        try await client.knowledge.delete(entry.id)
    }

    static func errors(client: InferenceClient, request: ApiAppRunRequest, key: String) async {
        do {
            _ = try await client.tasks.run(request)
        } catch let error as InferenceError {
            print(error.localizedDescription)
        } catch let error as TaskRunError {
            print("task failed:", error.localizedDescription)
        } catch {}

        do {
            _ = try await client.tasks.run(request)
        } catch TaskRunError.cancelled(let task) where task.output != .null {
            print("cancelled, but it returned:", task.output)
        } catch TaskRunError.cancelled {
            print("cancelled before it returned anything")
        } catch {}

        _ = InferenceClient(
            baseURL: URL(string: "https://api.inference.sh")!,
            apiKey: key,
            onMessage: { notices in print(notices) }
        )
    }
}
