import BelfryCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// The composer: @ picker (marks people who can't read the channel, with Invite / Add as a guest
// above the field), # picker for channel references (SPEC 19.14), then a paper clip and ONE button:
// the microphone while there is nothing to send, Send (which can't fire twice) as soon as there is
// (UI-138). What else can be added (a to-do, an event…)
// is behind "Add…" in the menu under the bar (`AddHere`), which asks this composer.

struct Composer: View {
    @EnvironmentObject var model: AppModel
    var group: String = ""
    var placeholder = "Message"
    var canAnnounce = false
    var compact = false
    var autoFocus = false
    var threadMode = false
    var topic: String?
    /// Changes when something asks for the box (Reply in a thread's menu).
    var focusTrigger = 0
    /// Where unsent text is kept on this phone (per channel, per thread; web f845d47).
    var draftKey: String?
    /// The thread this composer answers in (typing indicators, SPEC 19.66); nil: the conversation.
    var typingRoot: String? = nil
    /// A mode's colour (an e-mail thread: blue for an e-mail, yellow for the team): the field's
    /// border and the Send button; ON TINT = the arrow on it.
    var tint: Color? = nil
    var onTint: Color = .white
    /// A reading guest in a topic reached by a printed card (docs/cards.md §3): text and photos
    /// only: no pickers, no files, nothing said about typing.
    var plain = false
    /// Says "writing…" to the place (SPEC 19.66); off where no reader shows it (a to-do).
    var typing = true
    // The one composer (UI-84, 2026-12-14): every place a person writes uses this view; a place
    // switches an ability off only where its wire can't carry it.
    /// Files, photos, audio (the paper clip, the microphone and pasted pictures). Off: outside Nostr, e-mail.
    var files = true
    /// The microphone (off on a to-do comment until all three apps add it: the lead, 2026-12-14).
    var audio = true
    /// @ people and # channels as they are typed. Off: outside Nostr, e-mail.
    var mentions = true
    var channels = true
    /// Who @ offers (a conversation's people); nil: everyone known here.
    var mentionable: [String]? = nil
    /// The place's own paper clip (a conversation's encrypted files): in place of the channel's.
    var attach: AnyView? = nil
    /// The place's own recorder; nil: the channel's, where audio goes.
    var record: (() -> Void)? = nil
    /// The link preview of what is typed: the channel's, encrypted for a conversation, or none.
    var preview: ComposerPreview = .channel
    /// Where "writing…" goes when this is not a channel (a conversation: Typing.place(conv:)).
    var typingPlace: String? = nil
    /// The field's accessibility identifier.
    var fieldId: String? = nil
    /// What is written is a to-do's title (CH-111, boards todo-column/add-count, add-too-long): it
    /// needs words, "268 of 300" shows from 250, and over 300 Send is off (nothing is ever cut).
    var todoTitle = false
    /// Lines of the place's own over the field (a refusal, a new e-mail's subject).
    var above: AnyView? = nil
    let onSend: (String, [Attachment], Bool) -> Void
    @State private var text = ""
    @State private var picked = [(name: String, pubkey: String)]()
    @State private var refs = [(label: String, ref: String)]()
    @State private var photos = [PhotosPickerItem]()
    @State private var attachments = [Attachment]()
    @State private var thumbs = [String: UIImage]()
    @State private var announce = false
    @State private var restoring = false
    @State private var sending = false
    /// The link whose preview was closed with ✕ (sent with ["preview","none"]).
    @State private var previewOff: String?
    @State private var sent = 0
    @State private var photoPicker = false
    @State private var create: CreateKind?
    @State private var onScreen = false
    @State private var makeEvent = false
    @State private var recording = false
    @State private var meeting = false
    /// A drop box link for this channel (its Files screen lists the links; "Add…" makes one).
    @State private var dropLink = false
    @State private var filePicker = false
    @State private var notes = [String: String]()
    /// The field has the keyboard (the field is a UITextView: `MessageField`).
    @State private var focused = false
    /// The field at rest (UI-100: 56 pt), and the marks inside it (clip, microphone, send): grow with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var b: CGFloat = 36
    /// PRIV-54: the ⓘ of the "Public on …" line was tapped.
    @State private var publicInfo = false
    /// The text's inset beside the marks while they share the row.
    private var side: CGFloat { b * CGFloat(marks) + 18 }
    /// Photos only: somebody reading as a guest, or a guest in a thread.
    private var photosOnly: Bool { plain || model.derive.amGuest }
    /// Something can be attached here: the clip stands before the button.
    private var attaches: Bool { attach != nil || files && !(compact && !threadMode) }
    private var marks: Int { attaches ? 2 : 1 }
    /// A voice message can be sent here: the button is the microphone while there is nothing to send.
    private var voice: Bool { record != nil || attach == nil && attaches && !photosOnly && audio }
    /// A message, not a to-do's words: its button is never off (UI-138).
    private var isMessage: Bool { !todoTitle && (audio || record != nil) }
    /// PRIV-54: where this place is public on the website (a message's composer in a published
    /// channel, its threads and replies, and a to-do's comment there: "thread, reply, comment",
    /// the lead 23 Dec; not a new to-do's title or an e-mail's).
    private var publicAddress: String? {
        guard tint == nil, !todoTitle, typing || fieldId == "todo-comment", !group.isEmpty else { return nil }
        // screenshots: a long address, cut with … before the ⓘ
        if model.launch.screen == "publiclong" { return "riverside-commons-neighbourhood.belfry.sh/repair-cafe-and-tool-library" }
        return ChannelView.publicAddress(model, model.group(group))
    }

