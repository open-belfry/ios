import Foundation

// A community's own backdrop (UI-87, SPEC 19.81; server docs/branding.md §2). What the apps read:
// belfry.json `branding.backdrop` = `GET /api/v1/backdrop` = `GET /api/v1/branding` `backdrop`. The
// server fills every form (light/dark × wide/tall), so every app draws the same thing: a form made
// from another is `auto`, says `from` which, and carries a `veil` (a black layer of that opacity).
// Saved by a steward: the files go to the belfry's Blossom first (the photo upload), then
// `POST /api/v1/backdrop` with the whole state.
//
// Phones never run a live page (no web view, `page.url` is never loaded): they draw the forms,
// which for `live` are its fallback picture. An SVG is drawn only as a picture, never in a web
// view (this app has no SVG renderer: it shows the plain background, SPEC 19.81).

public enum BackdropKind: String, Codable, CaseIterable, Sendable {
    case drawing, none, picture, video, svg, live

    /// Kinds that carry files (the four forms).
    public var hasFiles: Bool { self != .drawing && self != .none }

    /// The types each kind's forms may have (the server checks the first bytes; this is what we draw).
    var formTypes: Set<String> {
        switch self {
        case .picture, .live: return BackdropKind.imageTypes
        case .video: return ["video/mp4", "video/webm"]
        case .svg: return ["image/svg+xml"]
        case .drawing, .none: return []
        }
    }

    static let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/webp"]

    /// The words of the Backdrop screen (board branding/backdrop-kind).
    public var title: String {
        switch self {
        case .drawing: return "Belfry's drawing"
        case .none: return "None"
        case .picture: return "Picture"
        case .video: return "Video"
        case .svg: return "Drawing (SVG)"
        case .live: return "Live page"
        }
    }

    public var line: String {
        switch self {
        case .drawing: return "The pencil belfry and its town · default"
        case .none: return "A plain background"
        case .picture: return "JPEG, PNG or WebP"
        case .video: return "MP4 or WebM, plays muted, loops"
        case .svg: return "Sharp at any size, may move"
        case .live: return "A web page that reacts to what happens here"
        }
    }

    public var symbol: String {
        switch self {
        case .drawing: return "pencil.and.scribble"
        case .none: return "square.dashed"
        case .picture: return "photo"
        case .video: return "video"
        case .svg: return "scribble.variable"
        case .live: return "globe"
        }
    }

    /// The most bytes a file of this kind may have (docs/branding.md §2.1).
    public var maxBytes: Int {
        switch self {
        case .picture: return 5 * 1024 * 1024
        case .video: return 20 * 1024 * 1024
        case .svg, .live: return 1024 * 1024
        case .drawing, .none: return 0
        }
    }
}

/// One of the four forms: `light.wide`, `light.tall`, `dark.wide`, `dark.tall`.
public enum BackdropSlot: String, Codable, CaseIterable, Sendable, Identifiable {
    case lightWide = "light.wide", lightTall = "light.tall", darkWide = "dark.wide", darkTall = "dark.tall"

    public var id: String { rawValue }
    public var dark: Bool { self == .darkWide || self == .darkTall }
    public var tall: Bool { self == .lightTall || self == .darkTall }
    public var mode: String { dark ? "dark" : "light" }
    public var shape: String { tall ? "tall" : "wide" }

    public init(dark: Bool, tall: Bool) {
        self = dark ? (tall ? .darkTall : .darkWide) : (tall ? .lightTall : .lightWide)
    }

    /// "Light · tall" (the tiles of board branding/backdrop-picture).
    public var words: String { (dark ? "Dark" : "Light") + " · " + shape }

    /// Where the server takes a missing form from, in order: the same form, the same mode's other
    /// form, the other mode's same form, the other mode's other form (docs/branding.md §2.2).
    public var fillOrder: [BackdropSlot] {
        [self, BackdropSlot(dark: dark, tall: !tall), BackdropSlot(dark: !dark, tall: tall), BackdropSlot(dark: !dark, tall: !tall)]
    }
}

/// A file on the belfry's Blossom (a form as uploaded, the fallback, the page).
public struct BackdropFile: Codable, Hashable, Sendable {
    public var url: String
    public var sha256: String
    public var type: String
    public var size: Int
    public var w: Int?
    public var h: Int?
    /// The page's file name (live only); never a path.
    public var name: String?

    public init(url: String, sha256: String, type: String, size: Int = 0, w: Int? = nil, h: Int? = nil, name: String? = nil) {
        self.url = url; self.sha256 = sha256; self.type = type; self.size = size; self.w = w; self.h = h; self.name = name
    }

