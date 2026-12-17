import BelfryCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Mail client access (IMAP + SMTP), SPEC 19.78; Home canvas boards home/mail-client-account,
// -off, -name, -making, -password(-copied), -setup(-dark), -on(-dark), -turn-off, -devices.
// Me › Apps › Mail client, pushed; every step pushed (never a sheet).
//
// The password is shown once: it lives only in MailPasswordFlow's @State while that screen is up
// (never the model, the store, the Keychain, UserDefaults, a log or Diagnostics). The unlock
// password typed for a later one is a SecureField's @State, cleared as soon as it was sent.

/// One step of making a password, pushed from the Mail client screen.
struct MailMakeRoute: Hashable { var first: Bool }

/// Screenshots (demo only): a step pushed straight onto the place's path at launch, under the Mail
/// client screen, in ONE push (chained pushes at fixed delays were still sliding, or not yet
/// started, when the picture was taken). Carries no password: the flow makes up its own.
enum MailShotRoute: Hashable {
    case flow(first: Bool)
    case setup(name: String?)

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .flow(let first): MailShotFlow(first: first)
        case .setup(let name): MailShotSetup(name: name)
        }
    }

    /// The path under Me's place for a mail client screen (after `.mailClient`), [] = that screen.
    static func steps(_ screen: String) -> [MailShotRoute] {
        switch screen {
        case "mailclientname", "mailclientpassword", "mailclientcopied": return [.flow(first: true)]
        // Set up alone on Mail client: the three-screen path (New password under it) never showed
        // Mail client at all (run 49928360694), likely New password's own navigationDestination(isPresented:)
        // below the top of a path-driven stack
        case "mailclientsetup": return [.setup(name: MailClientWords.suggestions[0])]
        case "mailclientmore", "mailclientunlockwrong": return [.flow(first: false)]
        case "mailclientdetails": return [.setup(name: nil)]
        default: return []
        }
    }
}

/// A path entry closes itself (the Mail client screen's own pushes reset their state instead).
struct MailShotFlow: View {
    @Environment(\.dismiss) private var dismiss
    let first: Bool
    var body: some View { MailPasswordFlow(first: first, close: { dismiss() }) }
}

struct MailShotSetup: View {
    @Environment(\.dismiss) private var dismiss
    let name: String?
    var body: some View { MailClientSetupScreen(name: name, done: { dismiss() }) }
}

