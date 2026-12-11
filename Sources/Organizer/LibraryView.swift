import AppKit
import OrganizerCore
import SwiftUI

/// The photo library, like Photos: Years (cover cards) → Months → Days, or All Photos; pinch or
/// ⌘+/⌘− to zoom, collapsible sections, a timeline scrubber, filters, multi-select with a
/// floating action bar, Quick Look, and stacks of similar shots shown as one tile.
struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var grid = GridController()

    @AppStorage("browseTab") private var tabRaw = BrowseTab.years.rawValue
    @AppStorage("gridColumns") private var columns = 7
    @AppStorage("gridAspectFit") private var aspectFit = false
    /// Section id → collapsed, for sections the user opened or closed (remembered).
    @AppStorage("collapsedSections") private var collapsedJSON = "{}"

    /// Your folders, or the Apple Photos library (when it is turned on).
    @AppStorage("librarySource") private var source = "folders"
    @State private var level: BrowseLevel = .years
    @State private var filter: MediaFilter = .everything
    @State private var person: String?
    @State private var search = ""
    @State private var expandedStacks: Set<String> = []
    @State private var selection: [IndexedFile] = []
    @State private var viewing: ViewerState?
    @State private var renaming: PhotoEvent?
    @State private var newName = ""
    @State private var newAlbumFor: [IndexedFile]?
    @State private var newAlbumName = ""

    struct ViewerState: Identifiable {
        let id = UUID()
        let photos: [IndexedFile]
        let start: Int
        let title: String
    }

    // MARK: Data

    private var filtered: [IndexedFile] {
        let favs = model.favourites, utility = filter == .screenshots ? model.utilityPaths : []
        var items = model.library.filter { filter.includes($0, favourites: favs, utility: utility) }
        if let person { items = items.filter { model.peopleByPhoto[$0.path]?.contains(person) == true } }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.name.lowercased().contains(q) || ($0.cameraModel?.lowercased().contains(q) ?? false)
                || $0.path.lowercased().contains(q)
                || (model.placeName($0)?.lowercased().contains(q) ?? false)
                || (model.peopleByPhoto[$0.path]?.contains { $0.lowercased().contains(q) } ?? false)
        }
    }

    private var peopleNames: [String] { Array(Set(model.peopleByPhoto.values.flatMap { $0 })).sorted() }

    private var collapsedOverrides: [String: Bool] {
        (try? JSONDecoder().decode([String: Bool].self, from: Data(collapsedJSON.utf8))) ?? [:]
    }

    /// Named events per month, for month subtitles ("Goa trip and 3 more").
    private func eventTitles(_ items: [IndexedFile]) -> (Int, Int) -> [String] {
        let names = model.config.eventNames
        guard !names.isEmpty else { return { _, _ in [] } }
        var byMonth: [Int: [String]] = [:]
        for e in PhotoOrganizer.events(items.filter { $0.kind == .photo }, gapHours: model.config.eventGapHours) {
            guard let n = names[e.id], !n.isEmpty else { continue }
            let c = Calendar.current.dateComponents([.year, .month], from: e.start)
            byMonth[(c.year ?? 0) * 100 + (c.month ?? 0), default: []].append(n)
        }
        return { y, m in byMonth[y * 100 + m] ?? [] }
    }

    private func browseSections(_ items: [IndexedFile]) -> [BrowseSection] {
        PhotoBrowser.sections(items, level: level, eventTitles: eventTitles(items))
    }

    /// Grid sections: stacks shown as one tile unless expanded; long sections collapsible.
    private func gridSections(_ sections: [BrowseSection]) -> [PhotoGridSection] {
        let overrides = collapsedOverrides
        let collapsible = level.tab == .months || level.tab == .days
        return sections.enumerated().map { i, s in
            var tiles: [GridTile] = []
            var seenStacks = Set<String>()
            for f in s.items {
                if let id = model.stackOfPath[f.path], let members = model.stacks[id], members.count > 1 {
                    if expandedStacks.contains(id) { tiles.append(GridTile(file: f, stackCount: 0, stackID: id)); continue }
                    guard seenStacks.insert(id).inserted else { continue }
                    let best = members.first.flatMap { p in s.items.first { $0.path == p } } ?? f
                    tiles.append(GridTile(file: best, stackCount: members.count, stackID: id))
                } else {
                    tiles.append(GridTile(file: f))
                }
            }
            // By default the newest section is open and long older ones show one row.
            let collapsed = collapsible && (overrides[s.id] ?? (i > 0 && tiles.count > columns * 3))
            return PhotoGridSection(id: s.id, title: s.title, subtitle: s.subtitle, tiles: tiles,
                                    collapsible: collapsible, collapsed: collapsed,
                                    canRename: level.tab == .days, drillable: s.drill != nil && level.tab != .years)
        }
    }

    // MARK: Body

    var body: some View {
        let items = filtered
        VStack(spacing: 0) {
            header
            if showingApplePhotos {
                Divider()
                if model.applePhotos.isEmpty {
                    ContentUnavailableView("Nothing from Apple Photos yet", systemImage: "photo.stack",
                                           description: Text(model.applePhotosAccess == .denied
                                                             ? "macOS didn't give Hearthbox access to Photos. Allow it in System Settings > Privacy & Security > Photos."
                                                             : "Hearthbox is reading your Photos library's list of items."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ApplePhotosGrid(assets: model.applePhotos)
                }
            } else {
                FilterBar(filter: $filter, person: $person, people: peopleNames)
                Divider()
                content(items)
            }
        }
        .navigationTitle("Photos")
        .navigationSubtitle(subtitle)
        .searchable(text: $search, prompt: "Search photos, places, people")
        .toolbar { toolbar }
        .onAppear {
            // The scroll benchmark (ORGANIZER_PERF) needs the grid of every photo.
            let perf = ProcessInfo.processInfo.environment["ORGANIZER_PERF"]?.isEmpty == false
            level = perf ? .all : tabLevel(BrowseTab(rawValue: tabRaw) ?? .years)
        }
        .sheet(item: $viewing) { v in
            ViewerView(photos: v.photos, index: v.start, title: v.title)
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .alert("Name this event", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("e.g. Yosemite trip", text: $newName)
            Button("Save") {
                if let e = renaming { model.config.eventNames[e.id] = newName }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("New album", isPresented: Binding(get: { newAlbumFor != nil }, set: { if !$0 { newAlbumFor = nil } })) {
            TextField("Album name", text: $newAlbumName)
            Button("Create") {
                if let files = newAlbumFor { model.addToAlbum(files, albumID: nil, newName: newAlbumName) }
                newAlbumFor = nil
            }
            Button("Cancel", role: .cancel) { newAlbumFor = nil }
        }
    }

    @ViewBuilder
    private func content(_ items: [IndexedFile]) -> some View {
        if model.library.isEmpty {
            ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                   description: Text("Add a photos folder in the sidebar, then scan."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            ContentUnavailableView("Nothing here", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("No photos match this filter."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if level == .years {
            YearCardsView(cards: PhotoBrowser.yearCards(items, score: { model.shotScores[$0.path]?.aesthetics },
                                                        placeOf: { model.placeName($0) },
                                                        isUtility: { [utility = model.utilityPaths] in utility.contains($0.path) })) { year in
                level = .months(year: year)
            }
        } else {
            let sections = browseSections(items)
            let gridSecs = gridSections(sections)
            ZStack(alignment: .bottom) {
                PhotoGridView(
                    sections: gridSecs, columns: columns, aspectFit: aspectFit,
                    favourites: model.favourites, durations: model.durations, controller: grid,
                    onOpen: { s, i in open(gridSecs, section: s, item: i) },
                    onRename: { s in rename(sections[s]) },
                    onDrill: { s in if let d = sections[s].drill { level = d } },
                    onToggleCollapse: { s in toggleCollapse(gridSecs[s]) },
                    onToggleStack: { id in
                        if expandedStacks.contains(id) { expandedStacks.remove(id) } else { expandedStacks.insert(id) }
                    },
                    onSelectionChange: { selection = $0 },
                    onZoom: { columns = $0 },
                    onDelete: { model.moveToReview($0, folder: "Removed from library") },
                    onShowInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0.url]) },
                    onDragActive: { model.internalDragActive = $0 })
                .overlay(alignment: .trailing) {
                    ScrubberView(labels: Scrubber.shortLabels(sections)) { grid.scrollTo(section: $0) }
                }
                if !selection.isEmpty {
                    SelectionBar(count: selection.count, allFavourite: selection.allSatisfy { model.favourites.contains($0.path) },
                                 albums: model.albums,
                                 onFavourite: { model.toggleFavourite(selection) },
                                 onAddToAlbum: { id in model.addToAlbum(selection, albumID: id) },
                                 onNewAlbum: { newAlbumName = ""; newAlbumFor = selection },
                                 onMoveToReview: { model.moveToReview(selection, folder: "Removed from library") },
                                 onDeselect: { grid.clearSelection() })
                    .padding(.bottom, 18)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.scanAll() } label: { Label("Scan", systemImage: "arrow.clockwise") }
            Button("Organize Photos…") { model.organizePhotos() }
                .help("Move photos into \(model.config.photoLayout == .byYear ? "year/month" : "event") folders")
        }
    }

    /// Back crumb, the Years/Months/Days/All Photos switch and the zoom controls (mockup 8).
    private var showingApplePhotos: Bool { model.config.includeApplePhotos && source == "applePhotos" }

    private var header: some View {
        HStack(spacing: 10) {
            if model.config.includeApplePhotos {
                Picker("Source", selection: $source) {
                    Text("Folders").tag("folders")
                    Label("Apple Photos", systemImage: "photo.stack").tag("applePhotos")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Your folders, or your Apple Photos library (read-only)")
            }
            if showingApplePhotos {
                Text("\(model.applePhotos.count.formatted()) items in Apple Photos · double-click opens one in Photos")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                folderHeader
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 2)
    }

    @ViewBuilder private var folderHeader: some View {
        Group {
            if let parent = level.parent {
                Button { level = parent } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)").accessibilityLabel("Back")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(level.crumb() ?? level.tab.rawValue).font(.headline)
                if level != .years {
                    Text("Pinch or press ⌘+ / ⌘− to zoom. Space opens Quick Look.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Picker("View", selection: Binding(get: { level.tab }, set: { tabRaw = $0.rawValue; level = tabLevel($0) })) {
                ForEach(BrowseTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Years, months, days or every photo")
            if level != .years {
                Button { var z = GridZoom(columns: columns); z.zoomOut(); columns = z.columns } label: { Image(systemName: "minus") }
                    .keyboardShortcut("-", modifiers: .command)
                    .help("Smaller photos (⌘−)").accessibilityLabel("Zoom out")
                Slider(value: Binding(get: { Double(GridZoom.range.upperBound + GridZoom.range.lowerBound - columns) },
                                      set: { columns = GridZoom.range.upperBound + GridZoom.range.lowerBound - Int($0.rounded()) }),
                       in: Double(GridZoom.range.lowerBound)...Double(GridZoom.range.upperBound))
                    .frame(width: 90).help("Photos per row").accessibilityLabel("Photo size")
                Button { var z = GridZoom(columns: columns); z.zoomIn(); columns = z.columns } label: { Image(systemName: "plus") }
                    .keyboardShortcut("=", modifiers: .command)
                    .help("Bigger photos (⌘+)").accessibilityLabel("Zoom in")
                Toggle(isOn: $aspectFit) { Image(systemName: aspectFit ? "rectangle.arrowtriangle.2.inward" : "square") }
                    .toggleStyle(.button)
                    .help(aspectFit ? "Showing whole photos" : "Showing square crops").accessibilityLabel("Show whole photos")
            }
        }
    }

    private var subtitle: String {
        let p = model.photos.count, v = model.videos.count
        let span = PhotoBrowser.yearCards(model.library).map(\.year)
        var s = "\(p.formatted()) photos"
        if v > 0 { s += " and \(v.formatted()) videos" }
        if let lo = span.min(), let hi = span.max() { s += lo == hi ? ", \(lo)" : ", \(lo) to \(hi)" }
        return s
    }

    // MARK: Actions

    private func tabLevel(_ tab: BrowseTab) -> BrowseLevel {
        switch tab {
        case .years: return .years
        case .months: return .months(year: nil)
        case .days: return .days(year: nil, month: nil)
        case .all: return .all
        }
    }

    private func open(_ sections: [PhotoGridSection], section s: Int, item i: Int) {
        guard s < sections.count else { return }
        let files = sections[s].tiles.map(\.file)
        guard i < files.count else { return }
        viewing = ViewerState(photos: files, start: i, title: sections[s].title)
    }

    private func toggleCollapse(_ s: PhotoGridSection) {
        var o = collapsedOverrides
        o[s.id] = !s.collapsed
        if let data = try? JSONEncoder().encode(o), let json = String(data: data, encoding: .utf8) { collapsedJSON = json }
    }

    /// Names the event of a day (events are runs of photos without a long gap).
    private func rename(_ s: BrowseSection) {
        guard let first = s.items.first else { return }
        let events = PhotoOrganizer.events(model.photos, gapHours: model.config.eventGapHours)
        guard let e = events.first(where: { $0.photos.contains { $0.path == first.path } }) else { return }
        newName = model.config.eventNames[e.id] ?? ""
        renaming = e
    }
}

/// Everything · Photos · Videos · Favourites · Screenshots · People.
private struct FilterBar: View {
    @Binding var filter: MediaFilter
    @Binding var person: String?
    let people: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(MediaFilter.allCases, id: \.self) { f in
                Button(f.rawValue) { filter = f }
                    .buttonStyle(ChipStyle(on: filter == f))
                    .accessibilityAddTraits(filter == f ? .isSelected : [])
            }
            Menu {
                Button("Anyone") { person = nil }
                if !people.isEmpty { Divider() }
                ForEach(people, id: \.self) { p in Button(p) { person = p } }
            } label: {
                Text("People: \(person ?? "Anyone")")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(person == nil ? Color.secondary.opacity(0.12) : Color.accentColor.opacity(0.2)))
            .disabled(people.isEmpty)
            .help(people.isEmpty ? "Name people on the People screen to filter by them" : "Show photos of one person")
            Spacer()
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }
}

struct ChipStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(on ? .semibold : .regular))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .foregroundStyle(on ? Color.white : Color.primary)
            .background(Capsule().fill(on ? Color.accentColor : Color.secondary.opacity(configuration.isPressed ? 0.25 : 0.12)))
    }
}

/// Big cover cards for the Years view.
private struct YearCardsView: View {
    let cards: [YearCard]
    let onOpen: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 560), spacing: 18)], spacing: 18) {
                ForEach(cards) { c in
                    Button { onOpen(c.year) } label: {
                        Color.clear
                            .aspectRatio(4 / 3, contentMode: .fit)
                            .overlay { Thumbnail(file: c.cover, maxPixel: 1024) }
                            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom) }
                            .overlay(alignment: .bottomLeading) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(String(c.year)).font(.system(size: 34, weight: .bold))
                                    Text(c.subtitle).font(.callout).lineLimit(2)
                                }
                                .foregroundStyle(.white)
                                .padding(16)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(String(c.year)), \(c.subtitle)")
                    .accessibilityHint("Shows the months of \(String(c.year))")
                }
            }
            .padding(20)
        }
    }
}

