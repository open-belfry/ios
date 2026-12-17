import AVFoundation
import BelfryCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Belfry settings › Branding › Backdrop, for stewards (UI-87, SPEC 19.81; Branding canvas boards
// branding/backdrop-row, -kind, -picture, -picture-custom, -saving, -video, -live, -preview). Every
// step is pushed. Files are uploaded to the belfry's Blossom as soon as they are picked (Save stays
// locked meanwhile); Save sends the whole state.
//
// A live page may be uploaded from here but is NEVER run or rendered on the phone (no web view):
// only its name and date show. An SVG is never drawn here either (no native renderer).

// ---- the row under Cover ---------------------------------------------------------------------------

/// Branding's Backdrop row: a small picture of what is set now and its kind.
struct BackdropRow: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let b = model.config.branding?.backdrop
        NavigationLink { BackdropKindScreen() } label: {
            HStack(spacing: 12) {
                BackdropThumb(backdrop: model.config.backdrop)
                    .frame(width: 78, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Backdrop")
                    Text(BackdropWords.summary(b)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityIdentifier("branding-backdrop")
    }
}

/// What is set now, small: the wide form for the appearance on screen, else the kind's symbol.
struct BackdropThumb: View {
    @Environment(\.colorScheme) private var scheme
    let backdrop: Backdrop

    var body: some View {
        let f = backdrop.form(dark: scheme == .dark, tall: false)
        ZStack {
            Color.secondary.opacity(0.12)
            if let f { BackdropFormTile(form: f, still: backdrop.fallback) }
            else { Image(systemName: backdrop.kind.symbol).foregroundStyle(.secondary) }
        }
    }
}

/// One form drawn small (tiles, the row, Preview): a picture as the chat cuts it; a video by its
/// still; an SVG as a symbol (never rendered here).
struct BackdropFormTile: View {
    let form: BackdropForm
    var still: BackdropFile?

    var body: some View {
        if form.isSVG {
            ZStack {
                Color.secondary.opacity(0.15)
                Image(systemName: "scribble.variable").font(.title3).foregroundStyle(.secondary)
            }
            .overlay { if form.veil > 0 { Color.black.opacity(form.veil) } }
        } else if form.isVideo {
            ZStack {
                if let still { BackdropPicture(url: still.url) } else { Color.black.opacity(0.75) }
                Image(systemName: "play.fill").font(.caption).foregroundStyle(.white.opacity(0.9))
                    .padding(6).background(.black.opacity(0.35), in: Circle())
            }
            .overlay { if form.veil > 0 { Color.black.opacity(form.veil) } }
        } else {
            BackdropPicture(url: form.url, veil: form.veil)
        }
    }
}

// ---- the kinds --------------------------------------------------------------------------------------

/// Board branding/backdrop-kind: Belfry's drawing and None save at once; the others push their screen.
struct BackdropKindScreen: View {
    @EnvironmentObject var model: AppModel
    @State private var error: String?
    @State private var done = 0

    var body: some View {
        let cur = model.config.branding?.backdrop?.kind ?? .drawing
        Form {
            Section {
                ForEach([BackdropKind.drawing, .none], id: \.self) { k in
                    BusyButton { await choose(k) } label: { row(k, current: cur == k) }
                        .accessibilityIdentifier("backdrop-kind-" + k.rawValue)
                }
                ForEach([BackdropKind.picture, .video, .svg, .live], id: \.self) { k in
                    NavigationLink { BackdropEditor(kind: k) } label: { row(k, current: cur == k) }
                        .accessibilityIdentifier("backdrop-kind-" + k.rawValue)
                }
            } header: {
                Text("Behind the town on a laptop and behind empty screens on phones. Everyone here sees it, on the web, iPhone and Android.")
                    .textCase(nil).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 6)
            } footer: { Text("Pick one, then add the file on the next screen.") }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
        }
        .navigationTitle("Backdrop")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: done)
    }

    private func row(_ k: BackdropKind, current: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: k.symbol).frame(width: 28).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(k.title).foregroundStyle(.primary)
                Text(k.line).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if current { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.brand).accessibilityLabel("Chosen") }
        }
        .contentShape(Rectangle())
    }

    private func choose(_ k: BackdropKind) async {
        error = nil
        guard (model.config.branding?.backdrop?.kind ?? .drawing) != k else { return }
        do {
            _ = try await model.saveBackdrop(kind: k, own: [:], fallback: nil, page: nil)
            done += 1
        } catch let e as ApiError { error = e.message } catch { self.error = BelfryAPI.network }
    }
}

