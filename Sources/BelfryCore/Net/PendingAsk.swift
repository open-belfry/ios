import Foundation

// "Your request is pending" (SPEC 19.115): asked every few seconds while it is on screen, and at once
// when the app comes back, until an answer leads on.

@MainActor public final class PendingAsk {
    /// Questions on their way. The app coming back asks beside one that may hang on a dead connection.
    private var out = 0
    private var over = false

    public init() {}

    /// One question. Nil: its answer decides nothing.
    public func once(_ ask: @MainActor () async -> WayInAnswer) async -> WayInAnswer? {
        out += 1
        let a = await ask()
        out -= 1
        switch a.screen {
        case .signedIn:
            guard !over else { return nil }
            over = true
            return a
        // "handed out already" may speak of the session another question is still bringing: asked again
        case .logIn where out > 0: return nil
        // no answer, or one that says nothing: asked again
        case .stay, .older: return nil
        default: return over ? nil : a
        }
    }

    /// Asks until TAKE says it is over or the task is cancelled. No answer (no connection, a question
    /// that hangs: `NetWords.callLimit`) is asked again like any other.
    public func run(every seconds: TimeInterval = 5, _ ask: @MainActor () async -> WayInAnswer, take: @MainActor (WayInAnswer) -> Bool) async {
        while !Task.isCancelled, !over {
            if let a = await once(ask), !take(a) { return }
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    }
}

extension WayIn {
    /// One call of the way in, signed by KEY, as the screen to show next. KEYTAKEN: the belfry said the
    /// key is linked to another account.
    public static func ask(_ call: Call, _ c: BelfryConfig, key: Signer, _ body: [String: Any], session: URLSession = .shared) async -> (answer: WayInAnswer, keyTaken: Bool) {
        do {
            let a = try await BelfryAPI(config: c, signer: key, session: session).signed(c.apiBase + "/" + call.rawValue, method: "POST", json: body)
            return (answer(call, status: a.status, body: a.body, domain: c.domain), a.error == "key_taken")
        } catch let e as ApiError where e.code == "network" {
            return (WayInAnswer(.stay, message: words["network"]), false)
        } catch { return (WayInAnswer(.stay, message: words["other"]), false) }
    }
}
