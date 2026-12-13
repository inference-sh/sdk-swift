// Chat rows the model did not write. Mirrors the predicates of
// js/app packages/ui src/agent/system-message.tsx (the web chat's
// SystemMessage), so every client classifies messages the same way.
//
// What the api stores (go/api origin/dev):
// - injection: context a hook added to the prompt, one text block
//   (domain/hook/service.go). The model sees it folded into the user turn as
//   a <system-reminder>; the chat shows it as "context added".
// - event: display only (BuildContext skips it), an `event` block whose type
//   says what happened: a hook ran (`event.hook`), a run failed (the text is
//   its error), a run ended (`event.run`; the text says why when its last
//   turn had no reply), or background work ended (`event.background`).
// - compaction: earlier turns replaced by a summary. Pending while the model
//   writes it; ready with one text block opening with "[Earlier conversation
//   compacted]"; failed with "Compaction failed: {reason}"
//   (domain/chatmessage/compaction.go). `compaction_meta` says what it retired.

import Foundation

public extension ChatMessageRole {
    /// Go ChatMessageRole.IsLLMRole: system, user, assistant and tool. The
    /// others (injection, compaction, event) are bookkeeping the chat shows
    /// as system rows.
    var isLLMRole: Bool { self == .system || self == .user || self == .assistant || self == .tool }
}

/// What a system row shows (web SystemMessage).
public enum ChatSystemNote: Sendable {
    /// An event message for a hook run: the hook's line.
    case hook(ChatHookEvent)
    /// An injection (or an event of no known kind): context added to the prompt.
    case contextAdded(String)
    /// A ready compaction: the summary that replaced the earlier turns, without
    /// the api's "[Earlier conversation compacted]" opening line.
    case compacted(summary: String)
    /// A compaction the model is still writing (not ready, not failed).
    case compacting
    /// A compaction that stored no summary: why, without the api's
    /// "Compaction failed:" opening; empty when it gave none.
    case compactionFailed(reason: String)
    /// A run ended in failure: its error, empty when it gave none.
    case runFailed(error: String)
    /// A run completed or was stopped. `text` says why when its last turn had
    /// no reply (`run.reason`), else is usually empty.
    case runEnded(ChatRunEvent, text: String)
    /// Background work the agent left running ended. `background` is nil on
    /// an event that does not say what ended.
    case backgroundEnded(ChatBackgroundEvent?, text: String)
}

public extension ChatMessageDTO {
    /// The api opens every compaction summary with this line.
    static let compactionPrefix = "[Earlier conversation compacted]"
    /// The api opens a failed compaction's text with this.
    static let compactionFailedPrefix = "Compaction failed:"

    /// web isSystemMessage: injections, events and compactions render as a
    /// muted row instead of a bubble.
    var isSystemMessage: Bool { role == .injection || role == .event || role == .compaction }

    /// web agent.tsx isCompacting: a compaction still being written. The
    /// chat counts as working while one is.
    var isCompacting: Bool { role == .compaction && !status.isTerminal }

    /// The hook run an event message records, or nil.
    var hookEvent: ChatHookEvent? {
        guard role == .event else { return nil }
        return content?.first(where: { $0.type == .event })?.event?.hook
    }

    /// web SystemMessage: what a system row shows; nil for a message that is
    /// not one, or one with nothing to show.
    var systemNote: ChatSystemNote? {
        guard isSystemMessage else { return nil }
        if role == .event, let part = content?.first(where: { $0.type == .event }) {
            let text = Self.trimmed(part.text)
            if let hook = part.event?.hook { return .hook(hook) }
            switch part.event?.type {
            case .runFailed?: return .runFailed(error: text)
            case .runEnded?: if let run = part.event?.run { return .runEnded(run, text: text) }
            case .background?: return .backgroundEnded(part.event?.background, text: text)
            default: break
            }
        }
        let text = Self.trimmed(content?.first(where: { $0.type == .text })?.text)
        if role == .compaction {
            switch status {
            case .ready: return .compacted(summary: Self.strip(text, Self.compactionPrefix))
            case .failed: return .compactionFailed(reason: Self.strip(text, Self.compactionFailedPrefix))
            default: return .compacting
            }
        }
        return text.isEmpty ? nil : .contextAdded(text)
    }

    private static func trimmed(_ s: String?) -> String {
        s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func strip(_ text: String, _ prefix: String) -> String {
        text.hasPrefix(prefix) ? trimmed(String(text.dropFirst(prefix.count))) : text
    }
}

public extension ChatHookEvent {
    /// The hook stopped what it ran on: a decision other than allow.
    var isBlocking: Bool { decision.map { !$0.rawValue.isEmpty && $0 != .allow } ?? false }

    /// web HookEventRow's line: "hook · {event} · {handler}", then
    /// "added context" and "{decision}: {reason}" when they apply.
    var summary: String {
        var parts = [event.rawValue, handler]
        if injected == true { parts.append("added context") }
        if isBlocking, let decision {
            let reason = reason.flatMap { $0.isEmpty ? nil : $0 }
            parts.append(reason.map { "\(decision.rawValue): \($0)" } ?? decision.rawValue)
        }
        return "hook · " + parts.joined(separator: " · ")
    }
}