// ---- picture, video, drawing, live page --------------------------------------------------------------

/// What a picked file goes to.
enum BackdropTarget: Hashable {
    case form(BackdropSlot), fallback, page
}

/// A video picked in Photos, copied out of the picker's temporary place.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in SentTransferredFile(m.url) } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: to)
            return PickedMovie(url: to)
        }
    }
}

struct BackdropEditor: View {
    @EnvironmentObject var model: AppModel
    let kind: BackdropKind
    @State private var own = [BackdropSlot: BackdropFile]()
    @State private var fallback: BackdropFile?
    @State private var page: BackdropFile?
    /// The steward picked something here: the "uploaded on … by …" line no longer applies.
    @State private var changed = false
    @State private var loaded = false
    @State private var busy: BackdropTarget?
    @State private var progress: Double?
    @State private var error: String?
    @State private var saving = false
    /// The screenshot `backdropsaving` (no tap: BusyButton's own spinner isn't there).
    @State private var shotSaving = false
    @State private var done = 0
    @State private var target = BackdropTarget.form(.lightWide)
    @State private var pickPhoto = false
    @State private var pickVideo = false
    @State private var pickFile = false
    @State private var photoItem: PhotosPickerItem?
    @State private var videoItem: PhotosPickerItem?
    /// Seconds of the videos picked here (by sha256).
    @State private var seconds = [String: Double]()

    private var forms: [BackdropSlot: BackdropForm] { Backdrop.fill(kind == .live ? (fallback.map { [.lightWide: $0] } ?? [:]) : own) }
    private var missing: String? { Backdrop.missing(kind: kind, own: own.mapValues(\.sha256), fallback: fallback?.sha256, page: page?.sha256) }
    private var draft: Backdrop { AppModel.localBackdrop(kind: kind, own: own, fallback: fallback, page: page, by: model.me) }