    static func parse(_ v: Any?, types: Set<String>?, named: Bool = false) -> BackdropFile? {
        guard let o = v as? [String: Any], let url = o["url"] as? String, Rx("^https://[^\\s\"<>]+$").test(url),
              let sha = (o["sha256"] as? String)?.lowercased(), isHex64(sha),
              let type = (o["type"] as? String)?.lowercased() else { return nil }
        if let types, !types.contains(type) { return nil }
        func int(_ k: String) -> Int? { (o[k] as? NSNumber).map { $0.intValue }.flatMap { $0 > 0 ? $0 : nil } }
        var name: String?
        if named {
            guard let n = Backdrop.cleanName(o["name"] as? String) else { return nil }
            name = n
        }
        return BackdropFile(url: url, sha256: sha, type: type, size: int("size") ?? 0, w: int("w"), h: int("h"), name: name)
    }
}

/// A form as the apps draw it: the file, whether it was made from another (`auto`, `from`), and
/// the black layer over it (`veil`, 0…1). A cut form (wide used tall, or the reverse) is drawn
/// aspect-fill, anchored bottom centre.
public struct BackdropForm: Codable, Hashable, Sendable {
    public var file: BackdropFile
    public var auto: Bool
    public var from: BackdropSlot?
    public var veil: Double

    public init(file: BackdropFile, auto: Bool = false, from: BackdropSlot? = nil, veil: Double = 0) {
        self.file = file; self.auto = auto; self.from = from; self.veil = veil
    }

    public var url: String { file.url }
    public var isVideo: Bool { file.type.hasPrefix("video/") }
    public var isSVG: Bool { file.type == "image/svg+xml" }
}

public struct Backdrop: Codable, Hashable, Sendable {
    public var kind: BackdropKind
    /// The steward who set it (a key: shown as their name, never as text).
    public var by: String?
    public var at: Int?
    public var forms: [BackdropSlot: BackdropForm]
    /// The still (video) or the picture phones show (live).
    public var fallback: BackdropFile?
    /// The live page (never loaded on a phone; its name and date are shown to stewards).
    public var page: BackdropFile?

    public init(kind: BackdropKind, by: String? = nil, at: Int? = nil, forms: [BackdropSlot: BackdropForm] = [:], fallback: BackdropFile? = nil, page: BackdropFile? = nil) {
        self.kind = kind; self.by = by; self.at = at; self.forms = forms; self.fallback = fallback; self.page = page
    }

    public static let drawing = Backdrop(kind: .drawing)

    /// Belfry's own drawing is drawn only with `drawing`; any other kind draws none of it (no town,
    /// network, lit windows or faces: docs/branding.md §2.7).
    public var drawsBelfry: Bool { kind == .drawing }
    /// Something of the community's own is drawn (a picture, a video, a still).
    public var hasPicture: Bool { kind.hasFiles && forms.count == 4 }

    public func form(_ slot: BackdropSlot) -> BackdropForm? { forms[slot] }

    /// The form a screen draws: the tall one on a phone, the wide one otherwise.
    public func form(dark: Bool, tall: Bool) -> BackdropForm? { forms[BackdropSlot(dark: dark, tall: tall)] }

    /// The files the steward uploaded (the forms that are not `auto`).
    public var own: [BackdropSlot: BackdropFile] {
        var out = [BackdropSlot: BackdropFile]()
        for (s, f) in forms where !f.auto { out[s] = f.file }
        return out
    }

