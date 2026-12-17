import BelfryCore
import Foundation
import UIKit

// A community's own backdrop (UI-87, SPEC 19.81; server docs/branding.md §2; Branding canvas
// boards branding/backdrop-*). Stewards change it in Belfry settings › Branding › Backdrop.
//
// Offline first: the backdrop lives in the stored belfry.json copy (`config`, `branding.backdrop`),
// so it is drawn at once at start; pictures go through `CachedImage`, videos through
// `BackdropFiles`. Saving uploads each file to the belfry's Blossom when it is picked (the photo
// upload), then `POST /api/v1/backdrop` with the whole state (a signed call with a client_id, as
// Branding's own save: it needs its answer). The demo never calls the network.

extension AppModel {
    /// Keeps B as the belfry's backdrop (the stored copy too).
    func setBackdrop(_ b: Backdrop) {
        var br = config.branding ?? Branding()
        br.backdrop = b
        config.branding = br
        if let engine, !engine.localOnly { engine.db.set("config", config) }
        version += 1
    }

    /// Uploads DATA to the belfry's Blossom (the demo keeps it on the phone under a made-up
    /// address on the demo belfry's Blossom). IMAGE: drawn at once under that address.
    func uploadBackdropFile(_ data: Data, name: String, mime: String, image: UIImage? = nil,
                            progress: ((Int64, Int64) -> Void)? = nil) async throws -> BackdropFile {
        let sha = Crypto.sha256(data).hex
        let ext = BackdropUpload.ext(mime)
        let size = image.map { (Int($0.size.width * $0.scale), Int($0.size.height * $0.scale)) }
        var url = config.blossom + "/" + sha + ext
        if let engine, !engine.localOnly {
            url = try await engine.upload(data, name: name, mime: mime, sha: sha, progress: progress)
        } else {
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        if let image { ImageCache.shared.put(url, image) }
        let f = BackdropFile(url: url, sha256: sha, type: mime, size: data.count, w: size?.0, h: size?.1, name: name)
        if mime.hasPrefix("video/") { BackdropFiles.shared.put(f, data) }
        return f
    }

    /// Saves the whole state; answers the backdrop as the belfry has it now.
    func saveBackdrop(kind: BackdropKind, own: [BackdropSlot: BackdropFile], fallback: BackdropFile?, page: BackdropFile?) async throws -> Backdrop {
        if let engine, !engine.localOnly {
            let body = Backdrop.saveBody(kind: kind, own: own.mapValues(\.sha256), fallback: fallback?.sha256, page: page?.sha256,
                                         pageName: page?.name, clientId: UUID().uuidString.lowercased())
            let saved = try await api.saveBackdrop(body)
            setBackdrop(saved)
            await revalidateConfig(force: true)
            return saved
        }
        // the demo: the server's own rule, on the phone
        try? await Task.sleep(nanoseconds: launch.screen == "backdropsaving" ? 120_000_000_000 : 600_000_000)
        let b = AppModel.localBackdrop(kind: kind, own: own, fallback: fallback, page: page, by: me)
        setBackdrop(b)
        return b
    }

    /// A backdrop as the server would answer it (the demo, and the editor's preview).
    static func localBackdrop(kind: BackdropKind, own: [BackdropSlot: BackdropFile], fallback: BackdropFile?, page: BackdropFile?, by: String?) -> Backdrop {
        guard kind.hasFiles else { return Backdrop(kind: kind, by: by, at: Int.now) }
        var shown = own
        if kind == .live { shown = fallback.map { [.lightWide: $0] } ?? [:] }
        var p = page
        if p != nil { p?.url = "" } // never an address to load
        return Backdrop(kind: kind, by: by, at: Int.now, forms: Backdrop.fill(shown),
                        fallback: kind == .video || kind == .live ? fallback : nil, page: kind == .live ? p : nil)
    }

    // ---- the demo's backdrop (screens `backdrop…`) ----------------------------------------------

    /// The demo belfry's backdrop for screen S: a valley drawn on the phone, put in the image cache
    /// under the demo Blossom's addresses (no network).
    static func demoBackdrop(screen s: String, me: String) -> Backdrop {
        let blossom = "https://blossom.demo.belfry.sh/"
        let day = Int.now - 86_400
        func pic(_ name: String, _ img: UIImage, _ type: String = "image/jpeg") -> BackdropFile {
            let sha = Crypto.sha256(name).hex
            let url = blossom + sha + ".jpg"
            ImageCache.shared.put(url, img)
            return BackdropFile(url: url, sha256: sha, type: type, size: 812_345, w: Int(img.size.width), h: Int(img.size.height))
        }
        let wide = pic("valley-wide", DemoValley.draw(dark: false, size: CGSize(width: 1600, height: 1000)))
        switch s {
        case "backdroplive", "backdroplivechannel":
            let still = pic("valley-still", DemoValley.draw(dark: false, size: CGSize(width: 1600, height: 1000)))
            let page = BackdropFile(url: "", sha256: Crypto.sha256("valley-live").hex, type: "text/html", size: 14_000, name: "valley-live.html")
            return Backdrop(kind: .live, by: me, at: day, forms: Backdrop.fill([.lightWide: still]), fallback: still, page: page)
        case "backdropvideo":
            let video = BackdropFile(url: blossom + Crypto.sha256("valley-video").hex + ".mp4", sha256: Crypto.sha256("valley-video").hex,
                                     type: "video/mp4", size: 14_200_000, w: 1920, h: 1080, name: "valley.mp4")
            return Backdrop(kind: .video, by: me, at: day, forms: Backdrop.fill([.lightWide: video]), fallback: wide)
        case "backdroppicturecustom":
            let dark = pic("valley-dark-tall", DemoValley.draw(dark: true, size: CGSize(width: 900, height: 1600)))
            return Backdrop(kind: .picture, by: me, at: day, forms: Backdrop.fill([.lightWide: wide, .darkTall: dark]))
        default:
            return Backdrop(kind: .picture, by: me, at: day, forms: Backdrop.fill([.lightWide: wide]))
        }
    }
}

/// Reading and preparing the files a steward picks.
enum BackdropUpload {
    static func ext(_ mime: String) -> String {
        switch mime {
        case "image/png": return ".png"
        case "image/webp": return ".webp"
        case "image/svg+xml": return ".svg"
        case "video/mp4": return ".mp4"
        case "video/webm": return ".webm"
        case "text/html": return ".html"
        default: return ".jpg"
        }
    }

