import ActivityKit
import BelfryCore
import Foundation
import UIKit
import UserNotifications

// What an account leaves on the phone (SPEC 19.111; the lead, 2026-12-26, after the web's fault: two
// people on one browser shared stored data). A place (slot) given to another account starts empty,
// and every way of signing out takes everything of the account with it.

extension AppModel {
    /// Everything kept under SLOT but its session: settings, drafts, keys, database, files. STRAYS: files
    /// no other account's database speaks of go too (what was sent long ago; no account may be open).
    static func emptyPlace(_ slot: String, strays: Bool = false) {
        removeFiles(of: slot, strays: strays)
        let ud = UserDefaults.standard
        for k in ud.dictionaryRepresentation().keys where AccountPlace.slot(ofKey: k) == slot { ud.removeObject(forKey: k) }
        PushKeyStore.clear(group: Bundle.main.object(forInfoDictionaryKey: "BelfryKeychainGroup") as? String, slot: slot)
        KeychainSecret(slot: slot).delete()
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: supportDir.path)) ?? [] where AccountPlace.slot(ofFile: f) == slot {
            try? fm.removeItem(at: supportDir.appendingPathComponent(f))
        }
        try? fm.removeItem(at: Recorder.path(slot))
        // earlier versions' recordings, of all accounts together: nothing says whose each one is, so they
        // go only with the last account
        // (one signed out elsewhere counts: what is on this phone is kept for it)
        if !(loadAccounts()?.accounts ?? []).contains(where: { $0.slot != slot }), !hasClosed { try? fm.removeItem(at: Recorder.shared) }
    }

    /// What is in no place: notifications and Lock Screen cards of SLOT, copies of opened files,
    /// kept pictures (they carry no account's name, so all go), what was seen on this phone.
    static func forgetTraces(_ slot: String, last: Bool) {
        forgetNotices(slot, last: last)
        removeCopies()
        ImageCache.shared.empty()
        URLCache.shared.removeAllCachedResponses()
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("link-previews", isDirectory: true))
        for k in AccountPlace.shared { UserDefaults.standard.removeObject(forKey: k) }
        SeenLong.empty()
        MailFaces.empty()
    }

    /// The notifications and Lock Screen cards of SLOT's account.
    static func forgetNotices(_ slot: String, last: Bool) {
        let center = UNUserNotificationCenter.current()
        if last { center.removeAllDeliveredNotifications() } else {
            center.getDeliveredNotifications { list in
                let ids = list.filter { $0.request.content.userInfo["account"] as? String == slot }.map(\.request.identifier)
                if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
            }
        }
        for a in ActivityKit.Activity<EventLiveAttributes>.activities where last || a.attributes.account == slot {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// The copies made to open a file in the viewer.
    static func removeCopies() {
        let fm = FileManager.default, tmp = fm.temporaryDirectory
        for f in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where f.hasPrefix("dm-open-") || f.hasPrefix("mail-open-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(f))
        }
    }

    /// The names in the folder all accounts share, with the folder each lies in.
    private static func allFiles() -> [(dir: URL, name: String)] {
        ["", "dm", "mail"].flatMap { sub -> [(dir: URL, name: String)] in
            let dir = sub.isEmpty ? attachmentsDir : attachmentsDir.appendingPathComponent(sub, isDirectory: true)
            return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { !(sub.isEmpty && ["dm", "mail"].contains($0)) }.map { (dir, $0) }
        }
    }
    /// What the database of the account in SLOT speaks of; nil: it can't be read now.
    private static func mentions(_ slot: String) -> Set<String>? {
        guard let s = Keychain.load(slot: slot) else { return nil }
        let file = dbURL(s.domain, slot: slot).path
        guard FileManager.default.fileExists(atPath: file) else { return [] }
        return (try? Database(path: file))?.fileMentions()
    }
    /// The files of the account in SLOT, before its database goes. Never one another account speaks of;
    /// while another one can't be read, only those SLOT's own database names.
    private static func removeFiles(of slot: String, strays: Bool) {
        var mine = Set<String>()
        for f in (try? FileManager.default.contentsOfDirectory(atPath: supportDir.path)) ?? [] where AccountPlace.slot(ofFile: f) == slot && f.hasSuffix(".sqlite") {
            mine.formUnion((try? Database(path: supportDir.appendingPathComponent(f).path))?.fileMentions() ?? [])
        }
        let others = (loadAccounts()?.accounts ?? []).filter { $0.slot != slot }.map { mentions($0.slot) }
        let known = others.compactMap { $0 }, all = strays && known.count == others.count
        for f in allFiles() where !AccountPlace.strays([f.name], mentions: known).isEmpty && (all || AccountPlace.speaks(mine, of: f.name)) {
            try? FileManager.default.removeItem(at: f.dir.appendingPathComponent(f.name))
        }
    }

    // ---- once, at the first start of this version -------------------------------------------------

    private static let tidiedKey = "belfry-places-tidied"

    /// How many recordings signing out of SLOT deletes.
    private func recordingsLost(_ slot: String) -> Int {
        Recorder.waiting(Recorder.path(slot)) + (accounts.accounts.contains { $0.slot != slot } ? 0 : Recorder.waiting(Recorder.shared))
    }

    /// Earlier versions left the files and settings of accounts that signed out. What no account on the
    /// list speaks of goes. Only when every one of them can be read here; else at the next start.
    /// Nothing is moved: an older version finds everything where it was.
    func tidyPlaces() {
        let ud = UserDefaults.standard, fm = FileManager.default
        guard !ud.bool(forKey: AppModel.tidiedKey), UIApplication.shared.isProtectedDataAvailable else { return }
        var mentions = [Set<String>]()
        for e in accounts.accounts {
            guard let m = AppModel.mentions(e.slot) else { return }
            mentions.append(m)
        }
        let slots = Set(accounts.accounts.map(\.slot))
        for f in AppModel.allFiles() where !AccountPlace.strays([f.name], mentions: mentions).isEmpty {
            try? fm.removeItem(at: f.dir.appendingPathComponent(f.name))
        }
        // settings that were the phone's and are an account's now
        for slot in slots where !slot.isEmpty {
            for base in ["cohost-ignored", "messages-filter", "belfry-pins-hidden"] {
                let k = AccountList.defaultsKey(base, slot: slot)
                if ud.object(forKey: k) == nil, let v = ud.object(forKey: base) { ud.set(v, forKey: k) }
            }
        }
        // what accounts no longer on this phone left
        let gone = Set([""] + (2..<max(2, accounts.nextSlot)).map { "a\($0)" }).subtracting(slots)
        for slot in gone {
            AppModel.emptyPlace(slot)
            Keychain.clear(slot: slot)
        }
        AppModel.removeCopies()
        ud.set(true, forKey: AppModel.tidiedKey)
    }

    // ---- before signing out ----------------------------------------------------------------------

    /// What signing out would delete that is nowhere else; nil: nothing.
    var lostBySigningOut: String? {
        guard !isDemo else { return nil }
        var ids = (engine?.outboxItems() ?? []).unsentIds
        if let dms {
            for t in dms.threads() { for m in dms.thread(t.conv) where m.mine && (m.pending == true || m.failed != nil) { ids.insert(m.rid) } }
        }
        return AccountPlace.lost(unsent: ids.count, recordings: recordingsLost(Keychain.slot))
    }

    // ---- a private message that did not go ---------------------------------------------------------

    /// Whose field a text belongs to: taken when the send starts.
    struct FieldOwner { let slot: String, me: String }
    var fieldOwner: FieldOwner { FieldOwner(slot: Keychain.slot, me: me) }

    /// The text of a send that failed, back in the field it came from: that account's and that
    /// conversation's. When another account is open by now it waits there as a draft.
    func putBack(_ text: String, _ key: String, _ owner: FieldOwner) {
        guard !text.isEmpty else { return }
        let open = owner.slot == Keychain.slot && owner.me == me
        guard open || accounts.entry(owner.slot).map({ ($0.pubkey ?? owner.me) == owner.me }) == true else { return }
        let whole = AccountPlace.putBack(text, into: Drafts.get(key, slot: owner.slot))
        Drafts.set(key, whole, slot: owner.slot)
        if open { composerRestore[key] = whole }
    }
}
