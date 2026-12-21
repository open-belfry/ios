import BelfryCore
import SwiftUI

// A channel's or group's Files (CH-122; Xavier, 21 Dec, on his own phone: pictures of every shape
// in a loose grid, the drop box link as the first big row). Chips All · Images · Files; the images
// are a grid of equal squares cropped to fill, edge to edge with a hairline between them, newest
// first; one opens large and a swipe left or right goes through them in the same order. "New drop
// box link" and the links that still work are in the title bar's ⋯.

enum FilesFilter: String, CaseIterable, Hashable {
    case all, images, files
    var title: String { self == .all ? "All" : self == .images ? "Images" : "Files" }
}

struct FilesScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var filter = FilesFilter.all
    @State private var drop = false
    @State private var links = false

    static let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: 3)

    var body: some View {
        let d = model.derive
        let files = d.files(id)
        let images = files.filter(\.isImage)
        let others = files.filter { !$0.isImage }
        let live = d.dropLinks(id, now: .now)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                FilterChipRow(chips: FilesFilter.allCases.map { (key: $0, title: $0.title, id: "files-chip-" + $0.rawValue) }, picked: $filter)
                    .padding(.vertical, 10)
                if filter != .files, !images.isEmpty {
                    LazyVGrid(columns: FilesScreen.columns, spacing: 1) {
                        ForEach(images, id: \.url) { m in
                            Color.secondary.opacity(0.12).aspectRatio(1, contentMode: .fit)
                                .overlay { MediaThumb(media: m, all: images) }
                                .clipped()
                                .contentShape(Rectangle())
                        }
                    }
                    .accessibilityIdentifier("files-grid")
                }
                if filter != .images, !others.isEmpty {
                    if filter == .all, !images.isEmpty {
                        Text("FILES").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(others, id: \.url) { m in
                        MediaView(media: m).padding(.horizontal, 16).padding(.vertical, 8)
                        Divider().padding(.leading, 16)
                    }
                }
                if let words = empty(images: images.count, others: others.count) {
                    Text(words).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 24)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !model.locked(id) {
                        Button { hideKeyboard(); drop = true } label: { Label("New drop box link", systemImage: "tray.and.arrow.down") }
                    }
                    if !live.isEmpty {
                        Button { hideKeyboard(); links = true } label: { Label("Drop box links (\(live.count))", systemImage: "link") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
                .accessibilityIdentifier("files-more")
            }
        }
        .sheet(isPresented: $drop) { DropLinkSheet(id: id) }
        .sheet(isPresented: $links) { DropLinksSheet(id: id) }
        .onAppear { if model.launch.screen == "filesimages" { filter = .images } }
    }

    private func empty(images: Int, others: Int) -> String? {
        switch filter {
        case .all: return images + others == 0 ? "No pictures or files here yet." : nil
        case .images: return images == 0 ? "No pictures here yet." : nil
        case .files: return others == 0 ? "No files here yet." : nil
        }
    }
}

/// The drop box links that still work: who may use each, until when, and End for my own.
struct DropLinksSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        let d = model.derive
        let live = d.dropLinks(id, now: .now)
        NavigationStack {
            List {
                if live.isEmpty { Text("No drop box link works now.").foregroundStyle(.secondary) }
                ForEach(live) { l in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Links.shown(d.dropURL(l.token), max: 60)).font(.subheadline).lineLimit(1).truncationMode(.middle)
                            Text("\(l.login ? "Signed-in people" : "Anyone") · until \(Date(timeIntervalSince1970: TimeInterval(l.expires)).formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        ShareLink(item: d.dropURL(l.token)) { Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Share the link")
                        if l.author == model.me && !model.locked(id) {
                            BusyButton("End", role: .destructive) { model.endDropLink(l) }.font(.subheadline).buttonStyle(.borderless)
                        }
                    }
                }
            }
            .navigationTitle("Drop box links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
