import BelfryCore
import Foundation

// scripts/store-check.sh only (simulator builds): is what one version keeps on the phone still
// there in the other one, both ways? `-store seed`: an account that is not the demo, with channels,
// messages, a draft and a message waiting to go out, on a belfry that never answers. `-store more`:
// says what it found, then adds a draft and a waiting message. `-store say`: only says it.
// The script puts this same file into the older version before it builds it.

enum StoreSeed {
    @MainActor static func schedule(_ model: AppModel) {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-store"), i + 1 < args.count else { return }
        let what = args[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if what == "seed" { seed(model) } else { say(model) }
            if what == "more" { more(model) }
            // what it added is written by then
            if what != "say" { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { say(model, "after") } }
        }
        #endif
    }

    #if targetEnvironment(simulator)
    private static let relay = String(repeating: "f", count: 64), ben = String(repeating: "b", count: 64)

    @MainActor private static func seed(_ model: AppModel) {
        guard let signer = try? LocalSigner(secret: Demo.meSecret) else { return }
        let s = StoredSession(domain: "store-check.invalid", bunkerURL: "bunker://\(relay)?relay=wss://relay.store-check.invalid",
                              clientSecret: Demo.meSecret.hex, pubkey: signer.pubkey)
        Keychain.save(s)
        var cfg = BelfryConfig.defaults(domain: s.domain)
        cfg.name = "Store check"
        model.open(s, config: cfg)
        let t = Int(Date().timeIntervalSince1970) - 3600
        var n = 0
        func ev(_ pk: String, _ kind: Int, _ at: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            n += 1
            return NostrEvent(id: String(format: "%064x", 770_000 + n), pubkey: pk, createdAt: at, kind: kind, tags: tags, content: c)
        }
        var list = [NostrEvent]()
        for (id, name) in [("general", "general"), ("garden", "Garden")] {
            list.append(ev(relay, 39000, t, [["d", id], ["name", name]]))
            list.append(ev(relay, 39002, t, [["d", id], ["p", signer.pubkey], ["p", ben]]))
        }
        for i in 0..<20 { list.append(ev(ben, 9, t + i * 60, [["h", i % 2 == 0 ? "general" : "garden"]], "Kept message \(i)")) }
        _ = model.engine?.add(list, verify: false)
        Drafts.set("c:garden", "A draft from the first version")
        model.post("Waiting since the first version", in: "general")
    }

    @MainActor private static func more(_ model: AppModel) {
        Drafts.set("c:general", "A draft from the second version")
        model.post("Waiting since the second version", in: "garden")
    }

    /// What this version finds, as JSON beside the store.
    @MainActor private static func say(_ model: AppModel, _ suffix: String = "found") {
        let out: [String: Any] = [
            "signed_in": model.phase == .ready, "domain": model.config.domain, "belfry": model.config.name,
            "messages": model.derive.messages("general").count + model.derive.messages("garden").count,
            "waiting": (model.engine?.outboxItems() ?? []).filter { $0.kind == 9 && $0.status == .queued }.map(\.content).sorted(),
            "drafts": [Drafts.get("c:garden") ?? "", Drafts.get("c:general") ?? ""].filter { !$0.isEmpty },
        ]
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("store-\(suffix).json")
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]).write(to: u)
    }
    #endif
}