struct MailClientScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var making: MailMakeRoute?
    @State private var setup = false
    @State private var askOff = false
    @State private var turningOff = false
    @State private var error: String?

    var body: some View {
        let s = model.mailClientNow
        return List {
            if s.on { onContent(s) } else { offContent(s) }
        }
        .navigationTitle("Mail client")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $making) { r in MailPasswordFlow(first: r.first, close: { making = nil }) }
        .navigationDestination(isPresented: $setup) { MailClientSetupScreen(name: nil, done: { setup = false }) }
        .alert("Turn off and delete your mailbox?", isPresented: $askOff) {
            Button("Turn off and delete", role: .destructive) { turnOff() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your mail clients stop getting mail and their passwords stop working. The mailbox is deleted from the belfry; your messages and groups in Belfry stay. Turning on again starts an empty mailbox.")
        }
        .task { await model.refreshMailClient() }
        .task { await demoSteps() }
    }

    // ---- off (board home/mail-client-off) ----

    @ViewBuilder private func offContent(_ s: MailClientStatus) -> some View {
        Section {
            Text("Read and send your Belfry mail in Thunderbird, Apple Mail or Outlook.")
                .font(.body)
        }
        Section {
            ActionRow(icon: "at", title: "Your address", detail: s.address.isEmpty ? (model.myAddress ?? "") : s.address)
            ActionRow(icon: "folder", title: "A folder for each group", detail: folderLine(s))
            ActionRow(icon: "arrowshape.turn.up.left", title: "Send and reply", detail: "As you, or as a group you may reply for")
            ActionRow(icon: "lock", title: "Only you can read it",
                      detail: "Stored encrypted with your password. Belfry can read it only while your mail client is signed in.")
        } footer: {
            Text("It's an extra copy: your mail still comes to Belfry as today. Mail from before you turn it on isn't in it; channels and private groups aren't either.")
        }
        Section {
            // only opens the next step (the work is that step's button)
            Button { hideKeyboard(); making = MailMakeRoute(first: true) } label: {
                Text("Turn on").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("mailclient-turn-on")
        }
    }

    private func folderLine(_ s: MailClientStatus) -> String {
        let names = s.folders.compactMap { model.mailFolderName($0) }
        let rule = "closed groups you're in that have an address"
        return names.isEmpty ? "Closed groups you're in that have an address" : names.joined(separator: ", ") + ": " + rule
    }

    // ---- on (boards home/mail-client-on, -turn-off) ----

    @ViewBuilder private func onContent(_ s: MailClientStatus) -> some View {
        Section {
            HStack {
                Toggle(isOn: Binding(get: { !turningOff }, set: { if !$0 { askOff = true } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mail client access")
                        Text(MailClientWords.onLine(since: s.since)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .tint(Theme.toggle)
                .disabled(turningOff)
                if turningOff { ProgressView().controlSize(.small) }
            }
            .accessibilityIdentifier("mailclient-switch")
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
        }
        Section("In your mailbox") {
            ActionRow(icon: "tray", title: "Inbox", detail: s.address)
            ForEach(s.folders, id: \.self) { f in
                if let n = model.mailFolderName(f) {
                    ActionRow(icon: "folder", title: n, detail: f)
                } else {
                    ActionRow(icon: "folder", title: f)
                }
            }
        }
        Section {
            MailPasswordRows(passwords: s.passwords)
            Button { hideKeyboard(); making = MailMakeRoute(first: false) } label: {
                Label("Make a password", systemImage: "plus")
            }
            .accessibilityIdentifier("mailclient-make")
        } header: {
            Text("Passwords")
        } footer: {
            Text("One per mail client. Remove one and that mail client stops getting mail.")
        }
        Section {
            Button { setup = true } label: {
                HStack {
                    ActionRow(icon: "gearshape", title: "Setup details")
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// The alert's "Turn off and delete": the switch locks with a spinner until the belfry answered.
    private func turnOff() {
        guard !turningOff else { return }
        turningOff = true
        error = nil
        Task { @MainActor in
            error = await model.turnOffMailClient()
            turningOff = false
        }
    }

    /// Screenshots: the alert a tap opens. (The pushed steps come on the path at launch,
    /// `MailShotRoute`: this screen may sit under them, so it never pushes by itself.)
    @MainActor private func demoSteps() async {
        guard model.isDemo, model.launch.screen == "mailclientturnoff" else { return }
        try? await Task.sleep(nanoseconds: 1_000_000_000) // after the push: an alert asked during it is dropped
        askOff = true
    }
}

/// The passwords' rows: name, last used, a red trash (boards home/mail-client-remove,
/// -remove-last). The trash asks first ("Remove “name”?"); Remove locks the row with a spinner
/// until the belfry answered, then the row goes. The last one can't be removed: the trash says
/// why, with one button (the server refuses it too: 409 last_password). The Mail client screen
/// and Devices both show them.
struct MailPasswordRows: View {
    @EnvironmentObject var model: AppModel
    let passwords: [MailClientPassword]
    @State private var asking: MailClientPassword?
    @State private var lastOne = false
    @State private var removing: String?
    @State private var error: String?

    var body: some View {
        Group {
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            ForEach(passwords) { p in
                HStack(spacing: 12) {
                    Image(systemName: "envelope").font(.title3).foregroundStyle(.secondary).frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).font(.body).lineLimit(1)
                        Text(MailClientWords.lastUsed(p.lastUsed, now: Int.now)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if removing == p.id {
                        ProgressView()
                    } else {
                        // only asks: the work is the alert's Remove
                        Button(role: .destructive) { trash(p) } label: {
                            Image(systemName: "trash").foregroundStyle(.red).frame(minWidth: 32, minHeight: 32)
                        }
                        .buttonStyle(.borderless)
                        .disabled(removing != nil)
                        .accessibilityLabel("Remove \(p.name)")
                        .accessibilityIdentifier("mailclient-remove")
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .alert("Remove “\(asking?.name ?? "")”?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { p in
            Button("Remove", role: .destructive) { remove(p) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("That mail client stops getting mail. The others keep working.")
        }
        .alert("This is your last password", isPresented: $lastOne) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("To stop, turn the mail client off.")
        }
        .task { await demoAsk() }
    }

    private func trash(_ p: MailClientPassword) {
        error = nil
        if passwords.count <= 1 { lastOne = true } else { asking = p }
    }

    /// The alert's Remove: the row locks with a spinner, then goes when the belfry said so.
    private func remove(_ p: MailClientPassword) {
        guard removing == nil else { return }
        removing = p.id
        Task { @MainActor in
            let r = await model.removeMailPassword(p)
            removing = nil
            switch r {
            case .none: break
            case .some(MailClientWords.lastPassword): lastOne = true
            case .some(let e): error = e
            }
        }
    }

    /// Screenshots: the question, and the last one's answer.
    @MainActor private func demoAsk() async {
        guard model.isDemo, let screen = model.launch.screen, screen == "mailclientremove" || screen == "mailclientremovelast" else { return }
        try? await Task.sleep(nanoseconds: 1_200_000_000) // after the push: an alert asked during it is dropped
        if screen == "mailclientremove" { asking = passwords.last } else { lastOne = true }
    }
}

/// Name it, make it (boards -name, -making), then the password once (-password, -copied).
struct MailPasswordFlow: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    let first: Bool
    let close: () -> Void
    @State private var name = ""
    /// A password the member already has (only for a later one): never kept, cleared once sent.
    @State private var unlock = ""
    @State private var asksUnlock = false
    /// The last unlock didn't open the mailbox (401 wrong_unlock): the field is red until edited.
    @State private var wrongUnlock = false
    @State private var error: String?
    /// The password just made: here and nowhere else, while this screen is up.
    @State private var made: MailClientMade?
    @State private var copied = false
    @State private var showSetup = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let made { shown(made) } else { form }
        }
        .navigationBarBackButtonHidden(made != nil)
        .toolbar {
            if made != nil { ToolbarItem(placement: .confirmationAction) { Button("Done") { close() } } }
        }
        .navigationDestination(isPresented: $showSetup) {
            MailClientSetupScreen(name: made?.name, server: made?.server, done: close)
        }
        .onAppear {
            asksUnlock = !first || model.mailClientNow.on
            demoState()
        }
    }

    // ---- name (board -name, -making) ----

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .font(.body)
                    .focused($focused)
                    .textInputAutocapitalization(.sentences)
                    .submitLabel(.done)
                    .accessibilityIdentifier("mailclient-name")
            } header: {
                Text("Each mail client gets its own password. Name it so you know which is which.").textCase(nil)
            }
            Section {
                ForEach(MailClientWords.suggestions, id: \.self) { s in
                    Button { name = s } label: {
                        HStack {
                            Text(s).foregroundStyle(.primary)
                            Spacer()
                            if name == s { Image(systemName: "checkmark").foregroundStyle(Color.brand) }
                        }
                    }
                }
            }
            if asksUnlock {
                // board home/mail-client-name-unlock(-wrong): a later password needs one that opens the mailbox
                Section {
                    SecureField("A password you already use", text: $unlock)
                        .font(.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(wrongUnlock ? Color.red : Color.primary)
                        .listRowBackground(wrongUnlock ? Color.red.opacity(0.12) : nil)
                        .onChange(of: unlock) { _, _ in wrongUnlock = false }
                        .accessibilityIdentifier("mailclient-unlock")
                } header: {
                    Text("A password you already use")
                } footer: {
                    if wrongUnlock {
                        Text("That password doesn't open your mailbox. Type one your mail clients already use.").foregroundStyle(.red)
                    } else {
                        Text("It unlocks your mailbox for the new one. Belfry doesn't keep it.")
                    }
                }
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            Section {
                BusyButton(action: make) {
                    Text("Make a password").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .disabled(MailClientWords.cleanName(name) == nil || (asksUnlock && unlock.isEmpty))
                .accessibilityIdentifier("mailclient-make-password")
            } footer: {
                if !asksUnlock { Text("The first time, it also makes your mailbox.") }
            }
        }
        .navigationTitle("New password")
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor private func make() async {
        hideKeyboard()
        error = nil
        wrongUnlock = false
        let key = asksUnlock ? unlock : nil
        unlock = ""
        switch await model.makeMailPassword(name: name, unlock: key) {
        case .success(let m):
            made = m
        case .failure(let e) where e.code == "wrong_unlock":
            wrongUnlock = true
        case .failure(let e):
            error = e.message
            // turned on elsewhere meanwhile: a later password needs one that works
            if e.code == "already_on" || model.mailClientNow.on { asksUnlock = true }
        }
    }

    // ---- the password, once (board -password, -copied) ----

    private func shown(_ m: MailClientMade) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.name).font(.headline)
                    Text("Here is the password for this mail client. You'll see it only now.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            Section {
                Text(m.password)
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .privacySensitive()
                    // not in the app switcher's picture
                    .redacted(reason: scenePhase == .active ? [] : .placeholder)
                    .accessibilityLabel("The password")
                    .accessibilityValue(m.password)
                Button { copy(m.password) } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(maxWidth: .infinity)
                }
                .sensoryFeedback(.success, trigger: copied) { _, new in new }
                .accessibilityIdentifier("mailclient-copy")
            }
            Section {
                Label("It also unlocks your mailbox. Belfry doesn't keep it: lost, make a new one.", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .listRowBackground(Color.orange.opacity(0.14))
            }
            Section {
                Button { showSetup = true } label: {
                    Text("Set up the mail client").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("mailclient-setup")
            }
        }
        .navigationTitle(m.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// On this phone only (no Handoff to other devices) and gone from the pasteboard after 5 minutes.
    private func copy(_ password: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: password]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        copied = true
    }

    /// Screenshots (demo only; the demo's password is made up).
    private func demoState() {
        guard model.isDemo, let screen = model.launch.screen else { return }
        switch screen {
        case "mailclientname": name = MailClientWords.suggestions[0]
        case "mailclientmore", "mailclientunlockwrong":
            name = MailClientWords.suggestions[1]
            // made-up dots for the picture (demo only); nothing is sent
            unlock = screen == "mailclientunlockwrong" ? "not-a-real-password" : "demo-demo-demo-demo"
            if screen == "mailclientunlockwrong" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { wrongUnlock = true } }
        case "mailclientpassword", "mailclientcopied", "mailclientsetup":
            made = MailClientMade(password: AppModel.demoPassword, name: MailClientWords.suggestions[0], server: model.mailClientServer)
            copied = screen == "mailclientcopied"
        default: break
        }
    }
}

/// Where a mail app connects (board -setup): you, getting mail (IMAP), sending mail (SMTP); Copy
/// on each value. NAME: the password just made (nil = Setup details from the Mail client screen).
struct MailClientSetupScreen: View {
    @EnvironmentObject var model: AppModel
    let name: String?
    var server: MailClientServer? = nil
    let done: () -> Void

    var body: some View {
        let srv = server ?? model.mailClientServer
        let address = srv?.username.isEmpty == false ? srv!.username : (model.mailClientNow.address.isEmpty ? (model.myAddress ?? "") : model.mailClientNow.address)
        return List {
            Section {
                Text("In your mail client, add an account and choose to set it up yourself (“manual”). Fill in:")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("You") {
                SetupValueRow(title: "Name", value: model.realName(model.me).isEmpty ? "You" : model.realName(model.me), copy: false)
                SetupValueRow(title: "E-mail address", value: address)
                SetupValueRow(title: "User name", value: address)
                SetupValueRow(title: "Password", value: name != nil ? "The one you just made" : "The one you made for that mail client", copy: false)
            }
            if let srv {
                Section("Getting mail (IMAP)") {
                    SetupValueRow(title: "Server", value: srv.host)
                    LabeledContent("Port", value: String(srv.imap.port))
                    LabeledContent("Security", value: srv.imap.words)
                }
                Section {
                    SetupValueRow(title: "Server", value: srv.host)
                    if let first = srv.smtp.first {
                        LabeledContent("Port", value: String(first.port))
                        LabeledContent("Security", value: first.words)
                    }
                } header: {
                    Text("Sending mail (SMTP)")
                } footer: {
                    Text(smtpOthers(srv))
                }
            }
            Section {
                Button { done() } label: { Text("Done").font(.body.weight(.semibold)).frame(maxWidth: .infinity) }
                    .accessibilityIdentifier("mailclient-setup-done")
            }
        }
        .navigationTitle(name ?? "Set up")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// "Or port 587 with STARTTLS. Most mail clients find the rest by themselves…"
    private func smtpOthers(_ s: MailClientServer) -> String {
        let more = s.smtp.dropFirst().map { "Or port \($0.port) with \($0.words). " }.joined()
        return more + "Most mail clients find the rest by themselves once you give your address and password."
    }
}

/// A label over its value, and Copy beside it (a checkmark and the success haptic once copied).
struct SetupValueRow: View {
    let title: String
    let value: String
    var copy = true

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.body).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 4)
            if copy && !value.isEmpty {
                CopyRow(text: value).buttonStyle(.borderless).labelStyle(.titleAndIcon).font(.subheadline)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
