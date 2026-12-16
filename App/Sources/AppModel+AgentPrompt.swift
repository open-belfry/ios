import BelfryCore
import Foundation

// SPEC 19.78 (open-belfry/server docs/belfry-agents.md §12): my agent's prompt, read and saved by
// its owner. Offline first: the last answer is kept per account (kv `agent-prompt:<pubkey>`) and
// drawn at once; the profile asks again behind it. The demo has its own prompt and no network.

extension AppModel {
    static func agentPromptKey(_ pk: String) -> String { "agent-prompt:" + pk }

    /// What the profile draws now: this session's answer, else the kept one, else (demo) the demo's.
    func agentPromptNow(_ pk: String) -> AgentPromptState? {
        if let s = agentPrompts[pk] { return s }
        if isDemo { return Demo.agentPrompt(launch.screen) }
        return kept(AppModel.agentPromptKey(pk), as: AgentPromptState.self)
    }

    /// Asks the belfry again (the profile's `.task`); a failure keeps what is shown.
    func refreshAgentPrompt(_ pk: String) async {
        guard derive.agentOwner(pk) == me else { return }
        if engine?.localOnly != false {
            if agentPrompts[pk] == nil, let s = Demo.agentPrompt(launch.screen) { agentPrompts[pk] = s }
            return
        }
        guard let s = try? await api.agentPrompt(pk) else { return }
        agentPrompts[pk] = s
        keep(AppModel.agentPromptKey(pk), s)
    }

    /// Saves TEXT as PK's prompt; nil when done, else the line to show under the field.
    func saveAgentPrompt(_ pk: String, _ text: String) async -> String? {
        let t = AgentPrompt.trimmed(text)
        var max = AgentPrompt.defaultMax
        if case .here(let p)? = agentPromptNow(pk) { max = p.max }
        guard AgentPrompt.length(t) <= max else { return BelfryAPI.agentPromptErrors["invalid"] }
        if engine?.localOnly != false {
            try? await Task.sleep(nanoseconds: 600_000_000)
            agentPrompts[pk] = .here(AgentPrompt(prompt: t, max: max))
            return nil
        }
        do {
            let s = try await api.setAgentPrompt(pk, prompt: t)
            agentPrompts[pk] = s
            keep(AppModel.agentPromptKey(pk), s)
            if case .notRunHere = s { return BelfryAPI.agentPromptErrors["not_run_here"] }
            return nil
        } catch { return BelfryAPI.promptSaveLine(error) }
    }
}

extension Demo {
    /// The demo agent's prompt (the Minutes helper); `agentpromptempty…`: none yet.
    static let agentPromptText = "You write the minutes of the Thursday meetings in #general. Within an hour of the meeting, post them as a short list: what was decided, who does what, and by when. Make a to-do for each task, for the person it is for. Keep messages short and friendly. Never share anyone's phone number or address."
    /// What the edit screens show typed (boards home/agent-prompt-edit, -saving, -error, -discard).
    static let agentPromptEdited = agentPromptText.replacingOccurrences(of: " Never share", with: " If nothing was decided, say so in one line. Never share")

    static func agentPrompt(_ screen: String?) -> AgentPromptState? {
        guard let screen, screen.hasPrefix("agentprompt") || screen == "myagent" || screen == "agentrename" else { return nil }
        return .here(AgentPrompt(prompt: screen.hasPrefix("agentpromptempty") ? "" : agentPromptText))
    }

    /// The text the Prompt screen opens with for a screenshot (nil: the saved prompt).
    static func agentPromptDraft(_ screen: String?) -> String? {
        switch screen {
        case "agentpromptedit", "agentprompterror", "agentpromptdiscard": return agentPromptEdited
        case "agentpromptlong":
            // board home/agent-prompt-long: 12 characters too many
            var s = agentPromptEdited
            while s.unicodeScalars.count < 4012 { s += "\n\n" + agentPromptText }
            return String(String.UnicodeScalarView(s.unicodeScalars.prefix(4011))) + "."
        default: return nil
        }
    }
}