    /// A page's file name: the last part, at most 100 characters, nothing that is not printable.
    public static func cleanName(_ s: String?) -> String? {
        guard let s else { return nil }
        let last = s.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let clean = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(100))
    }

    // ---- reading ---------------------------------------------------------------------------------

    /// The answer's `backdrop` object; nil when there is none. A kind with files that misses a part
    /// (a form, the fallback of a video or live page, the page of a live one) or names a file of
    /// the wrong type reads as `drawing`: never half of one (docs/branding.md §2.3).
    public static func parse(_ v: Any?) -> Backdrop? {
        guard let o = v as? [String: Any] else { return nil }
        let by = (o["by"] as? String).flatMap { isHex64($0.lowercased()) ? $0.lowercased() : nil }
        let at = (o["at"] as? NSNumber).map { $0.intValue }.flatMap { $0 > 0 ? $0 : nil }
        guard let kind = (o["kind"] as? String).flatMap(BackdropKind.init(rawValue:)) else { return Backdrop(kind: .drawing, by: by, at: at) }
        guard kind.hasFiles else { return Backdrop(kind: kind, by: by, at: at) }
        let half = Backdrop(kind: .drawing, by: by, at: at)
        var forms = [BackdropSlot: BackdropForm]()
        for slot in BackdropSlot.allCases {
            let f = (o[slot.mode] as? [String: Any])?[slot.shape] as? [String: Any]
            guard let f, let file = BackdropFile.parse(f, types: kind.formTypes) else { return half }
            let auto = f["auto"] as? Bool ?? false
            let from = (f["from"] as? String).flatMap(BackdropSlot.init(rawValue:))
            let veil = min(1, max(0, (f["veil"] as? NSNumber)?.doubleValue ?? 0))
            forms[slot] = BackdropForm(file: file, auto: auto, from: auto ? from : nil, veil: veil)
        }
        var b = Backdrop(kind: kind, by: by, at: at, forms: forms)
        if kind == .video || kind == .live {
            guard let fb = BackdropFile.parse(o["fallback"], types: BackdropKind.imageTypes) else { return half }
            b.fallback = fb
        }
        if kind == .live {
            guard let p = BackdropFile.parse(o["page"], types: ["text/html"], named: true) else { return half }
            b.page = p
        }
        return b
    }

    /// Only what comes from this belfry's own names (its domain, its Blossom, their subdomains) is
    /// ever drawn: a form or a fallback anywhere else makes the whole backdrop `drawing`.
    public func safe(_ isOwnURL: (String) -> Bool) -> Backdrop {
        guard kind.hasFiles else { return self }
        let urls = forms.values.map(\.url) + [fallback?.url].compactMap { $0 }
        return urls.allSatisfy(isOwnURL) ? self : Backdrop(kind: .drawing, by: by, at: at)
    }

    // ---- the auto forms (the server's rule, for the editor's tiles and preview) -----------------

    /// The four forms made from OWN (what the steward uploaded), as the server fills them: a
    /// missing form takes the first of `fillOrder` that is there; a light file used in dark mode
    /// gets a veil of 0.45, a dark one in light mode none (never lightened).
    public static func fill(_ own: [BackdropSlot: BackdropFile]) -> [BackdropSlot: BackdropForm] {
        var out = [BackdropSlot: BackdropForm]()
        for slot in BackdropSlot.allCases {
            if let f = own[slot] { out[slot] = BackdropForm(file: f); continue }
            guard let from = slot.fillOrder.first(where: { own[$0] != nil }), let f = own[from] else { continue }
            out[slot] = BackdropForm(file: f, auto: true, from: from, veil: slot.dark && !from.dark ? darkVeil : 0)
        }
        return out
    }

    public static let darkVeil = 0.45

    // ---- saving ----------------------------------------------------------------------------------

    /// `POST /api/v1/backdrop`'s body: the whole state, `{"sha256"}` per uploaded form and `null`
    /// for an auto one; `fallback` for video and live, `page` (+ its name) for live.
    public static func saveBody(kind: BackdropKind, own: [BackdropSlot: String], fallback: String? = nil, page: String? = nil,
                                pageName: String? = nil, clientId: String? = nil) -> [String: Any] {
        var body: [String: Any] = ["kind": kind.rawValue]
        if kind.hasFiles {
            for mode in ["light", "dark"] {
                var m = [String: Any]()
                for shape in ["wide", "tall"] {
                    let slot = BackdropSlot(rawValue: mode + "." + shape)!
                    m[shape] = own[slot].map { ["sha256": $0] as Any } ?? NSNull()
                }
                body[mode] = m
            }
            if kind == .video || kind == .live { body["fallback"] = fallback.map { ["sha256": $0] as Any } ?? NSNull() }
            if kind == .live {
                var p: [String: Any] = [:]
                if let page { p["sha256"] = page }
                if let n = cleanName(pageName) { p["name"] = n }
                body["page"] = page == nil ? NSNull() as Any : p as Any
            }
        }
        if let clientId { body["client_id"] = clientId }
        return body
    }

    /// What is missing before Save can work (nil = nothing): a picture, video or drawing needs at
    /// least one form; a video its still; a live page its file and the picture phones show (its
    /// forms are that picture: docs/branding.md §2.3).
    public static func missing(kind: BackdropKind, own: [BackdropSlot: String], fallback: String?, page: String?) -> String? {
        switch kind {
        case .drawing, .none: return nil
        case .picture: return own.isEmpty ? "Add a picture first." : nil
        case .svg: return own.isEmpty ? "Add a drawing first." : nil
        case .video: return own.isEmpty ? "Add a video first." : fallback == nil ? "Add a still first." : nil
        case .live: return page == nil ? "Add the page first." : fallback == nil ? "Add the picture phones show first." : nil
        }
    }
}