    /// A picked picture as JPEG, at most 2400 points on its longer side and 5 MB.
    static func jpeg(_ img: UIImage) -> Data? {
        let r = img.resizedToFit(2400)
        for q in [0.85, 0.7, 0.55] as [CGFloat] {
            if let d = r.jpegData(compressionQuality: q), d.count <= BackdropKind.picture.maxBytes { return d }
        }
        return nil
    }
}

/// The demo's valley: a sky, three ranges of hills and a river, by day or by night.
enum DemoValley {
    static func draw(dark: Bool, size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let w = size.width, h = size.height
            let sky: [UIColor] = dark
                ? [UIColor(red: 0.05, green: 0.07, blue: 0.16, alpha: 1), UIColor(red: 0.16, green: 0.2, blue: 0.34, alpha: 1)]
                : [UIColor(red: 0.62, green: 0.8, blue: 0.95, alpha: 1), UIColor(red: 0.98, green: 0.9, blue: 0.78, alpha: 1)]
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sky.map(\.cgColor) as CFArray, locations: [0, 1]) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h * 0.7), options: [.drawsAfterEndLocation])
            }
            // the sun, or the moon
            (dark ? UIColor(white: 0.95, alpha: 1) : UIColor(red: 1, green: 0.85, blue: 0.55, alpha: 1)).setFill()
            c.fillEllipse(in: CGRect(x: w * 0.68, y: h * 0.18, width: min(w, h) * 0.12, height: min(w, h) * 0.12))
            let hills: [(CGFloat, CGFloat, UIColor)] = dark
                ? [(0.52, 0.08, UIColor(red: 0.13, green: 0.17, blue: 0.24, alpha: 1)), (0.64, 0.07, UIColor(red: 0.09, green: 0.13, blue: 0.16, alpha: 1)),
                   (0.78, 0.05, UIColor(red: 0.06, green: 0.09, blue: 0.1, alpha: 1))]
                : [(0.52, 0.08, UIColor(red: 0.55, green: 0.68, blue: 0.72, alpha: 1)), (0.64, 0.07, UIColor(red: 0.42, green: 0.6, blue: 0.42, alpha: 1)),
                   (0.78, 0.05, UIColor(red: 0.3, green: 0.47, blue: 0.3, alpha: 1))]
            for (k, (top, amp, color)) in hills.enumerated() {
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 0, y: h))
                let steps = 24
                for i in 0...steps {
                    let x = w * CGFloat(i) / CGFloat(steps)
                    let y = h * (top + amp * sin(CGFloat(i) * 0.55 + CGFloat(k) * 1.7))
                    p.addLine(to: CGPoint(x: x, y: y))
                }
                p.addLine(to: CGPoint(x: w, y: h))
                p.close()
                color.setFill()
                p.fill()
            }
            // the river, from the middle down to the bottom (the part a cut keeps)
            let r = UIBezierPath()
            r.move(to: CGPoint(x: w * 0.47, y: h * 0.8))
            r.addCurve(to: CGPoint(x: w * 0.38, y: h), controlPoint1: CGPoint(x: w * 0.58, y: h * 0.88), controlPoint2: CGPoint(x: w * 0.3, y: h * 0.92))
            r.addLine(to: CGPoint(x: w * 0.6, y: h))
            r.addCurve(to: CGPoint(x: w * 0.5, y: h * 0.8), controlPoint1: CGPoint(x: w * 0.46, y: h * 0.92), controlPoint2: CGPoint(x: w * 0.64, y: h * 0.88))
            r.close()
            (dark ? UIColor(red: 0.22, green: 0.3, blue: 0.45, alpha: 1) : UIColor(red: 0.55, green: 0.75, blue: 0.9, alpha: 1)).setFill()
            r.fill()
        }
    }
}