    /// Pictures and files inside the field, above the text, each with ✕.
    private var attached: some View {
        FlowRow(spacing: 8) {
            ForEach(attachments, id: \.file) { a in
                SwiftUI.Group {
                    if let thumb = thumbs[a.file] {
                        Image(uiImage: thumb).resizable().scaledToFill()
                            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: a.mime.hasPrefix("image/") ? "photo" : "doc").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.name).font(.footnote.weight(.medium)).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(a.size), countStyle: .file)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10).frame(height: 56).frame(maxWidth: 200)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button {
                        attachments.removeAll { $0.file == a.file }
                        thumbs[a.file] = nil
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(uiColor: .systemBackground))
                            .frame(width: 20, height: 20).background(Color.primary, in: Circle())
                            .padding(8).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: 14, y: -14)
                    .accessibilityLabel("Remove \(a.name)")
                }
            }
        }
        .padding(.top, 6).padding(.trailing, 8)
    }

    var body: some View {
        let _ = LoopWatch.tick("Composer")
        let d = model.derive
        let g = model.group(group)
        VStack(spacing: 6) {
            if let above { above }
            if !plain, mentions, let q = Mentions.query(beforeCaret: text) {
                let list = people(q)
                if !list.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(list, id: \.pubkey) { p in
                            Button { pick(p.pubkey, p.name) } label: {
                                HStack(spacing: 10) {
                                    Avatar(pubkey: p.pubkey, size: 26)
                                    Text(p.name).font(.subheadline)
                                    if let k = d.kindLabel(p.pubkey) { Text(k).font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    if g != nil && !d.inChannel(g, p.pubkey) { Text("not in this channel").font(.caption).foregroundStyle(.secondary) }
                                }
                                .padding(.vertical, 6).padding(.horizontal, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Mention \(p.name)")
                        }
                    }
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            } else if !plain, channels, let q = ChannelRefs.query(beforeCaret: text) {
                let list = d.channelCandidates(q)
                if !list.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(list, id: \.group.id) { c in
                            Button { pickChannel(c, query: q) } label: {
                                HStack(spacing: 10) {
                                    ChannelGlyph(group: c.group, size: 20)
                                    GroupTitle(group: c.group, id: c.group.id).font(.subheadline)
                                    Spacer()
                                }
                                .padding(.vertical, 6).padding(.horizontal, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Link \(c.group.label)")
                        }
                    }
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            ForEach(outsiders(g), id: \.self) { pk in
                OutsiderNote(pubkey: pk, group: group, note: notes[pk]) { notes[pk] = $0 }
            }
            if announce {
                HStack {
                    Label("Announcement: sent to the channel and e-mailed to its followers", systemImage: "megaphone").font(.caption)
                    Spacer()
                    Button { announce = false } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Not an announcement")
                }.foregroundStyle(Color.brand)
            }
            // the link being typed: its preview, read from this phone, with ✕ (channels/og-composer)
            if let link = previewLink, link != previewOff {
                ComposerLinkPreview(center: model.linkPreviews, link: link, mode: preview.isEncrypted ? .encrypted : .plain) { previewOff = link }
            }
            if todoTitle, let line = Actions.taskLimitLine(text) {
                let over = Actions.taskOver(text) > 0
                Text(line).font(.footnote).foregroundStyle(over ? Color.red : Color.secondary)
                    .frame(maxWidth: .infinity, alignment: over ? .leading : .trailing).padding(.horizontal, 6)
                    .accessibilityIdentifier("todo-limit")
            }
            // PRIV-54: what is written here is public on the website: said right above the field,
            // while it has the keyboard (boards channels/public-line*)
            if focused, let address = publicAddress {
                PublicLine(address: address) { hideKeyboard(); publicInfo = true }
            }
            // UI-100 + UI-138: one tall rounded field; the clip and the one button inside it at its
            // end, beside the last line. Neither the text nor they ever move or change their width.
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if !attachments.isEmpty { attached }
                    // picked @names and #channels are marked in the text as it is typed
                    MessageField(text: $text, focused: $focused,
                                 marks: picked.map { "@" + $0.name } + refs.map(\.label),
                                 tint: UIColor(tint ?? Color.brand), label: announce ? "Announcement" : placeholder,
                                 identifier: fieldId ?? "composer-field",
                                 onPasteImages: files ? { attachImages($0) } : nil)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(announce ? "Announcement" : placeholder).font(.body).foregroundStyle(.tertiary)
                                    .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                }
                .padding(.leading, 16)
                .padding(.trailing, side)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, minHeight: fieldHeight, alignment: .leading)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if let attach { attach }
                    else if attaches { if photosOnly { photoButton } else { clip } }
                    theButton
                }
                .padding(.horizontal, 10)
                .padding(.bottom, (fieldHeight - b) / 2)
            }
            // asked for its height at the given width only: stacks around it no longer probe
            // the text view at several sizes (each probe is a TextKit layout)
            .fixedSize(horizontal: false, vertical: true)
            .composerField(radius: Composer.radius)
            .overlay {
                if let tint { RoundedRectangle(cornerRadius: Composer.radius, style: .continuous).strokeBorder(tint, lineWidth: 1.5).allowsHitTesting(false) }
            }
        }
        .padding(.horizontal, compact ? 0 : 12)
        .padding(.top, compact ? 0 : 6)
        .padding(.bottom, compact ? 0 : 8)
        .composerBackground(compact: compact)
        .sensoryFeedback(.impact(weight: .light), trigger: sent)
        .onChange(of: model.launchEventForm) { _, on in
            if on, !compact, !threadMode { model.launchEventForm = false; makeEvent = true }
        }
        // a send that failed after leaving (a conversation): its text back in the box
        .onChange(of: draftKey.flatMap { model.composerRestore[$0] }) { _, v in
            if let v, let k = draftKey { text = v; model.composerRestore[k] = nil; focused = true }
        }
        .onChange(of: model.composerMention[group]) { _, pk in
            // CH-86: Reply on an activity line: an @mention of its author, the field focused
            guard let pk, !compact, !threadMode else { return }
            model.composerMention[group] = nil
            let name = model.name(pk)
            if !picked.contains(where: { $0.1 == pk }) { picked.append((name, pk)) }
            text = (text.isEmpty ? "" : text + " ") + "@" + name + " "
            focused = true
        }
        .onChange(of: model.composerPrefill[group]) { _, v in
            if let v, !compact, !threadMode { text = text.isEmpty ? v + " " : text + " " + v; model.composerPrefill[group] = nil }
        }
        .onAppear {
            onScreen = true
            if let k = draftKey, let v = model.composerRestore[k] { text = v; model.composerRestore[k] = nil }
            if let k = draftKey, text.isEmpty, let saved = Drafts.get(k) {
                let picks = Drafts.getPicks(k)
                picked = picks.people
                refs = picks.refs
                restoring = true
                text = saved
            }
            if !compact, !group.isEmpty { model.engine?.watchTyping(group: group) }
            if autoFocus { focused = true }
            if !compact && !threadMode && model.launchEventForm { model.launchEventForm = false; makeEvent = true }
        }
        .onDisappear {
            onScreen = false
            if !compact, !group.isEmpty { model.engine?.watchTyping(group: nil) }
        }
        .task {
            // screenshots: a picked name with spaces, marked in the field (the demo's people may
            // not be derived yet when the field appears: wait for them)
            if model.launch.screen == "ogcomposer", !compact, !threadMode, group == "tools-2b8e" {
                text = "This is what we could become: https://toolshare.example/stories/street-library"
                return
            }
            // UI-100 / PRIV-54 screenshots: the field focused in a published channel, with several
            // lines, its ⓘ sheet; pictures and a file inside the field
            if !compact, !threadMode, group == "repair-cafe-91bc", let s = model.launch.screen, ["publicline", "publiclines", "publicsheet", "publiclong"].contains(s) {
                // (the demo's channels may not be read yet when the field appears)
                for _ in 0..<40 where model.group(group) == nil { try? await Task.sleep(for: .milliseconds(250)) }
                try? await Task.sleep(for: .seconds(1))
                if s == "publiclines" { text = "Can I bring a toaster that trips the fuse? I can come at ten and stay to help with the bikes afterwards, and I have a box of spare cables if someone needs one." }
                if s == "publicsheet" { publicInfo = true } else { focused = true }
                return
            }
            if !compact, !threadMode, model.launch.screen == "composerattach" {
                try? await Task.sleep(for: .seconds(1))
                let colours: [UIColor] = [.systemTeal, .systemOrange]
                let images = colours.map { c in
                    UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).image { ctx in c.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120)) }
                }
                attachImages(images)
                try? await Task.sleep(for: .seconds(1))
                if let a = model.saveAttachment(Data(count: 48_000), name: "Minutes.pdf", mime: "application/pdf", width: nil, height: nil) { attachments.append(a) }
                text = "The pictures from Saturday, and the minutes"
                focused = true
                return
            }
            guard model.launch.screen == "composermention", !compact, !threadMode else { return }
            for _ in 0..<40 {
                if let p = model.derive.people.first(where: { $0.name.contains(" ") }) {
                    picked = [(p.name, p.pubkey)]
                    text = "@" + p.name + " what's the minimum for the belfry?"
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onChange(of: photos) { _, items in load(items) }
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .onChange(of: focused) { _, f in LoopWatch.mark("composer focused=\(f) \(group)") }
        // Create → Message: this channel's composer takes the keyboard
        .onChange(of: model.focusComposer) { _, id in takeFocus(id) }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { takeFocus(model.focusComposer) } }
        .onChange(of: text) { old, t in
            if let k = draftKey { Drafts.set(k, t); Drafts.setPicks(k, text: t, people: picked, refs: refs) }
            // typing (SPEC 19.66): never for a draft put back
            if !plain, !compact, typing, let place = typingPlaceNow {
                if restoring { restoring = false }
                else if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { if !old.isEmpty, sending == false { model.typing.cleared(place: place) } }
                else { model.typing.key(place: place, text: t) }
            }
        }
        .photosPicker(isPresented: $photoPicker, selection: $photos, maxSelectionCount: 6, matching: .images)
        .sheet(item: $create) { k in CreateSheet(kind: k, parent: group) }
        .sheet(isPresented: $makeEvent) { EventFormSheet(editing: nil, channel: group) }
        .sheet(isPresented: $recording) {
            RecorderSheet(group: group, onSend: threadMode ? { data, mime, name, _ in
                if let a = model.saveAttachment(data, name: name, mime: mime, width: nil, height: nil) { attachments.append(a) }
            } : nil)
        }
        .sheet(isPresented: $meeting) { MeetingFormSheet(channel: group, post: true) }
        .sheet(isPresented: $dropLink) { DropLinkSheet(id: group) }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.item]) { r in loadFile(r) }
        // PRIV-54: OK closes it and the keyboard comes back
        .sheet(isPresented: $publicInfo, onDismiss: { focused = true }) {
            PublicInfoSheet(place: model.group(group).map { $0.named ? "#" + $0.name : "this channel" } ?? "this channel", address: publicAddress ?? "")
        }
        .onChange(of: model.launchMeetingForm) { _, on in
            if on, !compact, !threadMode { model.launchMeetingForm = false; meeting = true }
        }
        // "Add…" in the menu under the bar
        .onChange(of: model.addHere) { _, a in
            // the one on screen, and only once: Town underneath may have a composer for the same place
            guard let a, a.group == group, !compact, !threadMode, !plain, onScreen, model.addHere == a else { return }
            model.addHere = nil
            choose(a.choice)
        }
        // an event's Lock Screen card, its microphone: the recorder, here (EventLive.swift)
        .onChange(of: model.recordIn) { _, id in
            if let id, id == group, !compact, !threadMode, files, audio, !model.derive.amGuest {
                model.recordIn = nil
                hideKeyboard()
                recording = true
            }
        }
    }

    static let height: CGFloat = 38
    /// The tall field's corner (UI-100).
    static let radius: CGFloat = 26

    /// The outside link of what is typed that gets a preview (channels, threads, open groups).
    private var previewLink: String? {
        switch preview {
        case .off: return nil
        case .encrypted(let conv): return model.dmPreviewLink(text, conv: conv)
        case .channel:
            guard tint == nil, !group.isEmpty else { return nil }
            return model.composerPreviewLink(text, group: group)
        }
    }

    /// Where "writing…" goes: the given place, else the channel (or its thread).
    private var typingPlaceNow: String? {
        if let typingPlace { return typingPlace }
        return group.isEmpty ? nil : Typing.place(group: group, root: typingRoot)
    }

    private var canSend: Bool {
        if todoTitle { return !text.jsTrim().isEmpty && Actions.taskOver(text) == 0 }
        return !(text.jsTrim().isEmpty && attachments.isEmpty)
    }

    /// The one button, inside the field (UI-138): the microphone while there is nothing to send, else Send,
    /// at the same place and of the same size. Where no voice goes it is Send alone. In a message's field it
    /// is never off: Send with nothing written takes the keyboard.
    private var theButton: some View {
        let mic = voice && !canSend, on = canSend || isMessage
        return Button {
            if mic { if let record { record() } else { choose(.audio) } } else if canSend { send() } else { focused = true }
        } label: {
            Image(systemName: mic ? "mic.fill" : "arrow.up")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(on ? (tint == nil ? Theme.onAccent : onTint) : Color.secondary)
                .frame(width: b, height: b)
                .background(on ? (tint ?? Theme.accent) : (tint?.opacity(0.35) ?? Color.secondary.opacity(0.18)), in: Circle())
                .padding(4).contentShape(Circle()).padding(-4) // a 44 pt target around the mark
        }
        .buttonStyle(.plain)
        .disabled(!on)
        .animation(.easeOut(duration: 0.15), value: canSend)
        .accessibilityLabel(mic ? "Record audio" : "Send")
        .accessibilityIdentifier(mic ? "composer-mic" : "composer-send")
    }

    /// A reading guest's one attachment: photos.
    private var photoButton: some View {
        Button { choose(.photo) } label: {
            ComposerMark(symbol: "photo.on.rectangle", size: b)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add photos")
        .accessibilityIdentifier("composer-photos")
    }

    /// MSG-117: the paper clip. iOS keeps photos and files apart, so it asks which of the two.
    private var clip: some View {
        Menu {
            Button { choose(.photo) } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { choose(.file) } label: { Label("File", systemImage: "doc") }
        } label: { ComposerMark(symbol: "paperclip", size: b) }
        .menuOrder(.fixed)
        .accessibilityLabel("Attach photos or a file")
        .accessibilityIdentifier("composer-attach")
    }

    private func takeFocus(_ id: String?) {
        guard let id, id == group, !compact, !threadMode else { return }
        model.focusComposer = nil
        focused = true
    }

    func choose(_ choice: AddChoice) {
        hideKeyboard()
        switch choice {
        case .photo: photoPicker = true
        case .announcement: announce = true; focused = true
        case .create(let k): create = k
        case .event: makeEvent = true
        case .audio: recording = true
        case .meeting: meeting = true
        case .dropLink: dropLink = true
        case .file: filePicker = true
        }
    }

    func people(_ q: String) -> [(pubkey: String, name: String)] {
        let ql = q.lowercased()
        if let scope = mentionable {
            let d = model.derive
            return Array(scope.filter { $0 != model.me }.map { (pubkey: $0, name: d.displayName($0)) }
                .filter { p in ql.isEmpty || p.name.lowercased().split(separator: " ").contains { $0.hasPrefix(ql) } }.prefix(6))
        }
        return Array(model.derive.people.filter { p in ql.isEmpty || p.name.lowercased().split(separator: " ").contains { $0.hasPrefix(ql) } }.prefix(6))
    }

    /// People picked here who can't read this channel (each gets a note with Invite).
    func outsiders(_ g: Channel?) -> [String] {
        guard let g else { return [] }
        var out = [String]()
        for p in picked where text.contains("@" + p.name) && !model.derive.inChannel(g, p.pubkey) && !out.contains(p.pubkey) { out.append(p.pubkey) }
        return out
    }

    func pick(_ pk: String, _ name: String) {
        guard let q = Mentions.query(beforeCaret: text) else { return }
        picked.append((name, pk)) // before the text: the draft saved on its change has the pick
        text = String(text.dropLast(q.count + 1)) + "@" + name + " "
    }

    func pickChannel(_ c: ChannelPick, query q: String) {
        let label = c.group.named ? "#" + c.group.name : "#" + BelfryCore.Group.kindWord(c.group.id)
        if !refs.contains(where: { $0.label == label }) { refs.append((label, c.ref)) }
        text = String(text.dropLast(q.count + 1)) + label + " "
    }

    func send() {
        let typed = text.jsTrim()
        guard canSend else { return }
        let t = ChannelRefs.substitute(Mentions.substitute(typed, picked: picked), picked: refs)
        sending = true
        // the preview goes with the message (or "none" after ✕): the sender takes it with takePreview
        switch preview {
        case .channel:
            let pt = model.previewTags(typed, group: group, off: previewOff)
            model.outgoingPreview = pt.isEmpty ? nil : (group, pt)
        case .encrypted(let conv):
            let pt = model.dmPreviewTags(typed, conv: conv, off: previewOff)
            model.outgoingPreview = pt.isEmpty ? nil : (conv, pt)
        case .off:
            model.outgoingPreview = nil
        }
        previewOff = nil
        if let place = typingPlaceNow { model.typing.sent(place: place) }
        onSend(t, attachments, canAnnounce && announce)
        text = ""
        DispatchQueue.main.async { sending = false }
        if let k = draftKey { Drafts.set(k, ""); Drafts.setPicks(k, text: "", people: [], refs: []) }
        picked = []
        refs = []
        attachments = []
        thumbs = [:]
        announce = false
        notes = [:]
        sent += 1
    }

    /// A file from Files: copied into the attachments folder, sent like a photo.
    func loadFile(_ r: Result<URL, Error>) {
        guard case .success(let url) = r else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        if let a = model.saveAttachment(data, name: url.lastPathComponent, mime: mime, width: nil, height: nil) { attachments.append(a) }
    }

    func attachImages(_ images: [UIImage]) {
        guard !images.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            for img in images {
                let encoded: (Data, Int, Int)? = await Task.detached(priority: .userInitiated) {
                    guard let jpeg = img.jpegData(compressionQuality: 0.85) else { return nil }
                    return (jpeg, Int(img.size.width * img.scale), Int(img.size.height * img.scale))
                }.value
                guard let (jpeg, w, h) = encoded else { continue }
                let name = "photo-\(Int.now).jpg"
                if let a = model.saveAttachment(jpeg, name: name, mime: "image/jpeg", width: w, height: h) {
                    thumbs[a.file] = img
                    attachments.append(a)
                }
            }
        }
    }

    func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photos = []
        Task {
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
                let img = UIImage(data: data)
                let jpeg = img?.jpegData(compressionQuality: 0.85) ?? data
                let name = "photo-\(Int.now).jpg"
                if let a = model.saveAttachment(jpeg, name: name, mime: "image/jpeg", width: img.map { Int($0.size.width * $0.scale) }, height: img.map { Int($0.size.height * $0.scale) }) {
                    if let img { thumbs[a.file] = img }
                    attachments.append(a)
                }
            }
        }
    }
}