/// The fixed words for the backdrop's answers and screens.
public enum BackdropWords {
    /// The API's errors (docs/branding.md §2.4) as plain sentences; the server's text is never shown.
    public static let errors = [
        "invalid": "Something in the backdrop was not right. Pick the files again.",
        "invalid_json": "Something in the backdrop was not right. Pick the files again.",
        "unauthorized": "Your session was not accepted. Sign in again.",
        "not_admin": "Only stewards of the belfry can change its backdrop.",
        "not_uploaded": "A file did not reach the belfry. Add it again.",
        "in_progress": "The backdrop is being saved already. Wait a moment.",
        "missing": "A part is missing: add a file (a video and a live page also need their picture).",
        "too_large": "A file is too big: pictures 5 MB, videos 20 MB, drawings and pages 1 MB.",
        "wrong_type": "A file is not of the right kind: JPEG, PNG or WebP; MP4 or WebM; SVG; HTML.",
        "unsafe_svg": "This drawing has parts a backdrop can't have (scripts, links or embedded pages).",
        "unsafe_page": "This page has parts a backdrop can't have (it may not refresh itself or load anything).",
        "blossom": "The belfry could not read the files just now. Try again.",
        "no_key": "This belfry has no key of its own yet.",
    ]

    /// The Backdrop row's line under Branding (board branding/backdrop-row): "Picture · light and dark".
    public static func summary(_ b: Backdrop?) -> String {
        guard let b else { return BackdropKind.drawing.title }
        switch b.kind {
        case .drawing, .none: return b.kind.title
        case .live: return "Live page" + (b.page?.name.map { " · " + $0 } ?? "")
        case .picture, .video, .svg: return b.kind.title + " · light and dark"
        }
    }

    /// "16 Dec · Sam Rivera": when, and who (a name, never a key).
    public static func uploaded(at: Int?, name: String?, calendar: Calendar = .current) -> String? {
        guard let at else { return nil }
        let day = SealedWords.date(at, calendar: calendar)
        guard let name, !name.isEmpty else { return day }
        return day + " · " + name
    }

    /// "Uploaded 16 Dec by Sam Rivera" (the editor's footer).
    public static func uploadedBy(at: Int?, name: String?, calendar: Calendar = .current) -> String? {
        guard let at else { return nil }
        let day = "Uploaded " + SealedWords.date(at, calendar: calendar)
        guard let name, !name.isEmpty else { return day }
        return day + " by " + name
    }

    /// "0:24"
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    public static let maxVideoSeconds = 30.0
}

extension BelfryConfig {
    /// URL is https on one of this belfry's own names, its Blossom's host, or a subdomain of them:
    /// the only places a backdrop is drawn from.
    public func isOwnURL(_ url: String) -> Bool {
        guard let c = URLComponents(string: url), c.scheme?.lowercased() == "https", c.user == nil, c.password == nil,
              let host = c.host?.lowercased(), !host.isEmpty else { return false }
        var names = ownDomains
        if let b = URLComponents(string: blossom)?.host?.lowercased(), !b.isEmpty { names.insert(b) }
        return names.contains { !$0.isEmpty && (host == $0 || host.hasSuffix("." + $0)) }
    }

    /// The backdrop this app draws: the branding's, kept to this belfry's own hosts; `drawing` when
    /// the belfry says nothing.
    public var backdrop: Backdrop { (branding?.backdrop ?? .drawing).safe(isOwnURL) }
}

extension BelfryAPI {
    /// `GET /api/v1/backdrop` (anyone).
    public func backdrop() async throws -> Backdrop {
        let a = try await plain(base + "/backdrop")
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BackdropWords.errors, "Could not read the backdrop.") }
        return Backdrop.parse(b) ?? .drawing
    }

    /// `POST /api/v1/backdrop` (a steward, NIP-98) with BODY from `Backdrop.saveBody`; answers the
    /// backdrop as saved.
    public func saveBackdrop(_ body: [String: Any]) async throws -> Backdrop {
        let a = try await signed(base + "/backdrop", method: "POST", json: body)
        guard a.ok, let b = a.body else { throw BelfryAPI.fail(a, BackdropWords.errors, "The backdrop could not be saved just now.") }
        return Backdrop.parse(b["backdrop"]) ?? .drawing
    }
}
