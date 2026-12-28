# Changelog

## Unreleased

## 0.45.0

Types matching api-v1821 (api de0c3b109). API key pause: `ApiKeyDTO.pausedAt` and `pausedReason`, and the error code `api_key_paused`. Engine allocation: `EngineDTO.allocation` (new types `EngineAllocation`, `AllocationAmount`, `AllocationRoom`, `AllocationSlots`, `AllocationGPUs`, `AllocationSandboxGPUs`, `AllocationNewSandboxes`, `AllocationOthers`, `AllocationUnit`, `AllocationTakes` and `AllocationRefusal`). Sandbox disk policy: `EngineCapacity.sandboxDisk` (`SandboxDisk`, `SandboxDiskPolicy`, `SandboxDiskKept`, `SandboxDiskLimit`). Desktop types: `DesktopAction`, `DesktopActionKind`, `DesktopPoint`, `DesktopRegion`, `DesktopResult`, `DesktopScreenshot`, `DesktopSize`, `DesktopTypes` and `DesktopUpload`. `ErrorAction` and `ErrorActionMeta` on `DeployWarning.action` and `ScopeRefusedMeta.action`. Also `StartSandboxRequest.waitForStartSlot` and `CreateSandboxRequest.waitForStartSlot`, `InternalToolsConfig.sandbox` and `SandboxLimitsDTO.gpuDefault` (`SandboxGPUDefault`). `SandboxLimitsDTO.gpuDefault` is required, so decoding limits from an API older than api-v1821 fails. No types removed. `SandboxFileTransferDTO.run` stays `SandboxExecRun` by hand.

`client.chats.moveToBackground(chatId, callId:)`: POST /chats/{id}/tool-invocations/{callId}/background (api-v1792 and later) moves a running sub-agent, app or remote_exec call to the background and returns the `AgentJobDTO` it became.

## 0.44.0

