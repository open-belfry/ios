import AVFoundation
import BelfryCore
import Combine
import CryptoKit
import SwiftUI
import UIKit

// A community's own backdrop drawn behind empty screens (UI-87, SPEC 19.81; boards
// branding/backdrop-phone, -phone-dark, -live-phone). The tall form on a phone, the wide one on an
// iPad; the form for the appearance on screen. A form is drawn aspect-fill anchored BOTTOM CENTRE
// ("tall ones keep the bottom and the middle"), with its veil (a black layer) over it.
//
// Never: a web view, the live page (`page.url` is never loaded: phones draw its picture), an SVG
// (no native renderer: the plain background), anything from a host that isn't the belfry's own
// (`BelfryConfig.backdrop` already dropped it). With any kind other than `drawing` none of
// Belfry's own drawing is drawn; this app draws no pencil town, network or faces behind its
// screens at all, so `drawing` and `none` both leave the plain system background.

extension Backdrop {
    /// Something is drawn behind empty screens on this device (a picture, a still or a video).
    var drawnHere: Bool { hasPicture && kind != .svg }
}

/// The backdrop behind a screen, full bleed (put it in a `.background { }` and let it ignore the
/// safe area: it is a decoration, nothing is measured from it).
struct BackdropLayer: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let b = model.config.backdrop
        let tall = UIDevice.current.userInterfaceIdiom != .pad
        ZStack {
            if b.drawnHere, let f = b.form(dark: scheme == .dark, tall: tall) {
                if f.isVideo {
                    BackdropVideoForm(form: f, still: b.fallback, playing: !reduceMotion && !lowPower && !model.isDemo)
                } else {
                    BackdropPicture(url: f.url, veil: f.veil)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

/// A picture as a backdrop form: aspect-fill, bottom centre, its veil over it. LOCAL: a picture
/// just picked (the editor), drawn before the cached copy of its address.
struct BackdropPicture: View {
    let url: String
    var veil: Double = 0
    var local: UIImage?

    var body: some View {
        Color.clear
            .overlay(alignment: .bottom) { picture }
            .clipped()
            .overlay { if veil > 0 { Color.black.opacity(veil) } }
    }

    @ViewBuilder private var picture: some View {
        if let local {
            Image(uiImage: local).resizable().scaledToFill()
        } else {
            CachedImage(url: URL(string: url)) { phase in
                if case .success(let img) = phase { img.resizable().scaledToFill() } else { Color.clear }
            }
        }
    }
}

/// A video form: muted, looping (AVPlayerLooper), from a copy kept on the phone. The still shows
/// under reduced motion and low power, while the copy is fetched, and when this phone can't play
/// the file (WebM).
struct BackdropVideoForm: View {
    let form: BackdropForm
    let still: BackdropFile?
    let playing: Bool
    @State private var file: URL?

    var body: some View {
        ZStack {
            if let still { BackdropPicture(url: still.url) }
            if playing, let file {
                LoopingVideo(file: file, natural: CGSize(width: form.file.w ?? 0, height: form.file.h ?? 0))
            }
        }
        .overlay { if form.veil > 0 { Color.black.opacity(form.veil) } }
        .task(id: form.file.sha256) {
            guard playing, form.file.type == "video/mp4" else { return }
            file = await BackdropFiles.shared.local(form.file)
        }
    }
}

/// The backdrop's videos kept on the phone (Caches/backdrop/<sha256>.mp4), fetched once and
/// checked against their sha256: a backdrop opens at once, offline too.
final class BackdropFiles: @unchecked Sendable {
    static let shared = BackdropFiles()
    private let dir: URL
    private let lock = NSLock()
    private var inflight = [String: Task<URL?, Never>]()

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("backdrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func path(_ f: BackdropFile) -> URL { dir.appendingPathComponent(f.sha256 + (f.type == "video/webm" ? ".webm" : ".mp4")) }

    /// Keeps DATA as F's copy (a video just uploaded from this phone).
    func put(_ f: BackdropFile, _ data: Data) { try? data.write(to: path(f), options: .atomic) }

    func local(_ f: BackdropFile) async -> URL? {
        let to = path(f)
        if FileManager.default.fileExists(atPath: to.path) { return to }
        lock.lock()
        if let t = inflight[f.sha256] { lock.unlock(); return await t.value }
        let t = Task.detached(priority: .utility) { () -> URL? in
            guard let u = URL(string: f.url), u.scheme == "https",
                  let (tmp, resp) = try? await URLSession.shared.download(from: u),
                  ((resp as? HTTPURLResponse)?.statusCode ?? 200) < 400,
                  let data = try? Data(contentsOf: tmp, options: .mappedIfSafe) else { return nil }
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == f.sha256 else { return nil }
            try? FileManager.default.removeItem(at: to)
            do { try FileManager.default.moveItem(at: tmp, to: to) } catch { return nil }
            return to
        }
        inflight[f.sha256] = t
        lock.unlock()
        let got = await t.value
        lock.lock(); inflight[f.sha256] = nil; lock.unlock()
        return got
    }
}

/// A local video file playing muted in a loop, aspect-fill anchored bottom centre.
struct LoopingVideo: UIViewRepresentable {
    let file: URL
    let natural: CGSize

    func makeUIView(context: Context) -> LoopingVideoView { LoopingVideoView() }

    func updateUIView(_ v: LoopingVideoView, context: Context) {
        v.natural = natural
        v.play(file)
    }

    static func dismantleUIView(_ v: LoopingVideoView, coordinator: ()) { v.stop() }
}

final class LoopingVideoView: UIView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var file: URL?
    var natural: CGSize = .zero { didSet { if natural != oldValue { setNeedsLayout() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func play(_ url: URL) {
        guard url != file else { return }
        stop()
        file = url
        let p = AVQueuePlayer()
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
        player = p
        playerLayer.player = p
        p.play()
    }

    func stop() {
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player = nil
        playerLayer.player = nil
        file = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        if natural.width > 0, natural.height > 0, b.width > 0, b.height > 0 {
            // cover, the bottom and the middle kept
            let k = max(b.width / natural.width, b.height / natural.height)
            let w = natural.width * k, h = natural.height * k
            playerLayer.frame = CGRect(x: (b.width - w) / 2, y: b.height - h, width: w, height: h)
        } else {
            playerLayer.frame = b
        }
        CATransaction.commit()
    }
}
