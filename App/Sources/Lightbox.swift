import SwiftUI
import BelfryCore

// Photos as big as possible (web dabedd9 / 9768c93): swipe through a message's photos, pinch or
// double-tap to zoom, drag down or ✕ to close.

struct Lightbox: Identifiable, Equatable {
    let urls: [String]
    let index: Int
    /// One tap closes it (a profile's picture, UI-97); two still zoom.
    var tapCloses = false
    var id: String { urls.joined() + "#\(index)" }
}

/// The one picture viewer's frame (UI-103, Xavier 22 Dec; board ui/viewer): black; ✕ top left (a
/// swipe down closes too); "2 of 4"; Save top right (into Photos; it locks and shows a tick);
/// swipe left or right; FOOT bottom left. Used for a channel's pictures (LightboxView) and a
/// direct message's (DmPictureViewer).
struct PictureViewerFrame<Page: View, Foot: View>: View {
    @Environment(\.dismiss) private var dismiss
    let count: Int
    @Binding var page: Int
    var zoomed = false
    /// One tap closes it (a profile's picture, UI-97); no Save, no counter needed there.
    var tapCloses = false
    /// The picture on screen once it is loaded: Save is offered then.
    let current: () -> UIImage?
    @ViewBuilder let pageView: (Int) -> Page
    @ViewBuilder let foot: () -> Foot
    @State private var drag: CGFloat = 0
    @State private var saved = Set<Int>()

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.6, abs(drag) / 600)).ignoresSafeArea()
            TabView(selection: $page) {
                ForEach(0..<max(count, 1), id: \.self) { i in pageView(i).tag(i) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: drag)
            .onTapGesture { if tapCloses, !zoomed { dismiss() } }
            .simultaneousGesture(zoomed ? nil : DragGesture(minimumDistance: 20)
                .onChanged { v in if abs(v.translation.height) > abs(v.translation.width) { drag = v.translation.height } }
                .onEnded { v in
                    if abs(v.translation.height) > 140 || abs(v.predictedEndTranslation.height) > 400 { dismiss() } else { withAnimation(.snappy) { drag = 0 } }
                })
            VStack(spacing: 0) {
                ZStack {
                    // "2 of 4" for any set of pictures, never the page dots
                    if count > 1 {
                        Text("\(page + 1) of \(count)").font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                            .accessibilityIdentifier("lightbox-counter")
                            .allowsHitTesting(false)
                    }
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                        }
                        .glassButton().tint(.white)
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("lightbox-close")
                        Spacer()
                        if !tapCloses {
                            let done = saved.contains(page)
                            Button {
                                guard !done, let img = current() else { return }
                                UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                saved.insert(page)
                            } label: {
                                Image(systemName: done ? "checkmark" : "square.and.arrow.down").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                            }
                            .glassButton().tint(.white)
                            .disabled(done || current() == nil)
                            .accessibilityLabel(done ? "Saved to Photos" : "Save the picture")
                            .accessibilityIdentifier("lightbox-save")
                        }
                    }
                }
                .frame(height: 44)
                .padding(.horizontal, 16).padding(.top, 8)
                Spacer(minLength: 0)
                HStack { foot(); Spacer(minLength: 0) }
                    .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .offset(y: drag)
        }
        .statusBarHidden()
        // over black: the glass and what is on it read light, whatever the phone's appearance
        .environment(\.colorScheme, .dark)
    }
}

struct LightboxView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let box: Lightbox
    /// "Go to the message ›": closes the viewer, then opens the post there; nil: not offered.
    var go: ((MediaSource) -> Void)? = nil
    @State private var page = 0
    @State private var zoomed = false

    var body: some View {
        PictureViewerFrame(count: box.urls.count, page: $page, zoomed: zoomed, tapCloses: box.tapCloses,
                           current: { box.urls.indices.contains(page) ? ImageCache.shared.cached(box.urls[page]) : nil }) { i in
            ZoomablePhoto(url: box.urls.indices.contains(i) ? URL(string: box.urls[i]) : nil, zoomed: $zoomed)
        } foot: {
            if !box.tapCloses, box.urls.indices.contains(page), let s = model.derive.mediaSource(box.urls[page]) {
                PictureViewerFoot(by: s.by, at: s.at, go: goTo(s))
            }
        }
        .onAppear { page = box.index }
    }

    private func goTo(_ s: MediaSource) -> (() -> Void)? {
        guard let go else { return nil }
        return {
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { go(s) }
        }
    }
}

/// Bottom left of the viewer: the face, who posted it and when, and "Go to the message ›".
struct PictureViewerFoot: View {
    @EnvironmentObject var model: AppModel
    let by: String
    let at: Int
    var go: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Avatar(pubkey: by, size: 28)
                Text(by == model.me ? "You" : model.name(by)).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text(PictureViewerFoot.when(at))
                    .font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lightbox-who")
            if let go {
                Button(action: go) {
                    HStack(spacing: 4) {
                        Text("Go to the message")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lightbox-go")
            }
        }
    }

    /// "Today 9:40", "Yesterday 17:05", "Fri 25 Dec, 9:40".
    static func when(_ at: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(at))
        let time = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return "Today " + time }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday " + time }
        return TodoFormat.day(at) + ", " + time
    }
}

struct ZoomablePhoto: View {
    let url: URL?
    @Binding var zoomed: Bool
    @State private var scale: CGFloat = 1
    @State private var last: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        CachedImage(url: url) { phase in
            switch phase {
            case .success(let img): img.resizable().scaledToFit()
            case .failure: Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
            default: ProgressView().tint(.white)
            }
        }
        .scaleEffect(scale)
        .offset(offset)
        .gesture(MagnifyGesture()
            .onChanged { v in scale = max(1, min(5, last * v.magnification)) }
            .onEnded { _ in last = scale; zoomed = scale > 1.01; if !zoomed { reset() } })
        .simultaneousGesture(zoomed ? DragGesture()
            .onChanged { v in offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) }
            .onEnded { _ in lastOffset = offset } : nil)
        .onTapGesture(count: 2) {
            withAnimation(.snappy) {
                if zoomed { reset() } else { scale = 2.5; last = 2.5; zoomed = true }
            }
        }
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(.isImage)
    }

    private func reset() {
        scale = 1; last = 1; offset = .zero; lastOffset = .zero; zoomed = false
    }
}