/// "<name> can't read this channel" with Invite (a member: a direct message with the link; a
/// closed pod I administer: let in first) or Add as a guest (a guest of another channel).
struct OutsiderNote: View {
    @EnvironmentObject var model: AppModel
    let pubkey: String
    let group: String
    let note: String?
    let set: (String) -> Void
    var body: some View {
        let guest = model.derive.isGuest(pubkey)
        HStack(spacing: 8) {
            Image(systemName: "eye.slash").foregroundStyle(.secondary)
            Text(note ?? "\(model.realNameOrKey(pubkey)) can't read this channel.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if note == nil {
                BusyButton(guest ? "Add as a guest" : "Invite") {
                    set(await model.inviteHere(pubkey, to: group))
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

enum CreateKind: String, Identifiable { case todo, pod, proposal; var id: String { rawValue } }
/// The link preview a composer shows and sends (UI-84).
enum ComposerPreview: Equatable {
    case channel
    /// A conversation's: read on this phone, its picture encrypted (SPEC 19.65).
    case encrypted(conv: String)
    case off
    var isEncrypted: Bool { if case .encrypted = self { return true } else { return false } }
}

enum AddChoice: Equatable { case photo, file, announcement, event, audio, meeting, dropLink, create(CreateKind) }

/// Asked from the menu under GROUP's bar: its composer opens the form (what was typed stays in the field).
struct AddAsk: Equatable { let group: String; let choice: AddChoice }

/// A mark at the end of the field: the symbol alone, a 44 pt target around it.
struct ComposerMark: View {
    let symbol: String
    let size: CGFloat
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .padding(.vertical, 4).contentShape(Rectangle()).padding(.vertical, -4)
    }
}

/// What can be added in a channel, a group or an event besides a message (MSG-117): the items of
/// "Add…" in the menu under its bar. No proposal for now (CH-140); an announcement is the stewards'.
struct AddHereItems: View {
    @EnvironmentObject var model: AppModel
    let id: String
    /// Closes the menu this one stands in, before the form opens.
    var close: () -> Void = {}

    /// The channel's composer is on screen for me: it is what opens the forms.
    static func offered(_ model: AppModel, _ id: String) -> Bool {
        guard let g = model.group(id), !model.guestReading, !model.locked(id), !model.appGroupReadOnly(id) else { return false }
        let d = model.derive, takes = d.webPage(g)?.takes ?? Set(WebPage.kinds)
        return !d.needsJoinBar(g) && !d.readOnlyClosed(g) && (takes.contains("message") || takes.contains("thread"))
    }

    var body: some View {
        let d = model.derive, g = model.group(id)
        let member = !d.amGuest
        Button { ask(.create(.todo)) } label: { Label("To-do", systemImage: "checklist") }
        if member, d.webPage(g)?.takes.contains("event") != false {
            Button { ask(.event) } label: { Label("Event", systemImage: "calendar") }
            Button { ask(.meeting) } label: { Label("Meeting", systemImage: "person.2") }
        }
        if member { Button { ask(.dropLink) } label: { Label("Drop box link", systemImage: "tray.and.arrow.down") } }
        if d.runsGroup(g) { Button { ask(.announcement) } label: { Label("Announcement", systemImage: "megaphone") } }
    }

    private func ask(_ c: AddChoice) {
        hideKeyboard()
        close()
        // the system's menu goes first: a sheet asked for while it closes is dropped
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let a = AddAsk(group: id, choice: c)
            model.addHere = a
            // taken by nobody: forgotten, or the same choice would do nothing the next time
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if model.addHere == a { model.addHere = nil } }
        }
    }
}

/// Unsent text on this phone, per channel and per thread (and per form).
enum Drafts {
    /// Per account (SPEC 19.24): slot "" keeps the earlier prefix.
    static func prefix(_ slot: String) -> String { slot.isEmpty ? "belfry-draft:" : "belfry-draft@" + slot + ":" }
    static func key(_ k: String, slot: String = Keychain.slot) -> String { prefix(slot) + k }
    static func get(_ k: String, slot: String = Keychain.slot) -> String? {
        let v = UserDefaults.standard.string(forKey: key(k, slot: slot))
        return v?.isEmpty == false ? v : nil
    }
    static func set(_ k: String, _ v: String, slot: String = Keychain.slot) {
        let k = key(k, slot: slot)
        if v.isEmpty { UserDefaults.standard.removeObject(forKey: k) } else { UserDefaults.standard.set(v, forKey: k) }
    }
    /// The people and channels picked in a draft (Xavier 2026-11-18: a restored draft lost them, so
    /// its @names were neither marked nor sent as mentions). Kept beside the text, only those whose
    /// label is still in it.
    static func getPicks(_ k: String) -> (people: [(name: String, pubkey: String)], refs: [(label: String, ref: String)]) {
        let f = getForm("picks:" + k)
        var people = [(name: String, pubkey: String)](), refs = [(label: String, ref: String)]()
        for (key, v) in f.sorted(by: { $0.key < $1.key }) {
            if key.hasPrefix("p:") { people.append((v, String(key.dropFirst(2)))) }
            if key.hasPrefix("r:") { refs.append((v, String(key.dropFirst(2)))) }
        }
        return (people, refs)
    }
    static func setPicks(_ k: String, text: String, people: [(name: String, pubkey: String)], refs: [(label: String, ref: String)]) {
        var f = [String: String]()
        for p in people where text.contains("@" + p.name) { f["p:" + p.pubkey] = p.name }
        for r in refs where text.contains(r.label) { f["r:" + r.ref] = r.label }
        setForm("picks:" + k, f)
    }
    /// A form's fields (new event, proposal, to-do, channel, thread) as JSON.
    static func getForm(_ k: String) -> [String: String] {
        guard let s = get("form:" + k), let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return o
    }
    static func setForm(_ k: String, _ v: [String: String]) {
        let empty = v.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        set("form:" + k, empty ? "" : (try? JSONSerialization.data(withJSONObject: v)).flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }
    /// The open account's drafts go (the demo starts empty; signing out empties the whole place).
    static func clearAll() {
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix(prefix(Keychain.slot)) { UserDefaults.standard.removeObject(forKey: k) }
    }
}

extension View {
    /// The message field: a glass capsule on iOS 26, a bordered one before.
    @ViewBuilder func composerField(radius: CGFloat = Composer.height / 2) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            self.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            self.background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color(uiColor: .separator)))
        }
        #else
        self.background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color(uiColor: .separator)))
        #endif
    }

    /// iOS 26: the composer floats over the feed (the bar's scroll edge effect does the rest);
    /// before: a bar material.
    @ViewBuilder func composerBackground(compact: Bool) -> some View {
        if compact {
            self
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26, *) { self } else { self.background(.bar) }
            #else
            self.background(.bar)
            #endif
        }
    }
}