/// Labels down the right edge; drag or click to jump.
private struct ScrubberView: View {
    let labels: [String]
    let jump: (Int) -> Void
    @State private var height: CGFloat = 400

    var body: some View {
        let marks = Scrubber.marks(labels, maxMarks: max(2, Int(height / 26)))
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                Text(m.label).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(.vertical, 56)
        .frame(width: 34)
        .contentShape(Rectangle())
        .background(GeometryReader { g in
            Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h }
        })
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            let usable = max(1, height - 112)
            if let s = Scrubber.section(at: Double((v.location.y - 56) / usable), count: labels.count) { jump(s) }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .help("Drag to jump through time")
        .opacity(labels.count > 1 ? 1 : 0)
    }
}

/// Floating bar for the selection: Favourite, Add to album, Move to Review.
private struct SelectionBar: View {
    let count: Int
    let allFavourite: Bool
    let albums: [FileIndex.Album]
    let onFavourite: () -> Void
    let onAddToAlbum: (Int64) -> Void
    let onNewAlbum: () -> Void
    let onMoveToReview: () -> Void
    let onDeselect: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("\(count) selected").font(.callout.weight(.semibold))
            Divider().frame(height: 18)
            Button { onFavourite() } label: {
                Label(allFavourite ? "Unfavorite" : "Favorite", systemImage: allFavourite ? "heart.slash" : "heart")
            }
            Menu {
                Button("New Album…") { onNewAlbum() }
                if !albums.isEmpty { Divider() }
                ForEach(albums) { a in Button(a.name) { onAddToAlbum(a.id) } }
            } label: { Label("Add to album", systemImage: "rectangle.stack.badge.plus") }
            .fixedSize()
            Button(role: .destructive) { onMoveToReview() } label: { Label("Move to Review", systemImage: "tray.and.arrow.down") }
                .help("Moves the selection to the Review folder after a preview. Nothing is deleted.")
            Button { onDeselect() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Clear selection")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 6, y: 2)
    }
}
