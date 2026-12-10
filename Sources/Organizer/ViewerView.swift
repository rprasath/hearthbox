import AVKit
import AppKit
import OrganizerCore
import SwiftUI

/// Full-size viewer with filmstrip and info panel: pinch to zoom, double-click for 100%, swipe or
/// arrows between photos, videos play, a favourite heart and a simple slideshow.
struct ViewerView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let photos: [IndexedFile]
    @State var index: Int
    let title: String
    @State private var showInfo = true
    @State private var slideshow = false
    @State private var player: AVPlayer?

    init(photos: [IndexedFile], index: Int, title: String) {
        self.photos = photos
        self._index = State(initialValue: index)
        self.title = title
    }

    private var current: IndexedFile { photos[index] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: { Label(title, systemImage: "chevron.left") }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Text("\(current.kind == .video ? "Video" : "Photo") \(index + 1) of \(photos.count)").foregroundStyle(.secondary)
                Spacer()
                Button { model.toggleFavourite([current]) } label: {
                    Image(systemName: model.favourites.contains(current.path) ? "heart.fill" : "heart")
                        .foregroundStyle(model.favourites.contains(current.path) ? Color.pink : .white)
                }
                .buttonStyle(.plain).keyboardShortcut(".", modifiers: [])
                .accessibilityLabel(model.favourites.contains(current.path) ? "Unfavorite" : "Favorite")
                .help("Favorite (.)")
                Button { slideshow.toggle() } label: { Image(systemName: slideshow ? "pause.fill" : "play.rectangle") }
                    .buttonStyle(.plain).keyboardShortcut("s", modifiers: [])
                    .accessibilityLabel(slideshow ? "Stop slideshow" : "Slideshow").help("Slideshow (S)")
                    .disabled(photos.count < 2)
                Button { NSWorkspace.shared.activateFileViewerSelecting([current.url]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain).accessibilityLabel("Show in Finder")
                Button { showInfo.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).accessibilityLabel("Show info").keyboardShortcut("i")
            }
            .padding(.horizontal, 16).frame(height: 48)
            Divider()

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Button { step(-1) } label: { Image(systemName: "chevron.left").font(.title) }
                            .buttonStyle(.plain).keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                            .accessibilityLabel("Previous photo")
                        media
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Button { step(1) } label: { Image(systemName: "chevron.right").font(.title) }
                            .buttonStyle(.plain).keyboardShortcut(.rightArrow, modifiers: []).disabled(index == photos.count - 1)
                            .accessibilityLabel("Next photo")
                    }
                    .padding(20)
                    Divider()
                    filmstrip
                }
                if showInfo {
                    Divider()
                    info.frame(width: 280)
                }
            }
        }
        .background(Color.black.opacity(0.92))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear(perform: preparePlayer)
        .onChange(of: index) { _, _ in preparePlayer() }
        .onDisappear { player?.pause(); player = nil }
        .task(id: slideshow) {
            guard slideshow else { return }
            while !Task.isCancelled && slideshow {
                try? await Task.sleep(for: .seconds(current.kind == .video ? max(3, model.durations[current.path] ?? 3) : 3.5))
                guard !Task.isCancelled, slideshow else { break }
                index = index + 1 < photos.count ? index + 1 : 0
            }
        }
    }

    @ViewBuilder
    private var media: some View {
        if current.kind == .video {
            if let player { VideoPlayer(player: player) } else { Thumbnail(file: current, maxPixel: 1024, contentMode: .fit) }
        } else {
            ZoomableImage(url: current.url) { step($0) }
        }
    }

    private func preparePlayer() {
        player?.pause()
        guard current.kind == .video else { player = nil; return }
        let p = AVPlayer(url: current.url)
        player = p
        if slideshow { p.play() }
    }

    private func step(_ d: Int) { index = min(max(0, index + d), photos.count - 1) }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(Array(photos.enumerated()), id: \.element.path) { i, p in
                        Thumbnail(file: p, maxPixel: 160)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(i == index ? Color.white : .clear, lineWidth: 2))
                            .id(i)
                            .onTapGesture { index = i }
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 80)
            .onChange(of: index) { _, new in withAnimation { proxy.scrollTo(new, anchor: .center) } }
        }
    }

    private var copies: DuplicateGroup? {
        model.duplicateGroups.first { g in g.all.contains { $0.path == current.path } }
    }

    private var info: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(current.name).font(.headline)
                row("Taken", current.captured.map { $0.formatted(date: .complete, time: .shortened) } ?? "Unknown (file date \(current.modified.formatted(date: .abbreviated, time: .omitted)))")
                if let lat = current.latitude, let lon = current.longitude {
                    row("Place", String(format: "%.4f, %.4f", lat, lon))
                }
                if let cam = current.cameraModel { row("Camera", cam) }
                if let people = model.peopleByPhoto[current.path], !people.isEmpty { row("People", people.joined(separator: ", ")) }
                row("Size", "\(current.pixelWidth ?? 0) × \(current.pixelHeight ?? 0) · \(ByteCountFormatter.string(fromByteCount: current.size, countStyle: .file))")
                row("Saved in", (current.path as NSString).deletingLastPathComponent)
                if let g = copies {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("\(g.all.count - 1) other cop\(g.all.count == 2 ? "y" : "ies")", systemImage: "square.on.square").font(.callout.bold())
                        Text(g.keep.path == current.path ? "This is the best copy and will be kept." : "A better copy exists: \(g.keep.name).")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Review copies") { model.screen = .photoDuplicates; dismiss() }.buttonStyle(.link)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.white.opacity(0.04))
    }

    private func row(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.callout).textSelection(.enabled)
        }
    }
}
