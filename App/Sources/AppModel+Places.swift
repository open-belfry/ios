import ActivityKit
import BelfryCore
import Foundation
import UIKit
import UserNotifications

// What an account leaves on the phone (SPEC 19.111; the lead, 2026-12-26, after the web's fault: two
// people on one browser shared stored data). A place (slot) given to another account starts empty,
// and every way of signing out takes everything of the account with it.

extension AppModel {
    /// Everything kept under SLOT but its session: settings, drafts, keys, database, files.
    static func emptyPlace(_ slot: String) {
        let ud = UserDefaults.standard
        for k in ud.dictionaryRepresentation().keys where AccountPlace.slot(ofKey: k) == slot { ud.removeObject(forKey: k) }
        PushKeyStore.clear(group: Bundle.main.object(forInfoDictionaryKey: "BelfryKeychainGroup") as? String, slot: slot)
        KeychainSecret(slot: slot).delete()
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(atPath: supportDir.path)) ?? [] where AccountPlace.slot(ofFile: f) == slot {
            try? fm.removeItem(at: supportDir.appendingPathComponent(f))
        }
        try? fm.removeItem(at: attachmentsPath(slot))
        try? fm.removeItem(at: Recorder.path(slot))
    }

    /// What is in no place: notifications and Lock Screen cards of SLOT, copies of opened files,
    /// kept pictures (they carry no account's name, so all go), what was seen on this phone.
    static func forgetTraces(_ slot: String, last: Bool) {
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
        removeCopies()
        ImageCache.shared.empty()
        URLCache.shared.removeAllCachedResponses()
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: caches.appendingPathComponent("link-previews", isDirectory: true))
        for k in AccountPlace.shared { UserDefaults.standard.removeObject(forKey: k) }
        SeenLong.empty()
        MailFace.empty()
    }

    /// The copies made to open a file in the viewer.
    static func removeCopies() {
        let fm = FileManager.default, tmp = fm.temporaryDirectory
        for f in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where f.hasPrefix("dm-open-") || f.hasPrefix("mail-open-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(f))
        }
    }

    static func attachmentsPath(_ slot: String) -> URL { supportDir.appendingPathComponent(AccountPlace.folder("attachments", slot: slot), isDirectory: true) }

    // ---- once, at the first start of this version -------------------------------------------------

    private static let tidiedKey = "belfry-places-tidied"

    /// Earlier versions kept every account's files in one folder and left things of accounts that
    /// signed out. Each account gets the files its own database speaks of; the rest goes. Only when
    /// every account on the list can be read here; else at the next start.
    func tidyPlaces() {
        let ud = UserDefaults.standard, fm = FileManager.default
        guard !ud.bool(forKey: AppModel.tidiedKey), UIApplication.shared.isProtectedDataAvailable else { return }
        var mentions = [String: Set<String>]()
        for e in accounts.accounts {
            guard let s = Keychain.load(slot: e.slot) else { return }
            let file = AppModel.dbURL(s.domain, slot: e.slot).path
            if fm.fileExists(atPath: file) {
                guard let db = try? Database(path: file) else { return }
                mentions[e.slot] = db.fileMentions()
            } else { mentions[e.slot] = [] }
        }
        let slots = Set(accounts.accounts.map(\.slot))
        // the shared folder, sorted: linked into each account's own, then out of the first one's
        let old = AppModel.attachmentsPath("")
        for sub in ["", "dm", "mail"] {
            let from = sub.isEmpty ? old : old.appendingPathComponent(sub, isDirectory: true)
            let names = ((try? fm.contentsOfDirectory(atPath: from.path)) ?? []).filter { !(sub.isEmpty && ["dm", "mail"].contains($0)) }
            let sorted = AccountPlace.sort(names, mentions: mentions)
            for (slot, mine) in sorted where !slot.isEmpty && !mine.isEmpty {
                let to = sub.isEmpty ? AppModel.attachmentsPath(slot) : AppModel.attachmentsPath(slot).appendingPathComponent(sub, isDirectory: true)
                try? fm.createDirectory(at: to, withIntermediateDirectories: true)
                for n in mine {
                    let there = to.appendingPathComponent(n)
                    if fm.fileExists(atPath: there.path) { continue }
                    do { try fm.linkItem(at: from.appendingPathComponent(n), to: there) } catch {
                        // nothing is taken from the old folder before everybody has theirs
                        guard (try? fm.copyItem(at: from.appendingPathComponent(n), to: there)) != nil else { return }
                    }
                }
            }
            let first = Set(sorted[""] ?? [])
            for n in names where !first.contains(n) { try? fm.removeItem(at: from.appendingPathComponent(n)) }
        }
        // settings that were the phone's and are an account's now
        for slot in slots where !slot.isEmpty {
            for base in ["cohost-ignored", "messages-filter", "belfry-pins-hidden"] {
                let k = AccountList.defaultsKey(base, slot: slot)
                if ud.object(forKey: k) == nil, let v = ud.object(forKey: base) { ud.set(v, forKey: k) }
            }
        }
        // what accounts no longer on this phone left; recordings with no account to go to stay with the first
        let gone = Set([""] + (2..<max(2, accounts.nextSlot)).map { "a\($0)" }).subtracting(slots)
        for slot in gone {
            if slot.isEmpty, let first = accounts.accounts.first, fm.fileExists(atPath: Recorder.path("").path), !fm.fileExists(atPath: Recorder.path(first.slot).path) {
                try? fm.moveItem(at: Recorder.path(""), to: Recorder.path(first.slot))
            }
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
        return AccountPlace.lost(unsent: ids.count, recordings: Recorder.waiting(Keychain.slot))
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
