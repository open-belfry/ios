import BelfryCore
import SwiftUI

/// "You were signed out on this phone." (board encrypted/signed-out): an account whose session was ended
/// elsewhere. Its messages stay, closed, until the same account signs in again.
struct ClosedScreen: View {
    @EnvironmentObject var model: AppModel
    let entry: AccountEntry
    @State private var asks = false
    @State private var others = false

    private var community: String { AccountSwitch.title(entry) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.top, 16)
            Spacer()
            Text("You were signed out on this phone.").font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Your messages are kept here. They open again when you sign in with the same account.")
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            Button { model.logInClosed(entry) } label: {
                Text("Log in").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .padding(.top, 28)
            .accessibilityIdentifier("closed-login")
            Button("Clear everything here") { others = model.othersHave(entry); asks = true }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.top, 8)
                .accessibilityIdentifier("closed-clear")
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .alert("Clear everything here?", isPresented: $asks) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { model.clearClosed() }
        } message: {
            Text(others ? "Your messages stay on your other devices." : "This is the only device with your messages. Clearing them can't be undone.")
        }
        .onAppear {
            if model.launch.signin == "closed-clear" || model.launch.signin == "closed-other" { others = model.othersHave(entry); asks = true }
        }
    }

    /// The community; with other accounts on this phone, the way to them.
    @ViewBuilder private var header: some View {
        let rest = model.accounts.accounts.filter { $0.slot != entry.slot }
        if rest.isEmpty || model.launch.signin != nil { name } else {
            Menu {
                ForEach(rest) { a in
                    Button { model.switchAccount(a.slot) } label: { Text(AccountSwitch.title(a)); Text(AccountSwitch.short(a)) }
                }
            } label: {
                HStack(spacing: 6) { name; Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("closed-accounts")
        }
    }
    private var name: some View {
        HStack(spacing: 10) {
            AccountTile(entry: entry, size: 30)
            Text(community).font(.headline).foregroundStyle(.primary)
        }
    }
}

/// The top of Messages after signing in again, when a waiting message could not be sealed anew.
struct LostAnewLine: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(model.lostAnew == 1 ? "1 message wasn't sent. Send it again if you still want to."
                 : "\(model.lostAnew) messages weren't sent. Send them again if you still want to.")
                .font(.subheadline)
            Spacer(minLength: 0)
            Button { model.lostAnewSeen() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("Close")
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("lost-anew")
    }
}
