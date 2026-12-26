import BelfryCore
import SwiftUI

/// "You were signed out on this phone." (board encrypted/signed-out): an account whose session was ended
/// elsewhere. Its messages stay, closed, until the same account signs in again. No person's name stands
/// here, nobody's: whoever finds a lost phone reads this too.
struct ClosedScreen: View {
    @EnvironmentObject var model: AppModel
    let place: ClosedPlace
    @State private var asks = false
    @State private var others = false

    private var entry: AccountEntry { place.entry }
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
            if let n = place.unsent, n > 0 {
                Text(n == 1 ? "1 message hasn't been sent yet." : "\(n) messages haven't been sent yet.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                    .accessibilityIdentifier("closed-unsent")
            }
            Button { model.logInClosed() } label: {
                Text("Log in").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .padding(.top, 28)
            .accessibilityIdentifier("closed-login")
            Button("Clear everything here") { others = model.othersHave(place); asks = true }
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
            Button("Clear", role: .destructive) { model.clearClosed(place) }
        } message: {
            Text(others ? "Your messages stay on your other devices." : "This is the only device with your messages. Clearing them can't be undone.")
        }
        .onAppear {
            if model.launch.signin == "closed-clear" || model.launch.signin == "closed-other" { others = model.othersHave(place); asks = true }
        }
    }

    /// The community; with other accounts on this phone, the way to them.
    @ViewBuilder private var header: some View {
        let rest = model.accounts.accounts, closed = model.closedPlaces.filter { $0.id != place.id }
        if (rest.isEmpty && closed.isEmpty) || model.launch.signin != nil { name } else {
            Menu {
                ForEach(rest) { a in
                    Button { model.switchAccount(a.slot) } label: { Text(AccountSwitch.title(a)); Text(AccountSwitch.role(a)) }
                }
                ForEach(closed) { p in
                    Button { model.showClosed(p) } label: { Text(AccountSwitch.title(p.entry)); Text("Signed out") }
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

/// The top of Messages after signing in again, when a waiting message could not be sealed anew or goes only now.
struct LostAnewLine: View {
    @EnvironmentObject var model: AppModel
    private var words: String {
        var parts = [String]()
        let lost = model.lostAnew, late = model.lateAnew
        if lost > 0 { parts.append(lost == 1 ? "1 message wasn't sent. Send it again if you still want to." : "\(lost) messages weren't sent. Send them again if you still want to.") }
        if late > 0 { parts.append(late == 1 ? "1 message you wrote before is being sent now." : "\(late) messages you wrote before are being sent now.") }
        return parts.joined(separator: " ")
    }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(words)
                .font(.subheadline)
            Spacer(minLength: 0)
            Button { model.anewSeen() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("Close")
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("lost-anew")
    }
}