/// Make a to-do, a pod or a proposal in this channel.
struct CreateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openChannel) private var openChannel
    let kind: CreateKind
    let parent: String
    /// "Propose as the website": the version's nsite ref and who made it (web 6d267c1).
    var website: (ref: String, by: String)? = nil
    /// "Turn into a to-do" on a long message: its whole text to shorten, and the message's id.
    var todoFrom: TodoDraft? = nil
    /// A to-do whose place is picked here (My to-dos' ＋, CH-102): "Just me" first, then my
    /// channels and groups; PARENT is the one chosen at first.
    var choosePlace = false
    @State private var place: String?
    @State private var title = ""
    @State private var about = ""
    @State private var text = ""
    @State private var closed = false
    @State private var prompt = ""
    @State private var status: ProposalStatus = .draft
    @FocusState private var field: Field?
    private enum Field { case title, about }

    var body: some View {
        NavigationStack {
            Form {
                switch kind {
                case .todo:
                    if choosePlace {
                        Section {
                            Picker("Where", selection: Binding(get: { target }, set: { place = $0 })) {
                                Text(PersonalTodos.label).tag(PersonalTodos.place)
                                ForEach(todoPlaces) { g in Text(model.derive.label(g.id)).tag(g.id) }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("todo-where")
                        } footer: {
                            Text(PersonalTodos.isPlace(target) ? "Only you see it." : WhoReads(model.group(target)).sees(model.derive.label(target), community: model.config.name))
                        }
                    }
                    Section {
                        TextField("What needs doing?", text: $title, axis: .vertical)
                            .lineLimit(3...8)
                            .font(.body)
                            .focused($field, equals: .title)
                    }
                    footer: {
                        if let line = Actions.taskLimitLine(title) {
                            Text(line).foregroundStyle(Actions.taskOver(title) > 0 ? Color.red : Color.secondary)
                                .accessibilityIdentifier("todo-limit")
                        }
                    }
                case .pod:
                    Section {
                        TextField("Name", text: $title).font(.body)
                            .focused($field, equals: .title)
                            .submitLabel(.next)
                            .onSubmit { field = .about }
                        TextField("What is it for?", text: $about, axis: .vertical).lineLimit(2...5).font(.body)
                            .focused($field, equals: .about)
                    }
                    Section {
                        Picker("Who can join", selection: $closed) {
                            Text("Anyone here").tag(false)
                            Text("By application").tag(true)
                        }
                        if closed { TextField(Actions.defaultPrompt, text: $prompt, axis: .vertical).lineLimit(1...4).font(.body) }
                    } footer: { Text(closed ? "People answer the question; the group's members let them in." : "Anyone in the channel can join.") }
                case .proposal:
                    Section {
                        TextField("Title", text: $title).font(.body)
                            .focused($field, equals: .title)
                            .submitLabel(.next)
                            .onSubmit { field = .about }
                        TextField("In one line", text: $about).font(.body)
                            .focused($field, equals: .about)
                        TextField("The proposal (Markdown)", text: $text, axis: .vertical).lineLimit(4...12).font(.body)
                    }
                    Section {
                        Picker("Start as", selection: $status) {
                            Text("Draft").tag(ProposalStatus.draft)
                            Text("Open for feedback").tag(ProposalStatus.feedback)
                        }
                    }
                }
            }
            .onAppear {
                focusSoon(model) { field = .title }
                if let t = todoFrom, title.isEmpty { title = t.text; return }
                if let w = website, title.isEmpty {
                    title = "A new version of the website"
                    about = "By \(w.by)"
                    text = "Preview it: \(websitePreviewLink(w.ref, domain: model.config.domain) ?? w.ref)\n\nWhat changes:\n- "
                    status = .feedback
                    return
                }
                let f = Drafts.getForm(formKey)
                if title.isEmpty { title = f["title"] ?? ""; about = f["about"] ?? ""; text = f["text"] ?? ""; prompt = f["prompt"] ?? "" }
            }
            .onChange(of: [title, about, text, prompt]) { _, v in if website == nil && todoFrom == nil { Drafts.setForm(formKey, ["title": v[0], "about": v[1], "text": v[2], "prompt": v[3]]) } }
            .navigationTitle(kind == .todo ? "New to-do" : kind == .pod ? "New group" : "New proposal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    BusyButton(kind == .todo ? "Add" : "Create") { make() }
                        .disabled(title.jsTrim().isEmpty || (kind == .todo && Actions.taskOver(title) > 0))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .solidSheet()
    }

    private var formKey: String { "\(kind.rawValue):\(parent)" }

    /// Where the to-do goes: the place picked here, else PARENT.
    private var target: String { place ?? parent }

    /// The channels and groups I'm in where a to-do may be added (My to-dos' ＋).
    private var todoPlaces: [Channel] {
        let d = model.derive
        return d.groups().filter { !Derive.hiddenPlace($0.id) && !$0.isEvent && d.inChannel($0, model.me) && !model.locked($0.id) }
    }

    func make() {
        let t = title.jsTrim()
        if todoFrom == nil { Drafts.setForm(formKey, [:]) }
        switch kind {
        case .todo:
            model.addTodo(t, in: target, from: todoFrom?.from)
            dismiss()
        case .pod:
            let id = model.createPod(name: t, about: about.jsTrim(), parent: parent, closed: closed, prompt: prompt)
            dismiss()
            openChannel(id, nil)
        case .proposal:
            let id = model.createProposal(NewProposal(title: t, summary: about.jsTrim(), text: text.jsTrim(), status: status, website: website?.ref), parent: parent)
            dismiss()
            openChannel(id, nil)
        }
    }
}


/// PRIV-54 (boards channels/public-line, -long): globe, "Public on <address>" cut at its end when
/// long, and an ⓘ that always stays.
struct PublicLine: View {
    let address: String
    let info: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "globe").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
            // (the identifier on the words, not on the row: on the row it would replace the ⓘ's own)
            Text("Public on " + address).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .accessibilityIdentifier("public-line")
            Button(action: info) {
                Image(systemName: "info.circle").font(.footnote.weight(.medium)).foregroundStyle(.primary)
                    .padding(8).contentShape(Rectangle()).padding(-8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("What public means here")
            .accessibilityIdentifier("public-line-info")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }
}

/// PRIV-54 (board channels/public-line-sheet): who can read it, what not to post, what the
/// website hides by itself.
struct PublicInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let place: String
    let address: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Public on the web", systemImage: "globe").font(.title3.weight(.semibold))
            Text("Anyone on the web can read what you write in \(place), also without an account: \(address).")
            Text("Don't post private information: an address, a phone number, an e-mail address. Send it in a direct message instead.")
            Text("On the website, phone numbers and outside e-mail addresses are hidden automatically. Members still see them in the chat.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button { dismiss() } label: { Text("OK").frame(maxWidth: .infinity) }
                .buttonStyle(.brand).controlSize(.large)
                .accessibilityIdentifier("public-info-ok")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
