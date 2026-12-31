import BelfryCore
import Combine
import Foundation
import UIKit

// scripts/store-check.sh only (simulator builds): is what one version keeps on the phone still
// there in the other one, both ways? `-store seed`: an account that is not the demo, with channels,
// messages, a draft and a message waiting to go out, on a belfry that never answers. `-store more`:
// says what it found, then adds a draft and a waiting message. `-store say`: only says it.
// The script puts this same file into the older version before it builds it.
//
// The encryption too (the lead, 2026-12-25: the loss nobody could repair): this device's key, a
// chain of my device lists, two people who write to me with keys of their own, an older format's
// secret. Compared as hashes of the values, never printed; the stored messages are opened again.

enum StoreSeed {
    /// Closes the first account as when the belfry ended its session (SPEC 19.113). Set by the app
    /// itself: this file is built into the released version too, which may not have it.
    @MainActor static var close: ((AppModel) -> Void)?

    @MainActor static func schedule(_ model: AppModel) {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-store"), i + 1 < args.count else { return }
        let what = args[i + 1]
        if ["two", "report", "files", "swap", "close", "fourth", "back"].contains(what) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { @MainActor in await places(model, what) } }
            return
        }
        if args.contains("-profile") {
            // everything is loaded now: the script's profiler takes hold here, then the start goes on
            write(["at": Date().timeIntervalSince1970], "started")
            Thread.sleep(forTimeInterval: 3)
        }
        if what != "seed" { watch(model, what, from: Date()) }
        if what == "late" || what == "look" { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            Task { @MainActor in
                if what == "seed" { seed(model) } else { await say(model, "found") }
                if what == "more" { more(model) }
                guard what != "say" else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000) // what it added is written by then
                await say(model, "after")
            }
        }
        #endif
    }

    #if targetEnvironment(simulator)
    // Several accounts on one phone (scripts/places-check.sh; SPEC 19.111). `-store two`: persons 1 and 2
    // with a waiting photo, a private file waiting, one received, an e-mail kept, a recording, a draft and
    // settings each, and person 3 with the same, signed out again by this version. `report`: opens
    // each account and says what it finds, and what lies on the phone; `files`: the same without opening
    // another account. `swap`: signs person 1 out, and person 4 signs in in the freed place.
    // `close`: person 1's session was ended by the belfry; `fourth`: person 4 signs in; `back`: person 1 again.
    @MainActor private static func places(_ model: AppModel, _ what: String) async {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        if what == "two" {
            for n in 1...3 { enter(model, n); await pause(1); await belongings(model, n); await pause(1) }
            model.signOut()
            await pause(1)
            model.switchAccount("")
            await pause(1)
        }
        if what == "close" { close?(model); await pause(1) }
        if what == "fourth" { enter(model, 4); await pause(1) }
        if what == "back" { enter(model, 1, device: "new-device-of-1"); await pause(1) }
        if what == "swap" {
            model.signOut()
            await pause(1)
            enter(model, 4)
            await pause(1)
        }
        var found = [String: Any]()
        for e in model.accounts.accounts where what != "files" || e.slot == Keychain.slot {
            if e.slot != Keychain.slot { model.switchAccount(e.slot) }
            await pause(2.5)
            found[e.slot.isEmpty ? "first" : e.slot] = one(model)
        }
        if what != "files", Keychain.slot != "", model.accounts.entry("") != nil { model.switchAccount(""); await pause(1) }
        model.tab = .town
        await pause(3)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        func under(_ prefix: String) -> [String] {
            ((try? FileManager.default.subpathsOfDirectory(atPath: support.path)) ?? []).filter { p in
                var dir: ObjCBool = false
                return p.hasPrefix(prefix) && FileManager.default.fileExists(atPath: support.appendingPathComponent(p).path, isDirectory: &dir) && !dir.boolValue
            }.sorted()
        }
        let ud = UserDefaults.standard
        var names = [String: Any]()
        for n in 1...4 { names["\(n)"] = ud.stringArray(forKey: "store-names-\(n)") ?? [] }
        write(["accounts": found, "names": names, "files": under("attachments/"), "recordings": under("recordings"), "closed": under("closed/"), "databases": under("belfry-").filter { $0.hasSuffix(".sqlite") },
               "keys": ud.dictionaryRepresentation().keys.filter { $0.hasPrefix("belfry-") || $0.hasPrefix("invited-") }.sorted()], "report")
    }

    @MainActor private static func enter(_ model: AppModel, _ n: Int, device: String? = nil) {
        guard let me = try? LocalSigner(secret: n == 1 ? Demo.meSecret : secret("person-\(n)")) else { return }
        let s = StoredSession(domain: "store-check.invalid", bunkerURL: "bunker://\(relay)?relay=wss://relay.store-check.invalid",
                              clientSecret: secret(device ?? "device-of-\(n)").hex, pubkey: me.pubkey)
        guard model.store(s) else { return }
        var cfg = BelfryConfig.defaults(domain: s.domain)
        cfg.name = "Store check"
        model.open(s, config: cfg)
        let t = Int(Date().timeIntervalSince1970) - 3600
        func ev(_ k: Int, _ pk: String, _ kind: Int, _ tags: [Tag], _ c: String = "") -> NostrEvent {
            NostrEvent(id: String(format: "%064x", 880_000 + n * 100 + k), pubkey: pk, createdAt: t + k, kind: kind, tags: tags, content: c)
        }
        _ = model.engine?.add([ev(1, relay, 39000, [["d", "general"], ["name", "general"]]), ev(2, relay, 39002, [["d", "general"], ["p", me.pubkey], ["p", ben]]),
                               ev(3, relay, 39000, [["d", "garden"], ["name", "Garden"]]), ev(4, relay, 39002, [["d", "garden"], ["p", me.pubkey], ["p", ben]]),
                               ev(5, ben, 9, [["h", "general"]], "Kept by person \(n)")], verify: false)
    }

    private static var attachments: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("attachments") }

    @MainActor private static func belongings(_ model: AppModel, _ n: Int) async {
        var names = [String]()
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).jpegData(withCompressionQuality: 0.9) { c in
            UIColor(hue: CGFloat(n) / 5, saturation: 1, brightness: 1, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        if let a = model.saveAttachment(photo, name: "photo-\(n).jpg", mime: "image/jpeg", width: 40, height: 40) {
            model.post("Waiting photo of person \(n)", in: "general", attachments: [a])
            names.append("attachments/" + a.file)
        }
        let file = Data("A private file of person \(n)".utf8)
        try? await model.dms?.sendFiles([OutgoingFile(data: file, mime: "text/plain", name: "file-\(n).txt")], in: "n:" + Enc.pub(secret("lina")))
        names.append("attachments/dm/" + Crypto.sha256(file).hex)
        // one received and opened, and an e-mail kept: the database speaks of them by their ids
        let got = Data("Received by person \(n)".utf8), mail = Crypto.sha256(Data("An e-mail of person \(n)".utf8)).hex
        for (dir, name, data) in [("dm", Crypto.sha256(got).hex, got), ("mail", mail + ".eml", Data("Subject: \(n)".utf8))] {
            let d = attachments.appendingPathComponent(dir)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? data.write(to: d.appendingPathComponent(name))
            names.append("attachments/\(dir)/\(name)")
        }
        model.engine?.db.set("store-check-kept", [Crypto.sha256(got).hex, mail])
        let rec = attachments.deletingLastPathComponent().appendingPathComponent("recordings")
        try? FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        try? Data("sound \(n)".utf8).write(to: rec.appendingPathComponent("recording-2026-01-0\(n)-1200.caf"))
        Drafts.set("c:garden", "A draft of person \(n)")
        model.keepChannelAddress("garden", "garden-\(n)@store-check.invalid")
        model.setDirectoryCount(10 + n)
        UserDefaults.standard.set(names, forKey: "store-names-\(n)")
    }

    /// The open account as a person finds it.
    @MainActor private static func one(_ model: AppModel) -> [String: Any] {
        func there(_ path: String) -> String { (try? Data(contentsOf: attachments.appendingPathComponent(path))).map { Crypto.sha256($0).hex } ?? "missing" }
        let waiting = (model.engine?.outboxItems() ?? []).filter { $0.kind == 9 }
        let files = (model.dms?.thread("n:" + Enc.pub(secret("lina"))) ?? []).compactMap { $0.file?.ox }
        let kept = model.engine?.db.get("store-check-kept", as: [String].self) ?? []
        return ["waiting": waiting.map(\.content).sorted(), "photos": waiting.flatMap(\.attachments).map { there($0.file) }.sorted(),
                "private": files.map { there("dm/" + $0) }.sorted(), "kept": kept.map { k in [there("dm/" + k), there("mail/" + k + ".eml")].filter { $0 != "missing" }.first ?? "missing" },
                "said": (model.engine?.snapshot() ?? []).map(\.content).filter { $0.hasPrefix("Kept by") }.sorted(),
                "draft": Drafts.get("c:garden") ?? "", "address": model.channelAddresses["garden"] ?? "", "people": model.directoryCount ?? 0]
    }

    // What a person sees before the encryption has started (the lead, 2026-12-25). `-store late`:
    // at its end an encrypted message of Lina's is put on the disk only, so this run never opens
    // it. `-store look`: opens Lina's conversation right after a cold start, touches nothing, and
    // says after how many seconds that message was in it by itself; then leaves the next one.
    private static func lateText(_ n: Int) -> String { "Arrived while closed \(n)" }

    /// Asks the main thread every 10 ms from outside it: [[when, how long]] it did not answer.
    private final class MainBlocks: @unchecked Sendable {
        private let lock = NSLock()
        private var list = [[Double]](), on = true
        init(from start: Date) {
            Thread.detachNewThread { [self] in
                while lock.withLock({ on }) {
                    let asked = Date(), s = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { s.signal() }
                    s.wait()
                    let took = Date().timeIntervalSince(asked)
                    if took >= 0.05 { lock.withLock { list.append([asked.timeIntervalSince(start), took].map { ($0 * 100).rounded() / 100 }) } }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
        }
        func stop() -> [[Double]] { lock.withLock { on = false; return list } }
    }

    /// What of the model changed, and when ("1.65 version"): each one can redraw the screens. Only
    /// what both versions have.
    @MainActor private final class Changes {
        var list = [String](), bag = Set<AnyCancellable>()
        init(_ m: AppModel, from start: Date) {
            func follow<T>(_ name: String, _ p: Published<T>.Publisher) {
                p.dropFirst().sink { [weak self] _ in
                    self?.list.append(String(format: "%.2f ", Date().timeIntervalSince(start)) + name)
                }.store(in: &bag)
            }
            follow("phase", m.$phase); follow("version", m.$version); follow("sealed", m.$sealed); follow("config", m.$config)
            follow("roles", m.$roles); follow("membership", m.$membership); follow("belfryRequests", m.$belfryRequests)
            follow("agentRequests", m.$agentRequests); follow("cohostInvites", m.$cohostInvites); follow("directoryCount", m.$directoryCount)
            follow("kinds", m.$kinds); follow("groupsKey", m.$groupsKey); follow("groupsAbsent", m.$groupsAbsent)
            follow("mySessions", m.$mySessions); follow("pushState", m.$pushState); follow("myPins", m.$myPins)
            follow("receiptSettings", m.$receiptSettings); follow("tab", m.$tab); follow("messageAuthor", m.$messageAuthor)
            follow("mailSwitch", m.$mailSwitch); follow("outsideProfiles", m.$outsideProfiles)
            m.objectWillChange.sink { [weak self] _ in self?.all += 1 }.store(in: &bag)
        }
        var all = 0
    }

    /// Every start but the first: how long until the encryption runs (from the app's first line).
    @MainActor private static func watch(_ model: AppModel, _ what: String, from start: Date) {
        let n = UserDefaults.standard.integer(forKey: "store-late")
        let lina = Enc.pub(secret("lina"))
        let blocks = MainBlocks(from: start), changes = Changes(model, from: start)
        Task { @MainActor in
            var out: [String: Any] = ["what": what], locked = 0, asked: Date?
            func since() -> Double { (Date().timeIntervalSince(start) * 100).rounded() / 100 }
            while since() < 25 {
                if out["engine_after"] == nil, model.engine != nil { out["engine_after"] = since() }
                if out["ready_after"] == nil, model.phase == .ready { out["ready_after"] = since() }
                if out["encryption_after"] == nil, model.encEngine != nil { out["encryption_after"] = since() }
                if what == "look" {
                    // set once more when the screen was not there yet to take it
                    if model.phase == .ready, since() > 0.5, asked == nil || (model.messageAuthor != nil && Date().timeIntervalSince(asked!) > 1) {
                        model.messageAuthor = nil
                        await Task.yield()
                        model.messageAuthor = lina
                        asked = Date()
                    }
                    locked = max(locked, model.dms?.lockedWraps ?? 0)
                    let texts = (model.dms?.thread("n:" + lina) ?? []).map(\.text)
                    if out["first_look_without_it"] == nil, model.dms != nil { out["first_look_without_it"] = !texts.contains(lateText(n)) }
                    if texts.contains(lateText(n)) { out["shown_after"] = since(); break }
                } else if out["encryption_after"] != nil { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            // when the main thread did not answer, and for how long (0.05 s and more)
            out["main_blocked"] = blocks.stop()
            out["changes"] = changes.list
            out["changes_in_all"] = changes.all
            out["expected"] = lateText(n)
            out["marked_unreadable"] = locked
            write(out, "time")
            guard what == "late" || what == "look" else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let next = made(model, from: "lina", lateText(n + 1), at: Int(Date().timeIntervalSince1970))
            guard !next.isEmpty, model.engine?.db.add(next).count == next.count else { return }
            UserDefaults.standard.set(n + 1, forKey: "store-late")
            write(["left": lateText(n + 1)], "left")
        }
    }

    private static func write(_ out: [String: Any], _ suffix: String) {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("store-\(suffix).json")
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]).write(to: u)
    }

    private static let relay = String(repeating: "f", count: 64), ben = String(repeating: "b", count: 64)
    private static func secret(_ name: String) -> Data { Crypto.sha256(Data(("belfry-store-check:" + name).utf8)) }

    /// ACCOUNT's device list number N, as the belfry signs it.
    private static func deviceList(_ account: String, _ n: Int, _ devices: [String], prev: String? = nil, at: Int) -> NostrEvent {
        let tags: [Tag] = [["p", account], ["n", "\(n)"]] + (prev.map { [["prev", $0]] } ?? []) + devices.sorted().map { ["device", $0] }
        return try! Enc.signWith(secret("belfry"), kind: Enc.list, createdAt: at, tags: tags, content: "")
    }

    /// WHO writes TEXT to me with a new key of the conversation: its envelope and my copy.
    @MainActor private static func write(_ model: AppModel, from who: String, _ text: String, at: Int) {
        _ = model.engine?.add(made(model, from: who, text, at: at))
        model.encNews()
    }

    @MainActor private static func made(_ model: AppModel, from who: String, _ text: String, at: Int) -> [NostrEvent] {
        guard let e = model.engine else { return [] }
        let account = Enc.pub(secret(who)), device = secret(who + "-device"), me = e.me
        func current(_ a: String) -> Enc.Chain? { Enc.chainOf(e.snapshot().filter { $0.kind == Enc.list }, belfry: Enc.pub(secret("belfry")), account: a) }
        guard let mine = current(me), let theirs = current(account) else { return [] }
        let key = Enc.newKey()
        let made = Enc.keyRumor(maker: Enc.pub(device), k: key.k, people: [(account, theirs.current.id), (me, mine.current.id)], at: at)
        let rumor = NostrEvent(pubkey: account, createdAt: at, kind: 14, tags: [["p", me]], content: text)
        let envelopes = (try? Enc.peopleEnvelopes(maker: device, rumor: made, people: [(me, mine.current.devices)])) ?? []
        let copies = (try? Enc.peopleMessage(device: device, rumor: rumor, K: key.K, people: [me], me: account)) ?? []
        return envelopes + copies
    }

    @MainActor private static func seed(_ model: AppModel) {
        guard let signer = try? LocalSigner(secret: Demo.meSecret) else { return }
        let device = secret("my-device")
        let s = StoredSession(domain: "store-check.invalid", bunkerURL: "bunker://\(relay)?relay=wss://relay.store-check.invalid",
                              clientSecret: device.hex, pubkey: signer.pubkey)
        // as a sign-in does: into the list of accounts too, which is where a start looks (without it
        // no version found the account again, run 51711924977)
        guard model.store(s) else { return }
        // a secret of the older format, in its own Keychain item
        OwnedKeyStore(raw: KeychainSecret(slot: Keychain.slot), owner: { signer.pubkey }).save(KeyChain(keys: [Enc.pub(secret("older-format")): secret("older-format").hex]))
        var cfg = BelfryConfig.defaults(domain: s.domain)
        cfg.name = "Store check"
        cfg.belfryKey = Enc.pub(secret("belfry"))
        cfg.encryptedFormat = 3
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
        // my chain: another device first, then this one too; Lina's and Ben's
        let l1 = deviceList(signer.pubkey, 1, [Enc.pub(secret("my-other-device"))], at: t - 100)
        let l2 = deviceList(signer.pubkey, 2, [Enc.pub(secret("my-other-device")), Enc.pub(device)], prev: l1.id, at: t - 90)
        let theirs = ["lina", "ben"].map { deviceList(Enc.pub(secret($0)), 1, [Enc.pub(secret($0 + "-device"))], at: t - 80) }
        _ = model.engine?.add([l1, l2] + theirs)
        write(model, from: "lina", "Encrypted by Lina for the first version", at: t + 10)
        write(model, from: "ben", "Encrypted by Ben for the first version", at: t + 20)
    }

    @MainActor private static func more(_ model: AppModel) {
        Drafts.set("c:general", "A draft from the second version")
        model.post("Waiting since the second version", in: "garden")
        // a key that only the second version has taken in
        write(model, from: "lina", "Encrypted by Lina for the second version", at: Int(Date().timeIntervalSince1970) - 60)
    }

    private static func hash<T: Encodable>(_ v: T?) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let v, let d = try? e.encode(v) else { return "nothing" }
        return Crypto.sha256(d).hex
    }

    /// What this version finds, as JSON beside the store: secrets only as hashes.
    @MainActor private static func say(_ model: AppModel, _ suffix: String) async {
        let e = model.engine, me = e?.me ?? ""
        let keys = (e?.db.get("enc-keys", as: [EncEngine.KeyRec].self) ?? []).sorted { $0.held.K < $1.held.K }
        // every stored encrypted message opened again with the keys this version loaded
        // (the encryption starts a moment after the app: asked too early nothing opens, in either
        // version, run 51720300351; up to 12 seconds, then what did not open is lost and the check fails)
        let sealed = (e?.snapshot() ?? []).filter { $0.kind == Enc.msg && $0.hasTag("p", me) }
        var opened = [String]()
        for _ in 0..<24 {
            opened = []
            for m in sealed {
                if case .rumor(let r, _, _)? = await model.encEngine?.open(m) { opened.append(r.content) }
            }
            if opened.count == sealed.count { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let lists = (e?.snapshot() ?? []).filter { $0.kind == Enc.list }.map { $0.id + $0.sig }.sorted()
        let v1 = OwnedKeyStore(raw: KeychainSecret(slot: Keychain.slot), owner: { me }).load().keys
        let out: [String: Any] = [
            "signed_in": model.phase == .ready, "domain": model.config.domain, "belfry": model.config.name,
            "messages": model.derive.messages("general").count + model.derive.messages("garden").count,
            "waiting": (e?.outboxItems() ?? []).filter { $0.kind == 9 && $0.status == .queued }.map(\.content).sorted(),
            "drafts": [Drafts.get("c:garden") ?? "", Drafts.get("c:general") ?? ""].filter { !$0.isEmpty },
            "device_key": hash(Keychain.load()?.clientSecret),
            "older_keys": v1.count, "older_keys_hash": hash(v1),
            "conversation_keys": keys.count, "conversation_keys_hash": hash(keys),
            "conversations_hash": hash(e?.db.get("enc-convs", as: [String: Int].self)), "first_list": e?.db.get("enc-first-n", as: Int.self) ?? 0,
            "device_lists": lists.count, "device_lists_hash": hash(lists),
            "opened": opened.sorted(),
            "read": (model.dms?.threads() ?? []).flatMap { model.dms?.thread($0.conv) ?? [] }.map(\.text).filter { $0.hasPrefix("Encrypted by") }.sorted(),
        ]
        write(out, suffix)
    }
    #endif
}
