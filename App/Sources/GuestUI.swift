import BelfryCore
import SwiftUI

// Guest mode's own screens (SPEC 19.26; web GuestJoin.tsx): the one loading screen from a guest
// link to its channel, the screen of a link that can't be used, the bar standing where the
// composer would be, and the Join sheet (name and e-mail, then the code sent by e-mail). Every
// text is fixed or comes from the belfry's answer; nothing from the link's address.

/// From the link to the channel: one calm screen, nothing else drawn in between.
struct OpeningScreen: View {
    let opening: Opening

    var body: some View {
        VStack(spacing: 18) {
            ProgressView().controlSize(.large)
            SwiftUI.Group {
                if let name = opening.name, !name.isEmpty { Text("Opening ") + Text("# \(name)").bold() + Text("…") } else { Text("Opening…") }
            }
            .font(.title3)
            .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A guest link that can't be used (closed, unknown, no connection): why, and what to do.
struct InviteProblemScreen: View {
    @EnvironmentObject var model: AppModel
    let problem: InviteProblem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BelfryMark().frame(width: 56, height: 56).accessibilityHidden(true)
                Text("This invite can’t be used").font(.title.bold())
                Label(problem.message, systemImage: problem.closed ? "xmark.octagon" : "exclamationmark.triangle")
                    .foregroundStyle(problem.closed ? .red : .primary)
                if !problem.closed {
                    Button { model.retryInvite() } label: { Text("Try again").frame(maxWidth: .infinity).padding(.vertical, 6) }
                        .buttonStyle(.brand)
                }
                Button {
                    if problem.closed { model.pendingInvite = nil }
                    model.inviteSignInFirst = true
                } label: { Text("I have an account: sign in").frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.bordered)
                Button("Close") { model.dropInvite() }.frame(maxWidth: .infinity)
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Where the composer would be: you are reading; Join opens the sheet.
struct GuestBar: View {
    @EnvironmentObject var model: AppModel
    let group: String

    var body: some View {
        let g = model.group(group)
        HStack(spacing: 12) {
            (Text("Guest mode").bold() + Text(" · You’re reading \(model.derive.label(group)) as a guest."))
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Join") { model.joinAsked = true }
                .buttonStyle(.brand)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .floatingBar()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Guest mode")
    }
}

/// Join (guest mode: name + e-mail) or save the account (a guest with a name: the e-mail only),
/// then the code step, which says where the code went. 409 `taken`: "Sign in instead".
struct JoinSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// A guest who has a name already: the e-mail alone.
    var saveOnly = false
    var onSaved: ((String) -> Void)?

    enum Step { case who, code, taken }
    @State private var step = Step.who
    @State private var name = ""
    @State private var email = ""
    @State private var digits = ""
    @State private var verifying = false
    @State private var error: String?
    @State private var note: String?
    @State private var moved = false
    /// `taken`: the account's name@domain, when the belfry said (prefills the sign-in).
    @State private var takenAddress: String?
    /// What the person typed, as it was when the code went out.
    @State private var sentTo = ""
    @State private var resendAt = Date()
    @State private var launched = false
    @State private var summary = "weekly"
    /// When the first code check whose answer was lost (no connection, a timeout, a 5xx) started:
    /// it may have used the code on the belfry, so a later "expired" may mean it worked.
    @State private var maybeReachedAt: Int?
    @FocusState private var codeFocused: Bool

    var askName: Bool { !saveOnly }

    var label: String {
        let id = model.guestChannel ?? ""
        let g = model.group(id)
        _ = g
        return id.isEmpty ? "" : model.derive.label(id)
    }

    var title: String {
        switch step {
        case .code: return "Check your e-mail"
        case .taken: return "You have an account here"
        case .who:
            if model.sessionMemberLink != nil { return "Join \(model.config.name)" }
            return saveOnly ? "Save your account" : (label.isEmpty ? "Join" : "Join \(label)")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch step {
                    case .who: who
                    case .code: code
                    case .taken: taken
                    }
                }
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() }.disabled(verifying) } }
        }
        .interactiveDismissDisabled(verifying)
        .onAppear {
            // screenshots: the code step with a made-up address (nothing is sent)
            if model.launch.guest == "code", !launched { launched = true; name = "Lou"; sentTo = "lou@example.org"; step = .code; resendAt = Date().addingTimeInterval(30) }
            else if step == .who { focusSoon(model) { whoField = askName ? .name : .email } }
        }
    }