    var body: some View {
        Form {
            Section {} header: {
                Text(intro).textCase(nil).font(.subheadline).foregroundStyle(.secondary)
            }
            switch kind {
            case .video: videoSections
            case .live: liveSections
            default: pictureSections
            }
            Section {
                NavigationLink { BackdropPreviewScreen(backdrop: draft) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Preview")
                        Text("Phone and laptop, light and dark").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(forms.isEmpty)
                .accessibilityIdentifier("backdrop-preview")
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) } }
            Section {
                BusyButton { await save() } label: {
                    HStack(spacing: 8) {
                        Text(saving ? "Saving…" : "Save").font(.body.weight(.semibold))
                        if shotSaving { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(saving || busy != nil || missing != nil)
                .accessibilityIdentifier("backdrop-save")
            } footer: {
                if let m = missing { Text(m) }
                else if done > 0 && !saving { Text("Saved. Everyone sees the new backdrop.") }
                else if !changed, let line = uploadedByLine { Text(line) }
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: done)
        .photosPicker(isPresented: $pickPhoto, selection: $photoItem, matching: .images)
        .photosPicker(isPresented: $pickVideo, selection: $videoItem, matching: .videos)
        .fileImporter(isPresented: $pickFile, allowedContentTypes: fileTypes) { r in
            if case .success(let url) = r { Task { await takeFile(url) } }
        }
        .onChange(of: photoItem) { _, i in if let i { photoItem = nil; Task { await takePhoto(i) } } }
        .onChange(of: videoItem) { _, i in if let i { videoItem = nil; Task { await takeVideo(i) } } }
        .onAppear(perform: load)
    }

    private var intro: String {
        switch kind {
        case .video: return "It plays muted and loops. Where people asked for less motion, or the battery is low, the still shows instead."
        case .live: return "A web page behind the chat that reacts to what happens in open channels. It runs only in the web chat: phones show its picture."
        case .svg: return "Add one drawing. Belfry makes the other three from it; change any of them if you like."
        default: return "Add one picture. Belfry makes the other three from it; change any of them if you like."
        }
    }

    /// "16 Dec · Sam Rivera" for what is saved now (a name, never a key).
    private var uploadedLine: String? {
        guard let b = model.config.branding?.backdrop, b.kind == kind else { return nil }
        return BackdropWords.uploaded(at: b.at, name: b.by.map { model.name($0) })
    }

    /// "Uploaded 16 Dec by Sam Rivera"
    private var uploadedByLine: String? {
        guard let b = model.config.branding?.backdrop, b.kind == kind else { return nil }
        return BackdropWords.uploadedBy(at: b.at, name: b.by.map { model.name($0) })
    }

    // ---- picture and SVG: one upload, the other three made from it

    @ViewBuilder private var pictureSections: some View {
        Section {
            if let f = forms[.lightWide], own[.lightWide] != nil {
                BackdropFormTile(form: f)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay { if busy == .form(.lightWide) { busyOverlay } }
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
                HStack {
                    Text("Yours · light, wide").font(.subheadline)
                    Spacer()
                    Button("Replace") { pick(.form(.lightWide)) }
                    Button("Remove", role: .destructive) { own[.lightWide] = nil; changed = true }
                        .padding(.leading, 12)
                }
                .buttonStyle(.borderless)
                .disabled(busy != nil)
            } else {
                Button { pick(.form(.lightWide)) } label: {
                    HStack {
                        Label(kind == .svg ? "Add a drawing" : "Add a picture", systemImage: kind == .svg ? "doc.badge.plus" : "photo.badge.plus")
                        Spacer()
                        if busy == .form(.lightWide) { ProgressView() }
                    }
                }
                .disabled(busy != nil)
                .accessibilityIdentifier("backdrop-add")
            }
        }
        Section {
            HStack(alignment: .top, spacing: 10) {
                ForEach([BackdropSlot.lightTall, .darkWide, .darkTall]) { s in tile(s) }
            }
            .buttonStyle(.borderless)
            .padding(.vertical, 4)
        } header: { Text("Made from it") } footer: {
            Text(kind == .svg
                 ? "Tall ones keep the bottom and the middle; dark ones are dimmed. 1 MB at most. This iPhone app shows a plain background in its place: the web draws it."
                 : "Tall ones keep the bottom and the middle; dark ones are dimmed. 1600 × 1000 or more, 5 MB at most.")
        }
    }

    private func tile(_ s: BackdropSlot) -> some View {
        let mine = own[s] != nil
        return VStack(spacing: 6) {
            ZStack {
                Color.secondary.opacity(0.12)
                if let f = forms[s] { BackdropFormTile(form: f, still: fallback) }
                if busy == .form(s) { busyOverlay }
            }
            .frame(height: s.tall ? 120 : 64)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topLeading) {
                Text(mine ? "Yours" : "Auto").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .padding(5)
            }
            Text(s.words).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            if mine {
                Button("Back to auto") { own[s] = nil; changed = true }.font(.caption)
            } else {
                Button("Customize") { pick(.form(s)) }.font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .disabled(busy != nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(s.words + (mine ? ", yours" : ", made from your picture"))
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
            if let progress { ProgressView(value: progress).progressViewStyle(.circular).tint(.white) } else { ProgressView().tint(.white) }
        }
    }

    // ---- video: one file, a still, dark mode dimmed

    @ViewBuilder private var videoSections: some View {
        Section {
            if let v = own[.lightWide] {
                HStack(spacing: 12) {
                    ZStack {
                        if let f = forms[.lightWide] { BackdropFormTile(form: f, still: fallback) }
                        if busy == .form(.lightWide) { busyOverlay }
                    }
                    .frame(width: 96, height: 60).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Yours" + (v.name.map { " · " + $0 } ?? "")).lineLimit(1)
                        if let s = seconds[v.sha256] { Text(BackdropWords.duration(s)).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    Spacer(minLength: 4)
                }
                HStack {
                    videoMenu("Replace", .form(.lightWide))
                    Spacer()
                    Button("Remove", role: .destructive) { own[.lightWide] = nil; changed = true }
                }
                .buttonStyle(.borderless)
                .disabled(busy != nil)
            } else {
                HStack {
                    videoMenu("Add a video", .form(.lightWide))
                    Spacer()
                    if busy == .form(.lightWide) { ProgressView(value: progress ?? 0).frame(width: 80) }
                }
                .disabled(busy != nil)
            }
        } header: { Text("Video") } footer: { Text("MP4 or WebM, 30 seconds and 20 MB at most. Sound is never played.") }
        Section {
            HStack(spacing: 12) {
                ZStack {
                    Color.secondary.opacity(0.12)
                    if let s = fallback { BackdropPicture(url: s.url) }
                    if busy == .fallback { busyOverlay }
                }
                .frame(width: 96, height: 60).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Still")
                    Text(fallback == nil ? "Made from the video's first second" : "From the first second, or yours").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(fallback == nil ? "Add" : "Change") { pick(.fallback) }.buttonStyle(.borderless).disabled(busy != nil)
            }
        } footer: { Text("Shown for less motion and low power, and while the video loads.") }
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dark mode")
                    Text(own[.darkWide] == nil ? "Same video, dimmed" : "Yours" + (own[.darkWide]?.name.map { " · " + $0 } ?? ""))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if busy == .form(.darkWide) { ProgressView() }
                if own[.darkWide] == nil { videoMenu("Customize", .form(.darkWide)) }
                else { Button("Back to auto") { own[.darkWide] = nil; changed = true } }
            }
            .buttonStyle(.borderless)
            .disabled(busy != nil || own[.lightWide] == nil)
        }
    }

    /// Photos or Files (an MP4 or WebM kept in Files).
    private func videoMenu(_ title: String, _ t: BackdropTarget) -> some View {
        Menu {
            Button { target = t; hideKeyboard(); pickVideo = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { target = t; hideKeyboard(); pickFile = true } label: { Label("Files", systemImage: "folder") }
        } label: { Text(title) }
        .accessibilityIdentifier("backdrop-video-" + title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    // ---- live page: the file (never run here), what it gets, the picture phones show

    @ViewBuilder private var liveSections: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "doc.richtext").font(.title2).foregroundStyle(.secondary).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page?.name ?? "No page yet").lineLimit(1)
                    if let p = page {
                        Text(changed ? "Not saved yet" : (uploadedLine ?? "\(max(1, p.size / 1024)) KB"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if busy == .page { ProgressView() }
                Button(page == nil ? "Add" : "Replace") { pick(.page) }.buttonStyle(.borderless).disabled(busy != nil)
                    .accessibilityIdentifier("backdrop-page")
            }
        } header: { Text("Page") } footer: { Text("One HTML file, 1 MB at most, with nothing to load from elsewhere.") }
        Section {
            Label("Open channels only: what happened, where, who and when", systemImage: "checkmark")
            Label("Light or dark, and the screen size", systemImage: "checkmark")
            Label("Never message text, direct messages or private groups", systemImage: "xmark")
            Label("No internet; can't post or act as anyone; no clicks reach it", systemImage: "xmark")
        } header: { Text("What the page gets") }
        .font(.subheadline)
        Section {
            HStack(spacing: 12) {
                ZStack {
                    Color.secondary.opacity(0.12)
                    if let s = fallback { BackdropPicture(url: s.url) }
                    if busy == .fallback { busyOverlay }
                }
                .frame(width: 60, height: 96).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show this picture")
                    Text("Also for less motion and low power").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(fallback == nil ? "Add" : "Change") { pick(.fallback) }.buttonStyle(.borderless).disabled(busy != nil)
            }
        } header: { Text("Phones, and if it fails") }
    }

    // ---- picking and uploading

    private var fileTypes: [UTType] {
        switch target {
        case .page: return [.html]
        case .fallback: return [.jpeg, .png, .webP]
        case .form:
            if kind == .svg { return [.svg] }
            if kind == .video { return [.mpeg4Movie, .quickTimeMovie] + [UTType("org.webmproject.webm")].compactMap { $0 } }
            return [.jpeg, .png, .webP]
        }
    }

    private func pick(_ t: BackdropTarget) {
        target = t
        error = nil
        hideKeyboard()
        switch t {
        case .page: pickFile = true
        case .fallback: pickPhoto = true
        case .form: if kind == .svg { pickFile = true } else if kind == .video { pickVideo = true } else { pickPhoto = true }
        }
    }

    private func put(_ f: BackdropFile, _ t: BackdropTarget) {
        switch t {
        case .form(let s): own[s] = f
        case .fallback: fallback = f
        case .page: page = f
        }
        changed = true
    }

    /// Uploads with progress on the tile; the error in plain words.
    private func upload(_ data: Data, name: String, mime: String, image: UIImage?, to t: BackdropTarget) async -> BackdropFile? {
        busy = t
        progress = nil
        defer { busy = nil; progress = nil }
        do {
            let f = try await model.uploadBackdropFile(data, name: name, mime: mime, image: image) { sent, total in
                let v = total > 0 ? Double(sent) / Double(total) : 0
                Task { @MainActor in progress = v }
            }
            put(f, t)
            return f
        } catch {
            self.error = "The file could not be uploaded. Try again."
        }
        return nil
    }

    private func takePhoto(_ item: PhotosPickerItem) async {
        let t = target
        busy = t
        guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else {
            busy = nil
            error = "That picture could not be read."
            return
        }
        guard let jpeg = BackdropUpload.jpeg(img) else { busy = nil; error = "That picture is too big: 5 MB at most."; return }
        _ = await upload(jpeg, name: "backdrop.jpg", mime: "image/jpeg", image: UIImage(data: jpeg) ?? img, to: t)
    }

    private func takeVideo(_ item: PhotosPickerItem) async {
        let t = target
        busy = t
        guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else {
            busy = nil
            error = "That video could not be read."
            return
        }
        defer { try? FileManager.default.removeItem(at: movie.url) }
        await takeVideoFile(movie.url, name: "backdrop.mp4", to: t)
    }

    private func takeVideoFile(_ url: URL, name: String, to t: BackdropTarget) async {
        busy = t
        do {
            let v = try await BackdropVideoPrep.prepare(url)
            guard let f = await upload(v.data, name: name, mime: "video/mp4", image: nil, to: t) else { return }
            seconds[f.sha256] = v.seconds
            if case .form(let s) = t {
                own[s] = BackdropFile(url: f.url, sha256: f.sha256, type: f.type, size: f.size, w: v.size.map { Int($0.width) }, h: v.size.map { Int($0.height) }, name: f.name)
            }
            // the still: the first second, unless the steward gave one
            if t == .form(.lightWide), fallback == nil, let still = v.still, let jpeg = BackdropUpload.jpeg(still) {
                _ = await upload(jpeg, name: "backdrop-still.jpg", mime: "image/jpeg", image: UIImage(data: jpeg) ?? still, to: .fallback)
            }
        } catch let e as BackdropVideoPrep.Refused {
            busy = nil
            error = e.message
        } catch {
            busy = nil
            self.error = "That video could not be read."
        }
    }

    private func takeFile(_ url: URL) async {
        let t = target
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        if kind == .video, case .form = t {
            // read it where it is, through a copy (the scoped access ends with this call)
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { error = "That video could not be read."; return }
            defer { try? FileManager.default.removeItem(at: copy) }
            await takeVideoFile(copy, name: name, to: t)
            return
        }
        guard let data = try? Data(contentsOf: url) else { error = "That file could not be read."; return }
        switch t {
        case .page:
            guard data.count <= BackdropKind.live.maxBytes else { error = "That page is too big: 1 MB at most."; return }
            // never rendered here: only its name is shown
            if var f = await upload(data, name: name, mime: "text/html", image: nil, to: .page) { f.name = Backdrop.cleanName(name); page = f }
        case .form:
            guard data.count <= BackdropKind.svg.maxBytes else { error = "That drawing is too big: 1 MB at most."; return }
            _ = await upload(data, name: name, mime: "image/svg+xml", image: nil, to: t)
        case .fallback:
            guard let img = UIImage(data: data), let jpeg = BackdropUpload.jpeg(img) else { error = "That picture could not be read."; return }
            _ = await upload(jpeg, name: "backdrop.jpg", mime: "image/jpeg", image: UIImage(data: jpeg) ?? img, to: t)
        }
    }

    private func save() async {
        error = nil
        saving = true
        defer { saving = false; shotSaving = false }
        do {
            _ = try await model.saveBackdrop(kind: kind, own: kind == .live ? [:] : own, fallback: fallback, page: page)
            changed = false
            done += 1
        } catch let e as ApiError { error = e.message } catch { self.error = BelfryAPI.network }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let b = model.config.branding?.backdrop, b.kind == kind {
            own = kind == .live ? [:] : b.own
            fallback = b.fallback
            page = b.page
        }
        if model.isDemo, model.launch.screen == "backdropsaving" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { shotSaving = true; Task { await save() } }
        }
    }
}

/// A picked video made ready: at most 30 s (checked here: the server can't), MP4 (H.264, no sound
/// track), at most 20 MB, with a still from its first second.
enum BackdropVideoPrep {
    struct Refused: Error { let message: String }
    struct Ready { let data: Data; let seconds: Double; let size: CGSize?; let still: UIImage? }

    static func prepare(_ url: URL) async throws -> Ready {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 else {
            throw Refused(message: "This iPhone can't read that video. Pick an MP4 or a video from Photos.")
        }
        let secs = duration.seconds
        guard secs <= BackdropWords.maxVideoSeconds + 0.5 else {
            throw Refused(message: "That video is \(BackdropWords.duration(secs)) long: 30 seconds at most.")
        }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Refused(message: "That file has no picture to show.")
        }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let shown = CGRect(origin: .zero, size: natural).applying(transform).size
        let size = CGSize(width: abs(shown.width), height: abs(shown.height))

        // the still, from the first second
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 2400, height: 2400)
        let still = try? await gen.image(at: CMTime(seconds: min(1, secs / 2), preferredTimescale: 600)).image

        // the picture only (it plays muted), as MP4; a smaller size when 1080p is over 20 MB
        let comp = AVMutableComposition()
        guard let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Refused(message: "That video could not be made ready.")
        }
        try ct.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        ct.preferredTransform = transform
        for preset in [AVAssetExportPreset1920x1080, AVAssetExportPreset1280x720, AVAssetExportPreset960x540] {
            guard let ex = AVAssetExportSession(asset: comp, presetName: preset) else { continue }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            ex.outputURL = out
            ex.outputFileType = .mp4
            ex.shouldOptimizeForNetworkUse = true
            await ex.export()
            defer { try? FileManager.default.removeItem(at: out) }
            guard ex.status == .completed, let data = try? Data(contentsOf: out) else { continue }
            if data.count <= BackdropKind.video.maxBytes { return Ready(data: data, seconds: secs, size: size, still: still.map { UIImage(cgImage: $0) }) }
        }
        throw Refused(message: "That video is over 20 MB even made smaller. Pick a shorter one.")
    }
}

