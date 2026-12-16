import BelfryCore
import SwiftUI

// SPEC 19.79 (boards home/agent-prompt, -edit, -saving, -error, -long, -discard, -empty,
// -empty-edit; approved by Xavier 2026-12-16): on my agent's profile, right under the header and
// only for its owner, two rows: Name (opens Rename) and Prompt (its first 4 lines; "Write a
// prompt" while it has none). Each row pushes its own screen. No Prompt row for an agent this
// belfry does not run (`404 not_run_here`). The board's "Message" button is not built (the lead:
// agents the belfry runs answer only in channels).

/// The owner's rows under the header of my agent's profile.
struct AgentOwnerSection: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let rename: () -> Void
    let editPrompt: () -> Void

    var body: some View {
        let name = model.name(pubkey)
        Section {
            Button(action: rename) {
                HStack {
                    Text("Name").foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    Text(name).foregroundStyle(.secondary).lineLimit(1)
                    Chevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Rename")
            .accessibilityIdentifier("agent-rename")
            if let prompt = shownPrompt {
                Button(action: editPrompt) { promptRow(prompt, name: name) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("agent-prompt-row")
            }
        } header: {
            Text("Only you see this")
        }
    }

    /// nil: no Prompt row (not known yet, or `not_run_here`).
    private var shownPrompt: String? {
        guard case .here(let p)? = model.agentPromptNow(pubkey) else { return nil }
        return p.prompt
    }

    private func promptRow(_ prompt: String, name: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if prompt.isEmpty {
                    Text("Write a prompt").foregroundStyle(Color.brand)
                    Text("Tell \(name) what to do and how.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Prompt").foregroundStyle(.primary)
                    Text(prompt).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                }
            }
            Spacer(minLength: 0)
            Chevron()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// The Prompt screen, pushed: the whole prompt in one field, Save top right once something
/// changed, the count under it (up to the belfry's max, 4,000), ‹ asks before dropping changes.
struct AgentPromptScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let pubkey: String
    @State private var text = ""
    @State private var saved = ""
    @State private var limit = AgentPrompt.defaultMax
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?
    @State private var askDiscard = false
    @FocusState private var focused: Bool

    private var changed: Bool { AgentPrompt.trimmed(text) != AgentPrompt.trimmed(saved) }
    private var count: Int { AgentPrompt.length(text) }
    private var over: Int { count - limit }
    private var canSave: Bool { changed && over <= 0 && !saving }

    var body: some View {
        let name = model.name(pubkey)
        Form {
            Section {
                TextField(placeholder(name), text: $text, axis: .vertical)
                    .font(.body)
                    .lineLimit(12...)
                    .focused($focused)
                    .disabled(saving)
                    .accessibilityIdentifier("agent-prompt-field")
            } footer: {
                footer(name)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Prompt")
        .navigationBarTitleDisplayMode(.inline)
        // ‹ asks first while there are changes (hiding the system one also stops the back swipe)
        .navigationBarBackButtonHidden(changed || saving)
        .toolbar {
            if changed || saving {
                ToolbarItem(placement: .topBarLeading) {
                    Button { hideKeyboard(); askDiscard = true } label: {
                        Image(systemName: "chevron.backward").fontWeight(.semibold)
                    }
                    .disabled(saving)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("agent-prompt-back")
                }
            }
            // Save only once something changed; on an empty prompt it shows, off, until something is typed
            if changed || saving || saved.isEmpty {
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: {
                        if saving {
                            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Saving…") }
                        } else {
                            Text("Save").fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("agent-prompt-save")
                }
            }
        }
        .confirmationDialog("Discard your changes?", isPresented: $askDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { text = saved; dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("\(name) keeps its saved prompt.")
        }
        .onAppear(perform: load)
    }

    private func placeholder(_ name: String) -> String {
        "What should \(name) do, and how? For example: keep the garden rota and post a reminder the evening before each shift."
    }

    @ViewBuilder private func footer(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error {
                Text(error).foregroundStyle(Color.red).accessibilityIdentifier("agent-prompt-error")
            }
            if over > 0 {
                Text(over == 1 ? "1 character too many." : "\(over.formatted()) characters too many.").foregroundStyle(Color.red)
            } else {
                Text("\(name) follows it from its next answer. Only you see it.")
            }
            HStack {
                Spacer()
                Text("\(count.formatted()) / \(limit.formatted())")
                    .monospacedDigit()
                    .foregroundStyle(over > 0 ? Color.red : Color.secondary)
                    .accessibilityIdentifier("agent-prompt-count")
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if case .here(let p)? = model.agentPromptNow(pubkey) { saved = p.prompt; limit = p.max }
        let screen = model.launch.screen
        text = (model.isDemo ? Demo.agentPromptDraft(screen) : nil) ?? saved
        if screen == "agentprompterror" { error = BelfryAPI.promptNotSaved }
        if screen == "agentpromptdiscard" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { askDiscard = true } }
        // a first prompt: straight to the keyboard (not for the screenshots)
        if saved.isEmpty && screen?.hasPrefix("agentprompt") != true { focused = true }
    }

    /// Locks the field and Save ("Saving…") until the belfry answered; back to the profile when
    /// saved (no toast); else the red line, the text as typed, Save live again.
    private func save() {
        guard canSave else { return }
        saving = true
        error = nil
        focused = false
        let typed = text
        Task { @MainActor in
            let e = await model.saveAgentPrompt(pubkey, typed)
            saving = false
            if let e {
                error = e
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            } else {
                saved = typed
                text = typed
                dismiss()
            }
        }
    }
}
