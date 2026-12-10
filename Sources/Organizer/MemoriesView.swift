import AppKit
import OrganizerCore
import SwiftUI
import UniformTypeIdentifiers

/// Memories (mockup 11): albums made from the library (no files move) and timeline videos.
struct MemoriesView: View {
    @EnvironmentObject var model: AppModel
    @State private var albums: [MemoryAlbum] = []
    @State private var selected: String?
    @State private var newAlbum = false
    @State private var newAlbumName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Albums made from your photos. No files are moved.")
                .foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 12)
            if albums.isEmpty {
                ContentUnavailableView {
                    Label("No memories yet", systemImage: "sparkles.rectangle.stack")
                } description: {
                    Text("Add children with their birthdays under Documents → By person and name them on People to get \"growing up\" albums. Trips, On this day and Best of the year appear as photos are checked.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 14) {
                        ForEach(albums) { a in
                            AlbumCard(album: a, selected: a.id == current?.id) { selected = a.id }
                                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                                    // Your own albums take photos dragged from the grid, Search or Finder.
                                    guard a.id.hasPrefix("album-"), let id = Int64(a.id.dropFirst("album-".count)) else { return false }
                                    Task { model.addDropped(await FileDrops.urls(from: providers), toAlbum: id) }
                                    return true
                                }
                        }
                    }
                    .padding(20)
                }
                .frame(height: 230)
                Divider()
                if let a = current {
                    AlbumDetail(album: a)
                        .id(a.id)
                }
            }
        }
        .navigationTitle("Memories")
        .toolbar {
            Button { newAlbumName = ""; newAlbum = true } label: { Label("New Album", systemImage: "plus") }
                .help("Make an empty album. Add photos from the Photos screen.")
        }
        .alert("New album", isPresented: $newAlbum) {
            TextField("Album name", text: $newAlbumName)
            Button("Create") {
                let n = newAlbumName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty, let id = try? model.index.createAlbum(n) {
                    model.albums = (try? model.index.albums()) ?? model.albums
                    reload()
                    selected = "album-\(id)"
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Select photos on the Photos screen and choose Add to album, or drag them onto the album.") }
        .onAppear(perform: reload)
        .onChange(of: model.albums) { _, _ in reload() }
        .onChange(of: model.profiles) { _, _ in reload() }
        .onChange(of: model.photos.count) { _, _ in reload() }
    }

    private var current: MemoryAlbum? { albums.first { $0.id == selected } ?? albums.first }

    private func reload() { albums = model.memoryAlbums() }
}

private struct AlbumCard: View {
    let album: MemoryAlbum
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let c = album.cover { Thumbnail(file: c, maxPixel: 1024) }
                    else { Rectangle().fill(Color.secondary.opacity(0.15)).overlay(Image(systemName: "photo").font(.largeTitle)) }
                }
                .frame(width: 240, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 3))
                Text(album.title).font(.headline).lineLimit(1)
                Text(album.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 240)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AlbumDetail: View {
    @EnvironmentObject var model: AppModel
    let album: MemoryAlbum
    @State private var length: Double = 60
    @State private var clips = false
    @State private var music: URL?
    @State private var captions = true
    @State private var viewing: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading) {
                        Text(album.title).font(.title2.bold())
                        Text(explanation).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let id = album.albumID {
                        Button("Delete Album", role: .destructive) { model.deleteAlbum(id) }
                            .help("Deletes the album only. The photos stay where they are.")
                    }
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 12) {
                        ForEach(Array(album.items.enumerated()), id: \.element.path) { i, f in
                            VStack(alignment: .leading, spacing: 4) {
                                Thumbnail(file: f).frame(height: 120).frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Text(album.captions[f.path] ?? AppModel.dateCaption(f)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { viewing = i }
                            .contextMenu {
                                if let id = album.albumID { Button("Remove from Album") { model.removeFromAlbum([f], albumID: id) } }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(20)
            Divider()
            videoPanel.frame(width: 300).padding(20)
        }
        .sheet(item: Binding(get: { viewing.map { ViewerIndex(i: $0) } }, set: { viewing = $0?.i })) { v in
            ViewerView(photos: album.items, index: v.i, title: album.title)
                .environmentObject(model).frame(minWidth: 860, minHeight: 560)
        }
    }

    struct ViewerIndex: Identifiable { let i: Int; var id: Int { i } }

    private var explanation: String {
        switch album.kind {
        case .growingUp: return "The best photo from each period, with ages from the Family profile."
        case .trip: return album.subtitle
        case .onThisDay: return "Photos from this day in past years."
        case .bestOfYear: return "The top-rated photos of the year."
        case .user: return "Your album. Nothing on disk changes."
        }
    }

    private var videoPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make a timeline video").font(.headline)
            if let p = model.videoProgress {
                ProgressView(value: p) { Text("Making the video… \(Int(p * 100))%") }
                Button("Cancel") { model.cancelTimelineVideo() }
            } else {
                Picker("Length", selection: $length) {
                    Text("1 min").tag(60.0); Text("3 min").tag(180.0); Text("5 min").tag(300.0)
                }
                .pickerStyle(.segmented)
                Picker("Include", selection: $clips) {
                    Text("Photos").tag(false); Text("Photos + clips").tag(true)
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Music")
                    Text(music?.lastPathComponent ?? "None").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if music != nil { Button { music = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).accessibilityLabel("No music") }
                    Button("Choose…", action: chooseMusic)
                }
                Toggle("Show age and date captions", isOn: $captions)
                Button("Create Video") {
                    model.makeTimelineVideo(album, length: length, includeClips: clips, music: music, captions: captions)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(album.items.isEmpty)
            }
            Text("Made on your Mac as a 1080p MP4 in Movies › Hearthbox.").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func chooseMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a song for the video. It is trimmed and faded at the end."
        if panel.runModal() == .OK { music = panel.url }
    }
}