// ---- Preview -----------------------------------------------------------------------------------------

/// Board branding/backdrop-preview: phone and laptop, light and dark, cut the way the chat cuts them.
struct BackdropPreviewScreen: View {
    let backdrop: Backdrop

    var body: some View {
        Form {
            Section {} header: {
                Text("What everyone will see. The bottom of each picture stays; the top and sides are cut to fit.")
                    .textCase(nil).font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Phone") {
                HStack(spacing: 16) {
                    phone(dark: false)
                    phone(dark: true)
                }
                .padding(.vertical, 6)
            }
            Section("Laptop") {
                VStack(spacing: 14) {
                    laptop(dark: false)
                    laptop(dark: true)
                }
                .padding(.vertical, 6)
            }
            if backdrop.kind == .svg {
                Section { Text("This iPhone app shows a plain background in place of a drawing; the web draws it.").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func picture(_ slot: BackdropSlot) -> some View {
        ZStack {
            Color(uiColor: .systemBackground)
            if let f = backdrop.form(slot) { BackdropFormTile(form: f, still: backdrop.fallback) }
        }
    }

    private func phone(dark: Bool) -> some View {
        VStack(spacing: 6) {
            picture(BackdropSlot(dark: dark, tall: true))
                .overlay(alignment: .top) {
                    Text("#general").font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(.regularMaterial)
                }
                .overlay {
                    VStack(spacing: 2) {
                        Text("No messages yet").font(.caption2.weight(.semibold))
                        Text("Say hello.").font(.system(size: 8)).foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .overlay(alignment: .bottom) {
                    Capsule().fill(.regularMaterial).frame(height: 14).padding(6)
                }
                .environment(\.colorScheme, dark ? .dark : .light)
                .aspectRatio(9 / 19.5, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.15)))
            Text(BackdropSlot(dark: dark, tall: true).words).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Phone, " + (dark ? "dark" : "light"))
    }

    private func laptop(dark: Bool) -> some View {
        VStack(spacing: 6) {
            picture(BackdropSlot(dark: dark, tall: false))
                .overlay(alignment: .leading) {
                    Rectangle().fill(.regularMaterial).frame(width: 60)
                }
                .environment(\.colorScheme, dark ? .dark : .light)
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.15)))
            Text(BackdropSlot(dark: dark, tall: false).words).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Laptop, " + (dark ? "dark" : "light"))
    }
}

// ---- screenshots -------------------------------------------------------------------------------------

/// Screenshots (demo only): the screens pushed straight onto Town's path in ONE push, over Belfry
/// settings (as MailShotRoute).
enum BackdropShotRoute: Hashable {
    case branding, kinds, editor(BackdropKind), preview

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .branding: BrandingSettings()
        case .kinds: BackdropKindScreen()
        case .editor(let k): BackdropEditor(kind: k)
        case .preview: BackdropShotPreview()
        }
    }

    static func steps(_ screen: String) -> [BackdropShotRoute] {
        switch screen {
        case "backdroprow": return [.branding]
        case "backdropkind": return [.branding, .kinds]
        case "backdroppicture", "backdroppicturecustom", "backdropsaving": return [.branding, .kinds, .editor(.picture)]
        case "backdropvideo": return [.branding, .kinds, .editor(.video)]
        case "backdroplive": return [.branding, .kinds, .editor(.live)]
        case "backdroppreview": return [.branding, .kinds, .editor(.picture), .preview]
        default: return []
        }
    }
}

struct BackdropShotPreview: View {
    @EnvironmentObject var model: AppModel
    var body: some View { BackdropPreviewScreen(backdrop: model.config.backdrop) }
}