    private enum WhoField { case name, email }
    @FocusState private var whoField: WhoField?

    @ViewBuilder var who: some View {
        Text(saveOnly
             ? "Add your e-mail address to come back from any device. We’ll send a 6-digit code to it."
             : model.sessionMemberLink.map { "Your name and e-mail address, and you join as \($0.asWho). We’ll send a 6-digit code to your e-mail to confirm it." }
                ?? "Your name and e-mail address, and you can write here. We’ll send a 6-digit code to your e-mail to confirm it.")
            .foregroundStyle(.secondary)
        if askName {
            field("Your name") {
                TextField("The name people here will see", text: $name)
                    .textContentType(.name)
                    .submitLabel(.next)
                    .focused($whoField, equals: .name)
                    .onSubmit { whoField = .email }
            }
        }
        field("E-mail") {
            TextField("you@example.org", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($whoField, equals: .email)
                .onSubmit {
                    guard GuestJoinForm.canContinue(name: name, email: email, askName: askName) else { return }
                    Task { _ = await send() }
                }
        }
        // a topic reached by a printed card: its summary by e-mail (canvas cards/follow-channel-form)
        if model.guestCardTopic != nil { SummaryPicker(choice: $summary) }
        if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout) }
        BusyButton { _ = await send() } label: { Text("Continue").frame(maxWidth: .infinity).padding(.vertical, 6) }
            .buttonStyle(.brand)
            .disabled(!GuestJoinForm.canContinue(name: name, email: email, askName: askName))
        if !saveOnly {
            Text("Already have an account on \(model.config.domain)? Use its e-mail address.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    func field<F: View>(_ label: String, @ViewBuilder _ f: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.semibold))
            f()
                .font(.body)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder var code: some View {
        (Text("We sent a 6-digit code ") + Text("by e-mail").bold() + Text(" to ") + Text(sentTo).bold() + Text(". It can take a minute."))
        CodeBoxes(digits: $digits, enabled: !verifying, focused: $codeFocused) { Task { await verify() } }
        SwiftUI.Group {
            if verifying {
                HStack(spacing: 10) { ProgressView(); Text("Checking the code…") }
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let note {
                Text(note).foregroundStyle(.secondary)
            } else {
                Text("Not there? Look in your spam folder.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        // the digits stayed (the connection failed, not the code): the same code again
        if !verifying && error != nil && NativeSignIn.isCode(digits) {
            BusyButton { await verify() } label: { Text("Try again").frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.brand)
        }
        Divider()
        VStack(alignment: .leading, spacing: 18) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = max(0, Int(resendAt.timeIntervalSince(context.date).rounded(.up)))
                ActionButtonRow(icon: "envelope", title: wait > 0 ? "Send a new code (in \(wait) s)" : "Send a new code") {
                    if await send() { note = "A new code is on its way to your e-mail." }
                }
                .disabled(wait > 0 || verifying)
                .opacity(wait > 0 ? 0.5 : 1)
            }
            Button {
                step = .who; error = nil; note = nil; digits = ""
            } label: { ActionRow(icon: "chevron.left", title: "Use another address") }
            .buttonStyle(.plain)
            .disabled(verifying)
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { codeFocused = true } }
    }

    @ViewBuilder var taken: some View {
        Text(GuestJoinError.taken.message).font(.headline)
        Text(sentTo).bold()
        Text(moved && !label.isEmpty ? "Sign in with it: \(label) is waiting there." : "Sign in with it instead.").foregroundStyle(.secondary)
        BusyButton {
            await model.signInInstead(channel: model.guestChannel ?? "", moved: moved, nip05: takenAddress, typed: sentTo)
        } label: { Text("Sign in instead").frame(maxWidth: .infinity).padding(.vertical, 6) }
        .buttonStyle(.brand)
        if !moved {
            Button { step = .who; error = nil } label: { Text("Use another address").frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.bordered)
        }
    }

    private func fail(_ f: GuestJoinFailure) {
        if f.error == .taken { moved = f.moved; takenAddress = f.nip05; step = .taken; error = nil; return }
        error = f.display
    }

    @discardableResult
    private func send() async -> Bool {
        error = nil
        note = nil
        let typed = email.jsTrim()
        if let f = await model.sendJoinCode(email: typed, name: askName ? name : nil) { fail(f); return false }
        sentTo = typed
        digits = ""
        maybeReachedAt = nil
        resendAt = Date().addingTimeInterval(30)
        step = .code
        return true
    }

    private func verify() async {
        guard !verifying, NativeSignIn.isCode(digits) else { return }
        if model.launch.guest == "code" { return } // screenshots send nothing
        verifying = true
        error = nil
        note = nil
        codeFocused = false
        let started = Int.now
        let f = await model.verifyJoinCode(email: sentTo, code: digits, name: askName ? name : nil, since: maybeReachedAt,
                                           summary: model.guestCardTopic != nil ? summary : nil)
        verifying = false
        if let f {
            // a wrong or expired code is cleared; a failed connection keeps the digits for Try again
            if f.error.clearsCode {
                digits = ""
                if step == .code { codeFocused = true }
            } else if f.error.mayHaveReached, maybeReachedAt == nil {
                maybeReachedAt = started
            }
            fail(f)
            return
        }
        maybeReachedAt = nil
        onSaved?(sentTo)
        dismiss()
    }
}

/// A belfry member link (SPEC 19.43; web MemberInviteScreen): no channel behind it, only "sign up
/// or log in". Signed out (`invite` set): Sign up uses the link with a new key and opens the Join
/// sheet; Log in signs in first and the link is used by that account after. Already reading with
/// such a link (`invite` nil): both open the Join sheet (an e-mail that has an account here signs
/// in with it).
struct MemberInviteScreen: View {
    @EnvironmentObject var model: AppModel
    var invite: MemberInvite? = nil

    var body: some View {
        let link = invite?.member ?? model.sessionMemberLink ?? MemberLinkInfo(role: "member", label: "Member", membership: "permanent")
        let community = communityName
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BelfryMark().frame(width: 56, height: 56).accessibilityHidden(true)
                Text("You’re invited to \(community)").font(.title.bold())
                    .accessibilityIdentifier("member-invite-title")
                if let by = invite?.info.inviter, !by.isEmpty { Text("\(by) invited you.").foregroundStyle(.secondary) }
                Text("Join as \(link.asWho)\(link.lengthLine). No password: a 6-digit code by e-mail.")
                    .foregroundStyle(.secondary)
                BusyButton {
                    if invite != nil { model.memberSignUp() } else { hideKeyboard(); model.joinAsked = true }
                } label: { Text("Sign up").frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.brand)
                .accessibilityIdentifier("member-signup")
                Button {
                    if invite != nil { model.memberLogIn() } else { hideKeyboard(); model.joinAsked = true }
                } label: { Text("I have an account: log in").frame(maxWidth: .infinity).padding(.vertical, 6) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("member-login")
                if invite != nil {
                    Button("Not now") { model.dropMemberInvite() }.frame(maxWidth: .infinity)
                }
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .sheet(isPresented: invite == nil ? $model.joinAsked : Binding<Bool>.constant(false)) { JoinSheet() }
    }

    /// The community's name from the belfry's answer (or its domain); never from the link.
    private var communityName: String {
        if let i = invite {
            let n = i.info.community.jsTrim()
            return n.isEmpty ? i.invite.domain : n
        }
        return model.config.name
    }
}
