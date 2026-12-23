import BelfryCore
import SwiftUI

// A channel's or group's Files (CH-122; Xavier, 21 Dec, on his own phone: pictures of every shape
// in a loose grid, the drop box link as the first big row). Chips Images · Files, no All, and it
// opens on Images (CH-127, Xavier 22 Dec; boards channels/files, files-list, files-more); the images
// are a grid of equal squares cropped to fill, edge to edge with a hairline between them, newest
// first; one opens large (the one viewer, UI-103) and a swipe left or right goes through them in
// the same order. The title bar's ⋯ has "New drop box link" and nothing else: the app keeps no
// list of earlier links (CH-127).

enum FilesFilter: String, CaseIterable, Hashable {
    case images, files
    var title: String { self == .images ? "Images" : "Files" }
}

struct FilesScreen: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @State private var filter = FilesFilter.images
    @State private var drop = false

    static let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: 3)

    var body: some View {
        let d = model.derive
        let files = d.files(id)
        let images = files.filter(\.isImage)
        let others = files.filter { !$0.isImage }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                FilterChipRow(chips: FilesFilter.allCases.map { (key: $0, title: $0.title, id: "files-chip-" + $0.rawValue) }, picked: $filter)
                    .padding(.vertical, 10)
                if filter == .images, !images.isEmpty {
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
                if filter == .files, !others.isEmpty {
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
            if !model.locked(id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { hideKeyboard(); drop = true } label: {
                            Label("New drop box link", systemImage: "tray.and.arrow.down")
                            Text("Anyone with it can add photos and files")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("files-more")
                }
            }
        }
        .sheet(isPresented: $drop) { DropLinkSheet(id: id) }
        .onAppear { if model.launch.screen == "filesfiles" { filter = .files } }
    }

    private func empty(images: Int, others: Int) -> String? {
        switch filter {
        case .images: return images == 0 ? "No pictures here yet." : nil
        case .files: return others == 0 ? "No files here yet." : nil
        }
    }
}
