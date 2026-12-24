import BelfryCore
import PassKit
import SwiftUI

// A ticket in Apple Wallet (EV-111 to EV-117; boards wallet/ticket-iphone, -dark, -none; the server's
// docs/wallet.md). The belfry makes and signs the pass; this app only fetches the file and hands it
// to the system's own sheet. The address holds the ticket's SECRET code: it is never shown, logged,
// put in Diagnostics or in an error, and the file is fetched outside every cache.

enum WalletPass {
    /// This device has Wallet and may add passes.
    static var available: Bool { PKPassLibrary.isPassLibraryAvailable() && PKAddPassesViewController.canAddPasses() }

    enum Failure: Error { case offline, gone, later, unreadable }

    /// Fixed words only.
    static func words(_ f: Failure) -> String {
        switch f {
        case .offline: return "Adding to Wallet needs a connection. The QR code above works without one."
        case .gone: return "This ticket can’t be added to Wallet any more."
        case .later: return "Wallet isn’t answering right now. Try again in a moment."
        case .unreadable: return "This ticket can’t be added to Wallet."
        }
    }

    /// The signed pass at URL. No cookies, no cache, nothing kept.
    static func fetch(_ url: URL) async throws -> PKPass {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.apple.pkpass", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { throw Failure.offline }
        switch http.statusCode {
        case 200: break
        case 404, 410: throw Failure.gone
        default: throw Failure.later
        }
        // the system checks the signature; anything that is not a pass stops here
        guard data.count <= 5_000_000, let pass = try? PKPass(data: data) else { throw Failure.unreadable }
        return pass
    }
}

/// Under the ticket's QR code: the system's own button, and one line when it did not work.
struct AddToWallet: View {
    @Environment(\.colorScheme) private var scheme
    let url: URL
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 8) {
            WalletButton(outline: scheme == .dark) { add() }
                .id(scheme) // its style is set once, when it is made
                .fixedSize()
                .opacity(busy ? 0.5 : 1)
                .allowsHitTesting(!busy)
                .overlay { if busy { ProgressView() } }
                .accessibilityIdentifier("ticket-wallet")
            if let error {
                Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ticket-wallet-error")
            }
        }
    }

    private func add() {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let pass = try await WalletPass.fetch(url)
                guard let sheet = PKAddPassesViewController(pass: pass), let top = topController() else { throw WalletPass.Failure.unreadable }
                top.present(sheet, animated: true)
            } catch {
                self.error = WalletPass.words(error as? WalletPass.Failure ?? .later)
            }
        }
    }
}

/// Apple's button, as Apple draws it (its guidelines allow no other), in the phone's language.
private struct WalletButton: UIViewRepresentable {
    let outline: Bool
    let tap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> PKAddPassButton {
        let b = PKAddPassButton(addPassButtonStyle: outline ? .blackOutline : .black)
        b.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        return b
    }
    func updateUIView(_ b: PKAddPassButton, context: Context) { context.coordinator.tap = tap }

    final class Coordinator: NSObject {
        var tap: () -> Void = {}
        @objc func tapped() { tap() }
    }
}
