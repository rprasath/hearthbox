import MapKit
import OrganizerCore
import SwiftUI

/// Places (mockup 12): photos with a location on a map with clustered pins, and a list of
/// places by count. Clicking a pin or a place shows its photos.
struct PlacesView: View {
    @EnvironmentObject var model: AppModel
    @State private var camera: MapCameraPosition = .automatic
    @State private var span: Double = 60
    @State private var showing: ShownPhotos?
    @State private var showingApple: ShownApplePhotos?

    struct ShownApplePhotos: Identifiable {
        let id = UUID()
        let title: String
        let assets: [ApplePhotoAsset]
    }

    /// Apple Photos items with a location, as stand-in files so they cluster the same way.
    private var appleLocated: [IndexedFile] {
        guard model.config.includeApplePhotos else { return [] }
        return model.applePhotos.filter(\.hasLocation).map {
            IndexedFile(path: $0.pseudoPath, root: "", size: 0, modified: $0.bestDate, sha256: "", kind: .photo,
                        latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    struct ShownPhotos: Identifiable {
        let id = UUID()
        let title: String
        let photos: [IndexedFile]
    }

    private var located: [IndexedFile] { model.library.filter { $0.latitude != nil && $0.longitude != nil } }

    var body: some View {
        let located = located
        let clusters = PlaceClusters.cluster(located, cellDegrees: PlaceClusters.cellSize(forSpan: span))
        let places = PlaceStore.list(located, names: model.placeNames)
        let appleClusters = PlaceClusters.cluster(appleLocated, cellDegrees: PlaceClusters.cellSize(forSpan: span))
        HSplitView {
            Map(position: $camera) {
                ForEach(clusters) { c in
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)) {
                        Button { show(c, in: located) } label: {
                            Text(c.count.formatted())
                                .font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(Color.accentColor))
                                .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(c.count) photos here")
                    }
                }
                ForEach(appleClusters) { c in
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)) {
                        Button { showApple(c) } label: {
                            Label(c.count.formatted(), systemImage: "photo.stack.fill")
                                .font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().fill(Color.pink))
                                .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .help("In your Apple Photos library")
                        .accessibilityLabel("\(c.count) Apple Photos items here")
                    }
                }
            }
            .mapControls { MapZoomStepper(); MapCompass() }
            .onMapCameraChange(frequency: .onEnd) { ctx in span = max(ctx.region.span.latitudeDelta, ctx.region.span.longitudeDelta) }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                Text("Most photos").font(.headline)
                if places.isEmpty {
                    Text(listEmptyText).font(.callout).foregroundStyle(.secondary)
                } else {
                    List(places, id: \.name) { p in
                        Button {
                            let photos = located.filter { model.placeName($0) == p.name }
                            showing = ShownPhotos(title: p.name, photos: photos)
                        } label: {
                            HStack { Text(p.name); Spacer(); Text(p.count.formatted()).foregroundStyle(.secondary) }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }
                Divider()
                HStack {
                    Text(model.config.lookUpPlaceNames ? "Place names: on" : "Place names: off").font(.callout)
                    Spacer()
                    SettingsButton(title: "Privacy Settings…", tab: .privacy)
                }
                Text("Place names come from Apple Maps: the app sends rounded locations (about 10 km), never photos. Turn them on in Settings > Privacy.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Click a pin or a place to see its photos.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(minWidth: 240, idealWidth: 280, maxWidth: 340)
        }
        .navigationTitle("Places")
        .navigationSubtitle("\(located.count.formatted()) photos have a location")
        .sheet(item: $showingApple) { s in ApplePhotosSheet(title: s.title, assets: s.assets) }
        .sheet(item: $showing) { s in
            ViewerView(photos: s.photos.sorted { $0.bestDate < $1.bestDate }, index: 0, title: s.title)
                .environmentObject(model).frame(minWidth: 860, minHeight: 560)
        }
    }

    private var listEmptyText: String {
        if !model.config.lookUpPlaceNames { return "Turn on place names in Settings > Privacy to list places by name." }
        if model.queue.pendingPlaces > 0 { return "Looking up places (\(model.queue.pendingPlaces) left)…" }
        return "No places yet."
    }

    private func showApple(_ c: PlaceCluster) {
        let ids = Set(c.paths.map { String($0.dropFirst(ApplePhotoAsset.pathPrefix.count)) })
        let assets = model.applePhotos.filter { ids.contains($0.id) }.sorted { $0.bestDate > $1.bestDate }
        let title = assets.lazy.compactMap { model.placeName($0) }.first ?? "\(assets.count) items"
        showingApple = ShownApplePhotos(title: title, assets: assets)
    }

    private func show(_ c: PlaceCluster, in located: [IndexedFile]) {
        let set = Set(c.paths)
        let photos = located.filter { set.contains($0.path) }
        let title = photos.lazy.compactMap { model.placeName($0) }.first ?? "\(photos.count) photos"
        showing = ShownPhotos(title: title, photos: photos)
    }
}
