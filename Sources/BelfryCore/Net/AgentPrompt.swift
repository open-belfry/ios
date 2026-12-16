import Foundation

// An agent's prompt, changed by its owner (SPEC 19.78; open-belfry/server docs/belfry-agents.md
// §12, agentprompt.py, 2026-12-16): `GET /api/v1/agents/<pubkey>/prompt` → {"prompt", "max",
// "editable"}; `POST` the same path with {"prompt"} (0–4000 characters, trimmed) → the same
// answer. NIP-98 by the agent's owner. `404 not_run_here`: this belfry does not run the agent
// (one run elsewhere with a link): it has no prompt here, and the app shows no Prompt part.

public struct AgentPrompt: Hashable, Sendable, Codable {
    /// The server's limit (and ours when the answer has none).
    public static let defaultMax = 4000

    public let prompt: String
    public let max: Int
    public let editable: Bool
    public init(prompt: String, max: Int = AgentPrompt.defaultMax, editable: Bool = true) {
        self.prompt = prompt; self.max = max; self.editable = editable
    }

    /// The answer's body; nil when it has no `prompt` string.
    public static func parse(_ b: [String: Any]?) -> AgentPrompt? {
        guard let b, let p = b["prompt"] as? String else { return nil }
        let m = BelfryAPI.int(b["max"]).flatMap { $0 > 0 ? $0 : nil } ?? defaultMax
        return AgentPrompt(prompt: p, max: m, editable: BelfryAPI.bool(b["editable"]) ?? true)
    }

    /// What the server counts: the trimmed text's characters (Python's `len`, code points).
    public static func length(_ text: String) -> Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    }

    /// The text as it is sent (trimmed, as the server keeps it).
    public static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Where the prompt of one agent stands, as kept on the device (kv `agent-prompt:<pubkey>`).
public enum AgentPromptState: Hashable, Sendable, Codable {
    /// The belfry runs it: its prompt ("" = none yet).
    case here(AgentPrompt)
    /// `404 not_run_here`: no Prompt part at all.
    case notRunHere
}

extension BelfryAPI {
    func agentPromptURL(_ pubkey: String) -> String { base + "/agents/" + pubkey + "/prompt" }

    /// The prompt of my agent PUBKEY; `.notRunHere` on `404 not_run_here`.
    public func agentPrompt(_ pubkey: String) async throws -> AgentPromptState {
        guard isHex64(pubkey) else { throw ApiError("invalid", 0, BelfryAPI.generic) }
        let a = try await signed(agentPromptURL(pubkey))
        if a.status == 404, a.error == "not_run_here" { return .notRunHere }
        guard a.ok, let p = AgentPrompt.parse(a.body) else { throw BelfryAPI.fail(a, BelfryAPI.agentPromptErrors, BelfryAPI.promptNotRead) }
        return .here(p)
    }

    /// Saves PROMPT (trimmed here as the server does); the belfry's answer is what it keeps.
    public func setAgentPrompt(_ pubkey: String, prompt: String) async throws -> AgentPromptState {
        guard isHex64(pubkey) else { throw ApiError("invalid", 0, BelfryAPI.generic) }
        let a = try await signed(agentPromptURL(pubkey), method: "POST", json: ["prompt": AgentPrompt.trimmed(prompt)])
        if a.status == 404, a.error == "not_run_here" { return .notRunHere }
        guard a.ok, let p = AgentPrompt.parse(a.body) else { throw BelfryAPI.fail(a, BelfryAPI.agentPromptErrors, BelfryAPI.promptNotSaved) }
        return .here(p)
    }

    /// Board home/agent-prompt-error: the text stays, Save is live again.
    public static let promptNotSaved = "Couldn't save. Your text is still here. Check the connection and try Save again."
    static let promptNotRead = "The prompt could not be read just now."
    public static let agentPromptErrors = [
        "not_owner": "Only its member changes an agent's prompt.",
        "not_run_here": "This belfry doesn't run this agent: it has no prompt here.",
        "invalid": "A prompt is up to 4,000 characters.",
    ]

    /// The line under the field after a failed save: the server's code when it has its own
    /// words, else the board's (no connection, no answer, the signer, anything else).
    public static func promptSaveLine(_ e: Error) -> String {
        guard let a = e as? ApiError, let m = agentPromptErrors[a.code] ?? common[a.code] else { return promptNotSaved }
        return m
    }
}