Types matching api-v1799 (api 677460905), on top of the api-v1791 regen. GPU sandboxes: `CreateSandboxRequest.gpu` (whole GPUs, asked for as an app asks), `SandboxDTO.gpu`, `gpuModel` and `priceEstimate` (new type `SandboxPriceEstimate`), `SandboxLimitsDTO.gpusPerSandbox` and `bigDiskMaxMib`, `CapacitySandboxGPU`, `EngineCapacity.sandboxGpus`, `EngineCapacityPolicy.gpuSandboxes` and `EngineCapability.sandboxGPUs`. `SandboxLimitsDTO.gpusPerSandbox` is required, so decoding limits from an API older than api-v1799 fails. Sandbox pause: statuses `pausing`, `paused` and `resuming`, `SandboxDesiredState.sandboxDesiredPaused`, `SandboxDTO.pausedAt`, `pauseExpiresAt`, `pausedMemoryBytes`, `processesLostAt` and `pauseFailedAt`, and `EngineCapability.sandboxPause` and `sandboxRepauseDiff`. Desktop image: `SandboxImage` (`.default`, `.desktop`: Xfce, Chromium, noVNC on port 6080) on `CreateSandboxRequest.image`. Also `InternalToolsConfig.view` (api#2988), `ResourceImages.icon`, `NotificationType.triggerPaused` and `RefRouteType.namespace`. No types removed. `SandboxFileTransferDTO.run` stays `SandboxExecRun` by hand.

Step-up: `InferenceClient.stepUp` (an `InferenceStepUpHandler`) answers a 403 `otp_required` on any request or stream connect; the request is sent again once, with the handler's token as `X-Step-Up` (`StepUpAnswer.token`) or as it was after a re-auth (`.reauthenticated`). A second refusal or the handler's error is thrown; the handler's own calls go through a copy of the client without the handler. `StepUpChallenge` reads the refusal's meta (`action`, `target`, `methods`, `codeSent`, `retryAfter`, `isStepUp`). `client.call(_:_:body:)` calls an endpoint by path with a JSON body and returns the envelope's data. `InferenceClient.scopes(baseURL:)`: GET /scopes without a credential. Step-up and passkey types from the api-v1791 regen: `StepUpRequiredMeta`, `StepUpResponse`, `VerifySecondFactorRequest`, `OTPStatusResponse`, `PasskeyAssertBeginRequest`, `PasskeyBeginResponse`, `PasskeyAssertion` and `PasskeyRegisterFinishRequest`.

## 0.37.0 to 0.43.0

A chat's background jobs: `client.chats.agentJobs(chatId)` (GET /chats/{id}/agent-jobs, at most fifty, running first) and `client.chats.stopAgentJob(id)` (POST /agent-jobs/{id}/stop, by the full id). Added types `AgentJobDTO`, `AgentJobsResponse`, `AgentJobKind` and `AgentJobStatus` (api 77b261ef3), and the field `OAuthAuthorizeInfoResponse.appAttested`. `SandboxFileTransferDTO.run` stays `SandboxExecRun` by hand.

Types matching api-v1769 (api 0339199ab). Added types `WebHandoffRequest`, `WebHandoffResponse`, `WebHandoffRedeemRequest` and `WebHandoffRedeemResponse` (web handoff), `ExecRunDTO`, `ExecRequestedBy`, `BountyClaimStatus`, `AuthMethodLookupToken`, `ChatProjectRequest` and `PinsOrderRequest`. Added fields: `ChatDTO.agentDraftId` and `ChatAgentDTO.agentDraftId`, `TaskDTO.workerImage`, `affinityOwner` and `isolationKey`, `SandboxDTO.imageManifest`, `AppSandbox.runsUserCode`, `BountyProgramDTO.requiresReview`, `BountySubmissionDTO.status`, `reviewedBy`, `reviewedAt` and `reviewNote`, `SecretFieldConfig.loginOnly`, `AuthMethod.refreshNarrows`, `AuthMethodLookup.token`, and `EngineCapability.isolationKey`. No types removed.

`ExecRunStatus` is now the generated type (same values; `isTerminal` stays, as an extension in SandboxesAPI.swift). `SandboxFileTransferDTO.run` stays `SandboxExecRun` by hand in place of the generated `ExecRunDTO`. `BountySubmissionDTO.init` takes a `status`.

Sandboxes, the same shape as the JS SDK's `Sandbox` handle. `client.sandboxes.create(name:)` (or `Sandbox.create`) returns a `Sandbox` once it runs with its remote connected (`wait: false` returns at once; no name is `sandbox-<random>`): `run` (a string through `sh -c`, an array as given; `timeout` in seconds) waits and returns a `CommandResult` (`stdout`, `stderr`, `exitCode`, `ok`, `timedOut`, `check()` throws `CommandError`); `spawn` starts a command and returns a `SandboxProcess` (`output()`, `kill()`, `wait()`); `files.read`, `readText`, `write`, `list` and `delete`; `start`, `stop`, `delete`, `refresh`, `ready`; `Sandbox.get` by id, name or remote id; `Sandbox.list` every page; `client.sandboxes.withSandbox` stops it after its closure unless `keep`. Underneath, `SandboxesAPI` mirrors the JS SDK's id-based calls (`list`, `get`, `create`, `start`, `stop`, `delete`, `exec`, `startExec`, `getExec`, `execOutput`, `killExec`, `listFiles`, `deleteFile`, `importFile`, `exportFile`, `readFile`, `readTextFile`, `writeFile`, `limits`). Failures are `SandboxError`.

Nothing waits on a held HTTP request: `exec` and `Sandbox.run` start the command and poll its run (GET /execs/{id}, 250 ms backing off to 2 s, then its output page by page), and `importFile`, `exportFile`, `readFile` and `writeFile` follow the run the API answers a transfer with (`SandboxFileTransferDTO.run`) until it ends; one that does not exit 0 throws `SandboxError` naming the path, how it ended and its stderr. `writeFile` deletes the storage copy only once the import's run has ended. An API that still holds transfers answers their finished result, which is taken as is. `files.upload` deletes the file record when the PUT to storage fails.

## 0.36.0

Matching api-v1670 (go/models v0.8.220). Added the `payment_declined` error code (400: the cardholder's bank declined a saved-card charge; the message carries the bank's reason) and the agent config and version `vault` field. No types removed.

## 0.35.0

Matching api-v1658 (go/models v0.8.218). Added types `CredentialHosts`, `CredentialMethodDTO`, `AuthMethodKeyCheck` and `StaffViewAvailableMeta`, and the `staff_view_available` error code. Added fields: credential connect `vaultId` and `hosts`, connect response `scopes`, `CredentialDTO.scopesUnconfirmed` and `hosts`, `CredentialConfigDTO.personalApp` and `methods`, approval `denyOptions`, `SecretSendDTO.secret`, `declaredByApp`, `subject`, `subjectName`, `taskId` and `sandboxId`, `SetupAction.or`, and form `notifyOnSubmission` / `weeklyDigest`. No types removed.

`SecretSendDTO.agent`, `agentId` and `agentVersionId` are now optional: a secret can be sent from a task or sandbox as well as an agent.

`getInternalTools` calls `GET /agents/builtin-tools`.

## 0.34.0

Matching api-v1623. Added `Scope.remotesExecute` (`remotes:execute`: starts commands, terminals and agent sessions on a remote; `remotes:write` implies it except in a list made only of remotes scopes, a daemon's key), `InternalToolsConfig.credentials`, `RemoteSandbox.mountNs` / `noMountNs`, and the `nothing_to_invoice` error code.

## 0.33.0

Matching api-v1600. Added `AgentRequirementsResponse`, `AgentRequirement`, `AgentRequirementSource`, `AgentRequirementStatus` and `AgentRequirementSourceKind` (`GET /agents/{id}/requirements`), `CredentialRequirement.mode` and agent `credentials`, `RemoteSandbox`, and the `AuthMethod` transport, signing and JWT types. `SandboxCredential` is now an alias of `CredentialRequirement`.

`InferenceOAuth.exchangeCode` and `refresh` take `additionalParameters`, sent in the token request's form after the grant's own. The inference.sh Apple apps send their App Attest proof this way (`app_attest_key_id`, `app_attest_challenge`, `app_attest_assertion`).

## 0.32.3

Matching api-v1581. Added `AuthMethodBot` and `AuthMethod.bot` / `scopeParams`: a provider's bot installed in the signed-in workspace (Slack), its scopes and token.

## 0.32.2

Matching api-v1577. Added the team capability `rent_engines` (`TeamCapability.rentEngines`): renting and extending cloud engines, held by owners and admins.

## 0.32.1

Matching api-v1572. `InstanceDTO` no longer has `launchConfiguration` or `envs`; the API stopped returning them.

## 0.32.0

Matching api-v1568. Added team variables (INF-1345): `VariableDTO`, `VariableSetRequest`, `VariableListResponse`, `VarRequirement`, `requiredVars` on app versions, requirement type `variable` and setup action `addVariable`. Added `infra` on `CreateSandboxRequest` and `SandboxDTO` (whose engines a sandbox runs on), and on `ApiAgentRunRequest`, `ChatSettingsRequest` and chat data (where an agent run's app tools run).

## 0.31.0

Matching api-v1565. Breaking: `vaultId` is gone from `CreateSandboxRequest`, agent versions and agent config; a sandbox's and an agent's inference.sh access is `apiScopes` (INF-1292), and the API refuses `vault_id` on `POST /sandboxes`. Chat strictness levels that are unset are optional (`ChatSettingsDTO.strictness`, `ChatStrictnessDTO.chat`, `.minimum`, `.delegated`) instead of `""`; clear a chat's level with `DELETE /chats/{id}/strictness`. Added `CredentialConfigDTO.ownAppScope` and `CredentialAppRequest.scope` (team OAuth apps), and the `listing_not_live` error code.

## 0.30.0

Matching the cancel change (a cancelled task ends cancelled with the output its app returned). `TaskRunError.cancelled` carries the task: `cancelled(TaskDTO)`. Matching/catching code is unchanged; code that constructs the case must pass a task. Types regenerated from api dcbb5f36b (run requests carry no task metadata).

## 0.29.2

Matching api-v1442. Added the INF-1173 egress types (egress_decide wire, egress answer and revoke ack, EgressHost rule verdicts).

## 0.29.1

Matching api-v1440. Added the maintenance types (`ErrorCodeMaintenance`, maintenance notice).

## 0.29.0

Matching api-v1433. Breaking: update calls send only the fields they set (agents.update sends images/version; chats.update and teams.update use PATCH; apps.patch added; username is no longer sent), and request() takes an HTTP method. Includes the security-release types (step-up, admin window, member add results, access notice, egress grants).

## 0.28.3

Matching api-v1407.

Added:
- `hookUrl` on a credential provider's app config: the webhook URL to set on a GitHub App (the platform's app's, or the workspace's own).

## 0.28.2

Matching api-v1405.

Added:
- Engine capacity: `EngineCapacity`, `CapacityAmount`, `CapacityGPU`, the engine's `capacity` field and `EngineCapability.capacity`.
- `CredentialProvider.gitHubApp` and the provider's `appNoun` (what the app is called, e.g. "GitHub App").

## 0.28.1

Matching api-v1398.

Added:
- `RunEndReason.refusal`: the provider refused the run (shown as declined by safety system).
- Sandboxes: `SandboxStatus` and related types, `EngineCapability.sandboxes`, `sandboxes:read` / `sandboxes:write` scopes.
- Forms and bounties scopes and scope groups.
- `ErrorCode.inOtherWorkspace` with `InOtherWorkspaceMeta`.
- ACL grantee fields and `lastUpdate` on engines and remotes.

Removed:
- `Infra.remote` (remote LLM direct mode is gone) and `CredentialScope.agent`.

## 0.28.0

Breaking (matching api-v1383):
- `ChatDTO.origin` is required: `ChatDTO(...)` takes `origin:` (e.g. `.ui`).

Added (matching api-v1383):
- `ChatDTO.origin` (`ChatOrigin`): how the chat came to be (ui, api, trigger, integration, openAIClient, embed, hook, subagent, branch). `GET /chats` filters on it. `ChatData.client` names the app a chat was started from.
- `InferenceClient.clientSource` (default `inference-sdk-swift`), sent as `X-Client-Source` on every request.

## 0.27.1

Added (matching api-v1378):
- `ChatDTO.projectId`: the project a chat is filed in. `ApiAgentRunRequest.projectId` files the chat a run starts in a project.

## 0.27.0

Breaking (matching api-v1375):
- The builtin hooks are `suggest` and `extract`, not `belt:suggest` and `belt:extract`. `BuiltinHook.beltSuggest` and `.beltExtract` are now `.suggest` and `.extract`.

Added (matching api-v1375):
- `ChatHookEvent.injectionIds`: the injection messages a hook run wrote.

## 0.26.0

Breaking (matching api-v1366):
- `CursorListRequest.page` and `CursorListResponse.totalItems` are gone: lists are cursor-only. Page with `cursor` and `hasMore`.

Added (matching api-v1369):
- `ToolInvocationDTO.action`: the phrase the model wrote for the call ("Fetch unread emails from alice@x.com"). Empty when it left it out.
- `AgentRunDTO.finishedAt`: when the run reached a terminal state.
- `ChatRunEvent.durationMs`: how long the run took, from its start to its end.

Changed:
- Auth scheme scopes are the provider's own scope names; scope aliases are optional shorthand for them.

## 0.25.0

Added (matching api-v1360):
- `ChatEventType.runFailed` and `ChatEventType.runEnded`: the event rows a failed run and a run that ended without a reply leave in the chat.
- `ChatRunEvent` (`runId`, `state`, `reason`, `run`) and `RunEndReason` (`outputLimit`, `noReply`); `ChatEvent.run` carries it.
- `Infra.remote`: an agent whose model app is a harness model app, answered by a remote.

## 0.24.0

Added (matching api-v1349):
- `ChatStatus.waiting`: the run is paused on the agent's own wait call. It resumes at the deadline or when a message arrives; nobody has to act on it. Before, such a chat read `awaitingInput`.
- `ToolInvocationStatus.waiting`: the wait tool call while it waits. It ends `completed`, `failed` or `cancelled`.
- `Scope.contentWrite` (`content:write`) and `ScopeGroup.content`.

## 0.23.0

Breaking (matching api-v1337 and later):
- `AuthResponse.otpMethod` (`otp_method`) is gone: read `otpMethods` (`otp_methods`), the ordered `[SecondFactor]` a sign-in may be finished with when `otpRequired` is set.

Added:
- `UserDTO.twoFactorEnabled` (`two_factor_enabled`): the account's two-step verification switch. `totpEnabled` stays as a mirror of it for now; read `twoFactorEnabled`.
- `SecondFactor` (`totp`, `passkey`, `recovery`, `email`), `SecondFactorOverview`, `SecondFactorMethodDTO`, recovery-code and passkey ceremony types behind the `/auth/second-factor`, `/auth/totp` and `/auth/passkey` routes.

## 0.22.0

Added (matching api-v1324):
- `InternalToolsConfig.wait`: the wait tool, which pauses a run until a time and then continues the chat. `InterruptReason.wait` is the reason on the interrupt it pauses with.
- `AgentTool.approvalTimeout` and `AgentToolDTO.approvalTimeout`: seconds a call waits for approval before it is refused; nil or 0 waits until someone answers.

## 0.21.0

Breaking (INF-1012, matching the API):
- `ToolAuthConfig.credentialId`, `MCPToolConfig.credentialId` and `MCPToolConfigDTO.credentialId` are gone: an agent tool no longer pins a connection; it signs in with the caller's own login to the provider at run time.

## 0.19.0

Breaking (INF-1079, matching api-v1313):
- `CredentialConfigDTO.providerInfo` is gone: read `company`.
- `CredentialConfigDTO.authSchemeId` is `authProviderId` (`auth_provider_id`).

Changed:
- Generated types follow the API: engine release targets, `EngineDTO` capabilities (`EngineCapability`, `EngineCapabilities`).

## Unreleased

Added:
- `InferenceClient.onFailure`: called with every HTTP error the api answers (one-shot requests and stream connects), after the 401 forced-refresh retry, so a 401 the refresh cures is never reported and one it does not cure is, once. A 401 whose refresh throws (a revoked refresh token) comes out as the provider's error instead, not through `onFailure`; a cancelled connect is not reported. For ending a session on a refused account (403 `account_deactivated` / `account_banned` via `InferenceError.problem`, a lasting 401). Errors from other hosts (presigned storage, CDN) are not reported.
- `AgentChatSession.changes()`: an `AsyncStream<AgentChatState>` per call, starting with the current state, then every transition; finished when the session is released. Any number of listeners, without taking `onChange` (still there, one owner) from its owner.
- `MCPInputState.elicitations`: each elicitation request's `ElicitRequestParams` under its key, decoded once when the requests are set instead of on every `InputRequest.elicitParams` read (which still works).
- `JSONValue.parsingJSONString`: a value that may be an object or a JSON string, as JSON (nil for a string holding no JSON). `MCPInputState(data:)` reads through it.
- `AgentDTO.displayTitle` (the title, or the name when the title is blank) and `AgentDTO.ref` (`namespace/name`, just the name for an empty namespace, as the api's `Ref.FullName`).

Changed:
- A non-2xx answer to a stream connect is thrown by one shared path for `runAgentStream`, `chats.stream` and task streams; a task stream's error body is now cut to 2000 bytes like the others.
- `InferenceOAuth.authorizationRequest(redirectURI:scope:teamId:)`: `teamId` is sent as `team_id` and preselects that team on the consent page (api 052c9835, web d3e7d26). Every sign-in now shows the consent page; without `teamId` it starts on the web session's current team.
- `AgentChatSession.switchAgent(_:)` (sdk-js `switchAgent`): `POST /chats/{id}/agent` and merges the `ChatAgentDTO` it answers into `state.chat` (reducer action `mergeChatAgent`, sdk-js `MERGE_CHAT_AGENT`; an answer for another chat is ignored). A refusal sets `state.error` and is thrown.
- MCP input requests (sdk-js `mcp-input.ts`): `MCPInputState(data:)` and `ToolInvocationDTO.mcpInputState` read what an `awaiting_input` MCP call waits on; `InputRequest.elicitParams` (`ElicitRequestParams`, `ElicitRequestedSchema`, `ElicitPropertySchema`), `ElicitRequestParams.isURL`, `buildMCPInputResult(_:)`. The params decode leniently: a field of an unexpected type reads as nil instead of hiding the request. `AgentChatSession.submitMCPInput(_:responses:)` answers them; a 400 (answers rejected, the call still waiting) is thrown without marking the connection failed.
- System rows (web `SystemMessage`): `ChatMessageDTO.isSystemMessage` (injection, event, compaction), `.systemNote` (`ChatSystemNote`: `.hook(ChatHookEvent)`, `.contextAdded(text)`, `.compacted(summary:)` without the api's "[Earlier conversation compacted]" line), `.hookEvent`; `ChatHookEvent.isBlocking` and `.summary`; `ChatMessageRole.isLLMRole`.
- `internalTools()` (`InternalToolsBuilder`), `lifecycleHook(_:)` (`LifecycleHookBuilder`) and `learningHooks(suggest:learn:)` (sdk-js `tool-builder.ts` internalTools, `hook-builder.ts`): build the generated `InternalToolsConfig` / `LifecycleHookConfig`; builders are values, so a base can be reused.
- Run state predicates (sdk-js `utils.ts`, Go `AgentRunState`): `AgentRunState.isTerminal`, `.isInterrupted`, `.isSettled`, `.isWorking`; `ToolInvocationStatus.isTerminal`; `ChatDTO.isAwaitingHuman`.
- `SilenceGate.hasHeardSound`: with `pass` false, tells "quiet for `tail` after sound" from "no sound yet", so the gate can end a tapped take after a pause.
- `LiveTransport.platformDefault`: a session dials HTTP on watchOS (TN3135 allows the WebSocket only while streaming audio or in a call) and the WebSocket elsewhere, when no `dial` is given.
- `InferenceError.problem`: the RFC 9457 problem details of an HTTP error (`code` from the `type` URI's last segment, `title`, `detail`).

Fixes:
- `AgentRunDTO.isActive` (and so `ChatDTO.isBusy`) counts a run in `auth_required` as holding the chat, as sdk-js `isChatBusy` does.

## 0.12.0

Added:
- `LiveTransport.http`: a `LiveDialer` that holds the client end of a socket over plain HTTP (`GET {socket}/stream` for the worker's frames, `POST {socket}/frames` for ours, one request at a time) instead of a WebSocket. For watchOS, which allows `URLSessionWebSocketTask` only while streaming audio or in a call (TN3135), and networks that drop the upgrade. Pass it as `OpenSocketOptions(dial: LiveTransport.http)`. `LiveTransport.webSocket` is the default. Needs relay-v4 (inference-sh/relay#4 and #5). It behaves as the WebSocket does:
  - It answers each of the relay's keepalives with a POST, as a WebSocket answers pings. The relay drops an end that posts nothing for 75s.
  - Frames sent while the app is still starting wait instead of ending the socket: the relay holds 64 and answers 429 with how many of a POST it took, and the rest go again in order. A POST carries at most 256 KB of queued frames (one frame at least).
  - When the app closes the socket while frames are on their way, `LiveEnd` carries the app's close code, not 1006 "the relay refused frames".
  - `close(code:reason:)` sends what a close frame can carry: a code outside 1000-1003, 1007-1013 and 3000-4999 goes as 1000, and the reason is cut to 123 bytes.
- `Examples/live-run` and `make live` take `TRANSPORT=http`. On Linux that is the way to run it: Foundation's WebSocket cannot dial there.

There is no 0.11.0 release. The tag 0.11.0 is on 55ab967, the commit before 0.10.1, and holds the same code.

## 0.10.1

Fixes:
- Types regenerated from the api: tasks no longer carry `app_variant` (api 880a9f23, e10803a9). 0.10.0 required it, so every `tasks.get`, `tasks.watch` and `tasks.run` against the current api failed to decode (`keyNotFound(app_variant)`).

## 0.10.0

Added:
- `InferenceAudio`, a second library product: audio for apps on top of the SDK (live dictation, push-to-talk to an agent, voice calls with stream apps, crash-safe long recordings), extracted from the inference.sh Apple app and the web app's live audio. `InferenceSDK` stays Foundation-only.
- Pure parts, on every platform including Linux: `PCM16` (PCM ↔ Float, peak, RMS, meter, up/downmix), `PCMFramer` (20 ms frames), `SilenceGate` (web app's gate: -66 dBFS, 6 s tail), `PCMResampler` with `LinearResampler` and `makeResampler`, `WAV` (header, decode), `WAVStreamParser` (reads Apple's `FLLR`/`JUNK` headers and files still being written), `WAVWriter`, `WAVFileTailer`, `LiveTranscript` (transcript from `text` patches: grow, full line, revised tail, `$clear`; final text from the result's `text`, `utterances`, `turns` or `segments`), `LiveSpeechPlan`/`LiveSpeechPlans`.
- `AudioSource` and `AudioSink` protocols, and `WAVFileSource`: a WAV file as a microphone, in real time.
- `LiveTranscriber`: an STT app's stream function fed from any source (captured at 16 kHz, resampled to the function's rate), the transcript, level and elapsed time on `updates`, the final text from `finish()`. Without a stream function, or when the session fails, the audio is transcribed with `SpeechToText` on `finish()`. Drops takes too short or silent to transcribe (`minimumDuration`, `minimumPeak`).
- `LiveVoiceCall`: a source and a sink wired to a `LiveSession` by the function's schemas: the microphone starts on `.state(.live)` through a `SilenceGate`, `.binary` plays, `.clear` flushes, `.ended` stops both; mute, levels, counts.
- `RecordingStore`, `RecordingManifest`, `SegmentWriter`, `CrashSafeRecorder`: headerless PCM segments synced every second, an atomic manifest, recovery after a crash (`recoverInterrupted`), interruptions as gaps, clips by sample range, joining to WAV, transcription in parts (`store.transcribe(_:with:)`).
- Apple (`#if canImport(AVFoundation)`): `Microphone` with two backends behind one API: an AVAudioEngine tap (optional voice processing, shareable engine) and AVAudioRecorder tailed as it writes, for Bluetooth HFP under PushToTalk, where an engine tap never fires; `.automatic` picks by route. `PCMPlayer` (60 ms jitter lead, restart from now after a gap, `flush` for `$clear`). `AudioSessionConfigurator` (voice chat, push-to-talk, record and playback presets; interruptions, route changes and media resets as async streams). `ConverterResampler` (AVAudioConverter). `AudioEncoder.encodeAAC`.
- `Examples/live-dictate` and `make dictate APP=xai/grok-stt` (`AUDIO_FILE=speech.wav` to feed a file, `BATCH=1` for the fallback); `make audio-e2e`: a voice call round trip with infsh/voice-loop.
- `Package.swift` declares watchOS 10.
- Chat settings: `client.updateChatSettings(chatId:_:)` (`POST /chats/{id}/settings`, answers `ChatSettingsDTO`) and `AgentChatSession.updateChatSettings(_:)`, which merges the answer into `state.chat` (reducer action `mergeChatSettings`, sdk-js `MERGE_CHAT_SETTINGS`).
- Always-allow options: `client.getAlwaysAllowOptions(chatId:toolInvocationId:)`, `client.alwaysAllowTool(chatId:toolInvocationId:option:)` (answers `AlwaysAllowResultDTO`) and the session's `getAlwaysAllowOptions(_:)` / `alwaysAllowTool(_:option:)`. A 409 (stale option) or 400 is thrown without marking the connection failed.
- `client.explainTool(chatId:toolInvocationId:)` and `AgentChatSession.explainTool(_:)`: a call awaiting approval in plain words, with its risk.

Deprecated:
- `alwaysAllowTool(…, toolName:)`: the api ignores `tool_name`; it saves the default option.

## 0.9.0

Added:
- Live (stream) functions, a port of sdk-js `live/` and `api/sockets.ts`. `client.live(_:)` starts a stream function and dials the socket its run response carries; `client.sockets` has `open` (a run response or a task id), `get`, `list`, `forTask`, `access` and `delete`.
- `LiveSession`: `events` is an `AsyncStream<LiveEvent>` (state changes, binary frames, JSON patches, `$clear`, `$error`, plain text); `sendBinary`, `sendPatch`, `sendField`, `sendText`, `close`, `ended`. It waits for the app's first frame, ends if the task ends first, and redials with a fresh credential on relay close codes 1012 and 1013 while waiting (up to five times). The socket is `URLSessionWebSocketTask` with the credential as a bearer header; `OpenSocketOptions(dial:)` takes another WebSocket (`LiveSocket`).
- Live schema helpers: `splitLiveSchema`, `binaryLiveField`, `isLiveField`, `parseMediaType`, `pcmFormat`, `alternativeTag`, `alternativeLabel`, and `LiveProtocol` for the wire constants.
- `tasks.watch(_:options:)`: follows a task that is already running until it ends, with `run`'s outcomes.
- `Examples/live-run` and `make live APP=...`: a live end-to-end check for stream functions.

Changes:
- `tasks.run` no longer opens the task stream for a task that has already ended when it is first read: it reports the task through `onUpdate` and settles.

Fixes:
- `apps.getByName("ns/app@version")` returns that version. It used to strip the suffix and return the current version, so `live-run` against a staged version read the wrong functions ("no stream function").

Verified on macOS against production: the four realtime STT apps (xai/grok-stt, openai/gpt-transcribe at 24 kHz, elevenlabs/stt, inworld/speech-to-text) stream a live transcript and complete; infsh/voice-loop echoes every binary frame back (476 sent, 476 received) and closes 1000 "done".

## 0.8.0

Breaking:
- `ChatDTO`, `ProjectDTO` and `ToolParameterProperty` are structs, no longer classes. Every generated type is a `Sendable` value type (gotypegen v0.8.2+, inference-sh/api#1468): struct-typed fields are `@Indirect`, stored in an immutable box, so values stay small (`ChatDTO` 392 bytes) and cycles like `ChatDTO.parent` still work. Code that mutated a `let` DTO needs `var`.
- Types regenerated from the api (AgentPermissions, policy kinds); `always_allowed_tools` and `usage_policy_id` removed.

Fixes:
- `ChatStreamEvent: Sendable` no longer warns in consumer builds.

## 0.7.1

- Types: `ChatSettingsRequest` (name, visibility, `allowAllTools`, `disableHooks`, `forgetMemory`) and `ChatData.allowAllTools` / `disableHooks` for `POST /chats/{id}/settings`; per-server MCP headers and setup; API key scope; `MeResponse.needsUsername`.

## 0.5.1

- `tasks.run` survives a dropped task stream: it reconnects (up to `maxReconnects`, the budget resets whenever a line arrives), resyncs the task with `GET /tasks/{id}` after each drop and returns if it finished meanwhile. The stream request times out after 45s of silence (the server heartbeats every 10s) instead of the default 300s, so a dead connection no longer leaves a run looking stuck.

## 0.5.0

Breaking:
- `tasks.create` returns `TaskResultDTO`, what POST /apps/run sends (id, status, output). It was typed `TaskDTO`, so every `create`, and `tasks.run` (which starts with `create`), failed to decode: `keyNotFound(user_id)`. `tasks.run` now reads the full task with `GET /tasks/{id}` after creating it and still returns `TaskDTO`.

Changes:
- `client.teams`: `me()` (GET /me → generated `MeResponse`), list, get, view, create, update, delete, checkUsername, members and invites. Ports sdk-js `teams.ts` on the server's types: teams are `TeamDTO` (sdk-js says `TeamRelationDTO`).
- Types regenerated: `MeResponse` and what it references (`TeamDTO`, `OrgDTO`, `TeamViewDTO`, `DiagnosticsConfig`, `TeamKind`, governance types), rooted in go/api `SDKTypes` (inference-sh/api#1462).

## 0.4.0

Breaking:
- `ToolParameterProperty.type` is now optional. A parameter that accepts several shapes carries them in `anyOf` and has no single `type`; code that read `type` unconditionally should handle `nil` and look at `anyOf`.

Changes:
- `ToolParameterProperty.anyOf`: the shapes a union parameter may take, each a `ToolParameterProperty`.
- `ToolParameterProperty.enum`: the closed set of values a scalar may take, as data rather than description text.
- Types regenerated from the api (agentprotocol v0.16.0, models v0.8.60).

## 0.3.0

No breaking changes. `InferenceClient(apiKey:)`, `InferenceClient(baseURL:apiKey:onMessage:)` and the `apiKey` property keep working.

Added:
- Pluggable auth: `InferenceAuthProvider` and `InferenceClient(baseURL:auth:onMessage:)`. `StaticAuthProvider` wraps an API key. The provider is asked for a token on every request, upload, and stream connect and reconnect (chat SSE, `runAgentStream`, `tasks.run`), and the TTS/STT helpers go through the same path. A 401 is retried once with `forceRefresh: true` when that yields a different token. Presigned upload URLs and file downloads never get the token.
- OAuth sign-in: `InferenceOAuth` (metadata discovery, dynamic client registration, PKCE S256, authorization URL, callback handling, code exchange, refresh, revoke, RFC 8628 device authorization and polling), `OAuthTokens`, `OAuthError`.
- `RefreshingAuthProvider`: an actor that refreshes before expiry and after a 401, runs one refresh at a time for all callers (inference.sh rotates refresh tokens), reports new tokens through `onTokens`, and calls `onSignedOut` when the refresh token is rejected.
- `client.knowledge`: `list`, `get`, `getByName`, `create`, `update`, `delete`, `listVersions`, `getVersion`, `transferOwnership`, `updateVisibility`.

Changes:
- `apiKey` is now computed from `auth`: it returns the key of a `StaticAuthProvider` (else ""), and setting it installs one.

## 0.2.0

Breaking:
- The top-level `InferenceClient` methods `getApp`, `runApp`, `uploadFile` and `stopChat` are removed. Use the namespaces: `client.apps.get`, `client.tasks.run`, `client.files.upload`, `client.chats.stop`.

Changes:
- Request and response bodies are the generated types (hand-written copies removed).
- Types regenerated from the api: `ErrorCode` on API errors, `channel_context` on agent run requests, `remotes:*` and `artifacts` scopes, credential OAuth callback `params`, builtin hooks.

## 0.1.2

- Types regenerated from the api: `agents.harness`, `chats.work_dir`, settings v2, `RemoteStatus`, credential types.

## 0.1.1

- Types regenerated from the api: credential wire names, `CredentialRequirement` provider/name/website, auth schemes.

## 0.1.0

First public release.

- `InferenceClient` with namespaced apis: `tasks`, `agents`, `chats`, `apps`, `files`, `search`.
- `tasks.run` with NDJSON streaming, polling, fire-and-forget and delta callbacks.
- `AgentChatSession`: agent chat state machine (port of sdk-js agent actions + reducer) with SSE streaming, reconnect, per-message delta attribution, queued messages, tool approvals, widget results and older-message paging.
- `TextToSpeech` / `SpeechToText` over any speech app, driven by the app's schema.
- Codable models generated from the api (gotypegen), tolerant of enum values added later.
- iOS 17+, macOS 14+, Linux.
