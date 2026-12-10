import AppKit
import OrganizerCore
import Quartz
import SwiftUI

/// One tile: a photo or video, or a stack of similar shots shown as its best shot.
struct GridTile: Equatable {
    let file: IndexedFile
    /// Shots in the stack (0: not a stack, or an expanded stack's member).
    var stackCount = 0
    var stackID: String?
}

/// One titled group in the grid (a month, a day, a year…).
struct PhotoGridSection: Equatable {
    let id: String
    let title: String
    let subtitle: String
    let tiles: [GridTile]
    var collapsible = false
    var collapsed = false
    /// Shows a "Name…" link (events).
    var canRename = false
    /// The title drills in (Months → Days).
    var drillable = false
}

/// Lets SwiftUI ask the grid to scroll or clear its selection.
@MainActor
final class GridController: ObservableObject {
    weak var coordinator: PhotoGridView.Coordinator?

    func scrollTo(section: Int) { coordinator?.scrollTo(section: section) }
    func clearSelection() { coordinator?.collectionView?.deselectAll(nil); coordinator?.selectionChanged() }
}

/// The photo grid, on `NSCollectionView` so it stays smooth with tens of thousands of photos:
/// cells are reused, thumbnails come from the memory and disk caches, and the next rows are
/// prefetched while scrolling. Pinch, ⌘+/⌘− and the slider change photos per row (anchored on
/// the photo under the pointer). Click, ⇧-click, ⌘-click and drag select; double-click opens;
/// Space shows Quick Look; Delete moves the selection to Review (after the preview).
struct PhotoGridView: NSViewRepresentable {
    var sections: [PhotoGridSection]
    var columns: Int
    var aspectFit = false
    var favourites: Set<String> = []
    var durations: [String: Double] = [:]
    var controller: GridController?
    var onOpen: (_ section: Int, _ item: Int) -> Void
    var onRename: (_ section: Int) -> Void = { _ in }
    var onDrill: (_ section: Int) -> Void = { _ in }
    var onToggleCollapse: (_ section: Int) -> Void = { _ in }
    var onToggleStack: (_ stackID: String) -> Void = { _ in }
    var onSelectionChange: ([IndexedFile]) -> Void = { _ in }
    var onZoom: (_ columns: Int) -> Void = { _ in }
    var onDelete: ([IndexedFile]) -> Void = { _ in }
    var onShowInFinder: (IndexedFile) -> Void
    /// A drag of photos out of the grid started (true) or ended (false).
    var onDragActive: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let layout = PhotoGridLayout()
        layout.columns = columns
        let cv = PhotoCollectionView()
        cv.collectionViewLayout = layout
        cv.backgroundColors = [.clear]
        cv.isSelectable = true
        cv.allowsMultipleSelection = true
        cv.allowsEmptySelection = true
        cv.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.id)
        cv.register(PhotoSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                    withIdentifier: PhotoSectionHeader.id)
        cv.register(PhotoSectionFooter.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionFooter,
                    withIdentifier: PhotoSectionFooter.id)
        cv.dataSource = c
        cv.delegate = c
        cv.prefetchDataSource = c
        cv.grid = c
        // Photos drag out as files: to Finder, Mail, Messages, or onto an album in Memories.
        cv.setDraggingSourceOperationMask(.copy, forLocal: false)
        cv.setDraggingSourceOperationMask([.copy, .generic], forLocal: true)
        cv.setAccessibilityLabel("Photos")
        cv.addGestureRecognizer(NSMagnificationGestureRecognizer(target: c, action: #selector(Coordinator.magnify(_:))))
        c.collectionView = cv
        controller?.coordinator = c

        let scroll = NSScrollView()
        scroll.documentView = cv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        PerfProbe.attachIfEnabled(to: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        let old = c.parent
        c.parent = self
        controller?.coordinator = c
        guard let cv = c.collectionView, let layout = cv.collectionViewLayout as? PhotoGridLayout else { return }
        if old.sections != sections {
            let selected = c.selectedPaths
            cv.reloadData()
            c.reselect(selected)
        }
        if layout.columns != columns {
            c.applyColumns(columns, anchor: c.anchorPoint())
        }
        if old.aspectFit != aspectFit || old.favourites != favourites || old.durations != durations {
            for case let cell as PhotoCell in cv.visibleItems() {
                cell.aspectFit = aspectFit
                if let ip = cv.indexPath(for: cell), let t = c.tile(at: ip) { c.configureBadges(cell, t) }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSCollectionViewPrefetching,
                             QLPreviewPanelDataSource, QLPreviewPanelDelegate {
        var parent: PhotoGridView
        weak var collectionView: PhotoCollectionView?
        private var pinchStart: Int?

        init(_ parent: PhotoGridView) { self.parent = parent }

        var layout: PhotoGridLayout? { collectionView?.collectionViewLayout as? PhotoGridLayout }

        /// Thumbnail pixels for the current cell size, rounded up to a stored size.
        var maxPixel: Int {
            let scale = collectionView?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            let side = layout?.itemSize.width ?? 130
            let px = Int(side * scale)
            return ThumbnailSize.fitting(pixels: px)?.maxPixel ?? min(px, 2048)
        }

        /// Tiles shown in a section (one row when collapsed).
        func visibleCount(_ s: Int) -> Int {
            let sec = parent.sections[s]
            return SectionCollapse.visibleCount(total: sec.tiles.count, collapsed: sec.collapsible && sec.collapsed,
                                                columns: layout?.columns ?? parent.columns)
        }

        func tile(at ip: IndexPath) -> GridTile? {
            guard ip.section < parent.sections.count, ip.item < parent.sections[ip.section].tiles.count else { return nil }
            return parent.sections[ip.section].tiles[ip.item]
        }

        // MARK: Data

        func numberOfSections(in collectionView: NSCollectionView) -> Int { parent.sections.count }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            visibleCount(section)
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let cell = collectionView.makeItem(withIdentifier: PhotoCell.id, for: indexPath) as! PhotoCell
            if let t = tile(at: indexPath) {
                cell.onStackBadge = { [weak self] in if let id = t.stackID { self?.parent.onToggleStack(id) } }
                cell.show(t.file, maxPixel: maxPixel)
                configureBadges(cell, t)
            }
            return cell
        }

        func configureBadges(_ cell: PhotoCell, _ t: GridTile) {
            cell.aspectFit = parent.aspectFit
            cell.setBadges(favourite: parent.favourites.contains(t.file.path),
                           duration: t.file.kind == .video ? (parent.durations[t.file.path] ?? -1) : nil,
                           stackCount: t.stackCount)
        }

        func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at indexPath: IndexPath) -> NSView {
            let s = indexPath.section
            let sec = parent.sections[s]
            if kind == NSCollectionView.elementKindSectionFooter {
                let footer = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: PhotoSectionFooter.id, for: indexPath) as! PhotoSectionFooter
                footer.configure(total: sec.tiles.count) { [weak self] in self?.parent.onToggleCollapse(s) }
                return footer
            }
            let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: PhotoSectionHeader.id, for: indexPath) as! PhotoSectionHeader
            header.configure(sec, onRename: { [weak self] in self?.parent.onRename(s) },
                             onDrill: { [weak self] in self?.parent.onDrill(s) },
                             onCollapse: { [weak self] in self?.parent.onToggleCollapse(s) })
            return header
        }

        func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                            referenceSizeForFooterInSection section: Int) -> NSSize {
            let sec = parent.sections[section]
            let show = SectionCollapse.needsShowAll(total: sec.tiles.count, collapsed: sec.collapsible && sec.collapsed,
                                                    columns: layout?.columns ?? parent.columns)
            return NSSize(width: collectionView.bounds.width, height: show ? 36 : 0)
        }

        // MARK: Selection

        var selectedPaths: Set<String> {
            Set(collectionView?.selectionIndexPaths.compactMap { tile(at: $0)?.file.path } ?? [])
        }

        var selectedFiles: [IndexedFile] {
            (collectionView?.selectionIndexPaths.sorted() ?? []).compactMap { tile(at: $0)?.file }
        }

        func reselect(_ paths: Set<String>) {
            guard !paths.isEmpty, let cv = collectionView else { return }
            var ips = Set<IndexPath>()
            for (s, sec) in parent.sections.enumerated() {
                for i in 0..<visibleCount(s) where paths.contains(sec.tiles[i].file.path) { ips.insert(IndexPath(item: i, section: s)) }
            }
            cv.selectionIndexPaths = ips
            selectionChanged()
        }

        func selectionChanged() {
            parent.onSelectionChange(selectedFiles)
            if let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil, panel.isVisible {
                panel.reloadData()
            }
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

        func open(_ ip: IndexPath) { parent.onOpen(ip.section, ip.item) }

        // MARK: Dragging out (every selected photo goes, as file URLs)

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
            indexPaths.contains { tile(at: $0) != nil }
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            parent.onDragActive(true)
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            parent.onDragActive(false)
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard let f = tile(at: indexPath)?.file else { return nil }
            return f.url as NSURL
        }

        // MARK: Prefetching

        func collectionView(_ collectionView: NSCollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            ThumbnailCache.shared.prefetch(indexPaths.compactMap { tile(at: $0)?.file }, maxPixel: maxPixel)
        }

        func collectionView(_ collectionView: NSCollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            ThumbnailCache.shared.cancelPrefetch(indexPaths.compactMap { tile(at: $0)?.file }, maxPixel: maxPixel)
        }

        // MARK: Zoom

        @objc func magnify(_ g: NSMagnificationGestureRecognizer) {
            guard let cv = collectionView, let layout else { return }
            switch g.state {
            case .began: pinchStart = layout.columns
            case .changed:
                let n = GridZoom.columns(start: pinchStart ?? layout.columns, magnification: g.magnification)
                if n != layout.columns {
                    applyColumns(n, anchor: g.location(in: cv))
                    parent.onZoom(n)
                }
            default: pinchStart = nil
            }
        }

        /// Where to keep still while zooming: the pointer if it is over the grid, else the middle.
        func anchorPoint() -> NSPoint? {
            guard let cv = collectionView, let window = cv.window, let clip = cv.enclosingScrollView?.contentView else { return nil }
            let p = cv.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return clip.documentVisibleRect.contains(p) ? p : NSPoint(x: clip.documentVisibleRect.midX, y: clip.documentVisibleRect.midY)
        }

        func applyColumns(_ n: Int, anchor: NSPoint?) {
            guard let cv = collectionView, let layout, let clip = cv.enclosingScrollView?.contentView else { return }
            let ip = anchor.flatMap { p in cv.indexPathForItem(at: p) ?? nearestItem(to: p) }
            let before = ip.flatMap { cv.layoutAttributesForItem(at: $0)?.frame }
            layout.columns = n
            layout.invalidateLayout()
            cv.reloadData()   // collapsed sections show a different number of items
            cv.layoutSubtreeIfNeeded()
            if let ip, let before, let anchor, let after = cv.layoutAttributesForItem(at: ip)?.frame {
                let y = GridZoom.anchoredOffset(scrollY: clip.bounds.minY, itemY: before.minY, pointerY: anchor.y,
                                                newItemY: after.minY, oldSide: before.height, newSide: after.height)
                let maxY = max(0, cv.frame.height - clip.bounds.height)
                clip.scroll(to: NSPoint(x: 0, y: min(maxY, y)))
                cv.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            for case let cell as PhotoCell in cv.visibleItems() { cell.reloadIfNeeded(maxPixel: maxPixel) }
        }

        private func nearestItem(to p: NSPoint) -> IndexPath? {
            guard let cv = collectionView else { return nil }
            return cv.indexPathsForVisibleItems().min { a, b in
                let fa = cv.layoutAttributesForItem(at: a)?.frame ?? .zero, fb = cv.layoutAttributesForItem(at: b)?.frame ?? .zero
                return hypot(fa.midX - p.x, fa.midY - p.y) < hypot(fb.midX - p.x, fb.midY - p.y)
            }
        }

        func scrollTo(section: Int) {
            guard let cv = collectionView, let clip = cv.enclosingScrollView?.contentView, section < parent.sections.count else { return }
            cv.layoutSubtreeIfNeeded()
            let headerHeight = layout?.headerReferenceSize.height ?? 44
            var y: CGFloat = 0
            if let first = cv.layoutAttributesForItem(at: IndexPath(item: 0, section: section))?.frame {
                y = first.minY - headerHeight
            }
            let maxY = max(0, cv.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, y))))
            cv.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        // MARK: Context menu

        func menu(for indexPath: IndexPath) -> NSMenu? {
            guard let t = tile(at: indexPath) else { return nil }
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector, _ obj: Any) {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = obj
            }
            add("Open", #selector(menuOpen(_:)), indexPath)
            add("Quick Look", #selector(menuQuickLook(_:)), indexPath)
            add("Show in Finder", #selector(menuShowInFinder(_:)), t.file)
            if let id = t.stackID { add(t.stackCount > 0 ? "Show Similar Shots" : "Hide Similar Shots", #selector(menuStack(_:)), id) }
            return menu
        }

        @objc private func menuOpen(_ item: NSMenuItem) { if let ip = item.representedObject as? IndexPath { open(ip) } }
        @objc private func menuStack(_ item: NSMenuItem) { if let id = item.representedObject as? String { parent.onToggleStack(id) } }
        @objc private func menuShowInFinder(_ item: NSMenuItem) {
            if let f = item.representedObject as? IndexedFile { parent.onShowInFinder(f) }
        }
        @objc private func menuQuickLook(_ item: NSMenuItem) {
            guard let ip = item.representedObject as? IndexPath, let cv = collectionView else { return }
            if !cv.selectionIndexPaths.contains(ip) { cv.selectionIndexPaths = [ip]; selectionChanged() }
            cv.toggleQuickLook()
        }

        func deleteSelection() {
            let files = selectedFiles
            if !files.isEmpty { parent.onDelete(files) }
        }

        // MARK: Quick Look

        nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
            MainActor.assumeIsolated { selectedFiles.count }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            MainActor.assumeIsolated {
                let files = selectedFiles
                return index < files.count ? files[index].url as NSURL : nil
            }
        }

        nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
            // Arrow keys move through the grid while Quick Look is open.
            guard let event, event.type == .keyDown else { return false }
            return MainActor.assumeIsolated {
                guard let cv = collectionView else { return false }
                cv.keyDown(with: event)
                return true
            }
        }
    }
}

/// Square cells, `columns` per row, filling the width.
final class PhotoGridLayout: NSCollectionViewFlowLayout {
    var columns = 7
    let gap: CGFloat = 4
    let sideInset: CGFloat = 20

    override init() {
        super.init()
        minimumInteritemSpacing = gap
        minimumLineSpacing = gap
        sectionHeadersPinToVisibleBounds = true
        headerReferenceSize = NSSize(width: 100, height: 48)
        sectionInset = NSEdgeInsets(top: 0, left: sideInset, bottom: 18, right: sideInset + 18)  // room for the scrubber
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func prepare() {
        let width = collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 800
        let usable = max(1, width - sectionInset.left - sectionInset.right)
        let side = GridZoom(columns: columns).cellSide(width: usable, gap: gap)
        if itemSize.width != side { itemSize = NSSize(width: side, height: side) }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        if let old = collectionView?.bounds, old.width != newBounds.width { return true }
        return super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }
}

/// Adds double-click to open, Space for Quick Look, Delete, and a context menu per photo.
final class PhotoCollectionView: NSCollectionView {
    weak var grid: PhotoGridView.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            grid?.open(ip)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: toggleQuickLook()                       // Space
        case 51, 117: grid?.deleteSelection()             // Delete, Forward Delete
        case 36, 76:                                      // Return, Enter
            if let ip = selectionIndexPaths.sorted().first { grid?.open(ip) }
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return grid?.menu(for: ip)
    }

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !selectionIndexPaths.isEmpty {
            window?.makeFirstResponder(self)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = grid
        panel.delegate = grid
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// A photo cell: the thumbnail drawn by a layer, with badges for favourites, video length and stacks.
final class PhotoCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("PhotoCell")
    private var file: IndexedFile?
    private var shownPixel = 0
    private var task: Task<Void, Never>?
    private let imageLayer = CALayer()
    private let heart = NSImageView()
    private let duration = NSTextField(labelWithString: "")
    private let stackBadge = NSButton(title: "", target: nil, action: nil)
    var onStackBadge: (() -> Void)?

    var aspectFit = false {
        didSet {
            imageLayer.contentsGravity = aspectFit ? .resizeAspect : .resizeAspectFill
            view.layer?.backgroundColor = aspectFit ? NSColor.clear.cgColor : NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func loadView() {
        let v = CellView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 4
        v.layer?.masksToBounds = true
        v.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.zPosition = -1  // below the badges
        v.layer?.addSublayer(imageLayer)
        v.onLayout = { [weak self] in
            guard let self else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.imageLayer.frame = self.view.bounds
            CATransaction.commit()
        }

        heart.image = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: "Favorite")
        heart.contentTintColor = .white
        heart.shadow = Self.shadow
        duration.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        duration.textColor = .white
        duration.shadow = Self.shadow
        stackBadge.isBordered = false
        stackBadge.wantsLayer = true
        stackBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        stackBadge.layer?.cornerRadius = 9
        stackBadge.contentTintColor = .white
        stackBadge.image = NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil)
        stackBadge.imagePosition = .imageLeading
        stackBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        stackBadge.target = self
        stackBadge.action = #selector(stackTapped)
        for sub in [heart, duration, stackBadge] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            heart.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            heart.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -5),
            duration.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
            duration.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -5),
            stackBadge.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -5),
            stackBadge.topAnchor.constraint(equalTo: v.topAnchor, constant: 5),
            stackBadge.heightAnchor.constraint(equalToConstant: 18)
        ])
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.image)
        view = v
    }

    private static let shadow: NSShadow = {
        let s = NSShadow()
        s.shadowBlurRadius = 3
        s.shadowColor = .black.withAlphaComponent(0.6)
        return s
    }()

    override var isSelected: Bool { didSet { updateSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    private func updateSelection() {
        let on = isSelected || highlightState == .forSelection
        view.layer?.borderWidth = on ? 3 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.setAccessibilitySelected(on)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
        file = nil
        shownPixel = 0
        imageLayer.contents = nil
        onStackBadge = nil
        updateSelection()
    }

    func show(_ f: IndexedFile, maxPixel: Int) {
        file = f
        view.setAccessibilityLabel(f.kind == .video ? "Video, \(f.name)" : f.name)
        load(maxPixel: maxPixel)
    }

    /// `duration`: nil for photos, a negative value while a video's length is unknown.
    func setBadges(favourite: Bool, duration seconds: Double?, stackCount: Int) {
        heart.isHidden = !favourite
        if let seconds {
            duration.isHidden = false
            duration.stringValue = seconds < 0 ? "▶︎" : "▶︎ " + Self.time(seconds)
        } else {
            duration.isHidden = true
        }
        stackBadge.isHidden = stackCount < 2
        stackBadge.attributedTitle = NSAttributedString(string: " \(stackCount) similar ", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
        stackBadge.setAccessibilityLabel("\(stackCount) similar shots. Show them.")
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    @objc private func stackTapped() { onStackBadge?() }

    /// Loads a sharper thumbnail after the cells grew.
    func reloadIfNeeded(maxPixel: Int) {
        if maxPixel > shownPixel { load(maxPixel: maxPixel) }
    }

    private func load(maxPixel: Int) {
        guard let f = file else { return }
        task?.cancel()
        if let img = ThumbnailCache.shared.cachedImage(for: f, maxPixel: maxPixel) {
            set(img, pixel: maxPixel)
            return
        }
        task = Task { @MainActor [weak self] in
            guard let img = await ThumbnailCache.shared.image(for: f, maxPixel: maxPixel),
                  !Task.isCancelled, let self, self.file?.path == f.path else { return }
            self.set(img, pixel: maxPixel)
        }
    }

    private func set(_ img: NSImage, pixel: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        CATransaction.commit()
        shownPixel = pixel
    }

    /// Whether a thumbnail is showing (for the scroll benchmark).
    var hasImage: Bool { imageLayer.contents != nil }
}

private final class CellView: NSView {
    var onLayout: (() -> Void)?
    override func layout() { super.layout(); onLayout?() }
}

/// Header: collapse chevron, title (a link when it drills in), count, optional "Name…".
final class PhotoSectionHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("PhotoSectionHeader")
    private let chevron = NSButton()
    private let title = NSButton(title: "", target: nil, action: nil)
    private let subtitle = NSTextField(labelWithString: "")
    private let rename = NSButton(title: "Name…", target: nil, action: nil)
    private var onRename: (() -> Void)?
    private var onDrill: (() -> Void)?
    private var onCollapse: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let bar = NSVisualEffectView()
        bar.material = .headerView
        bar.blendingMode = .withinWindow
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)

        chevron.isBordered = false
        chevron.imagePosition = .imageOnly
        chevron.target = self
        chevron.action = #selector(collapseTapped)
        title.isBordered = false
        title.font = .boldSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize)
        title.target = self
        title.action = #selector(drillTapped)
        subtitle.font = .preferredFont(forTextStyle: .callout)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        rename.isBordered = false
        rename.contentTintColor = .linkColor
        rename.target = self
        rename.action = #selector(renameTapped)
        let row = NSStackView(views: [chevron, title, subtitle, rename])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: topAnchor), bar.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ s: PhotoGridSection, onRename: @escaping () -> Void, onDrill: @escaping () -> Void, onCollapse: @escaping () -> Void) {
        title.title = s.title
        title.isEnabled = s.drillable
        title.contentTintColor = s.drillable ? .labelColor : .labelColor
        title.toolTip = s.drillable ? "Show the days of \(s.title)" : nil
        title.setAccessibilityLabel(s.drillable ? "\(s.title). Show days." : s.title)
        subtitle.stringValue = s.subtitle
        rename.isHidden = !s.canRename
        chevron.isHidden = !s.collapsible
        chevron.image = NSImage(systemSymbolName: s.collapsed ? "chevron.right" : "chevron.down",
                                accessibilityDescription: s.collapsed ? "Expand \(s.title)" : "Collapse \(s.title)")
        self.onRename = onRename
        self.onDrill = onDrill
        self.onCollapse = onCollapse
    }

    @objc private func renameTapped() { onRename?() }
    @objc private func drillTapped() { onDrill?() }
    @objc private func collapseTapped() { onCollapse?() }
}

/// "Show all N" under a collapsed section.
final class PhotoSectionFooter: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("PhotoSectionFooter")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var onTap: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = self
        button.action = #selector(tapped)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            button.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(total: Int, onTap: @escaping () -> Void) {
        button.title = "Show all \(total.formatted())"
        self.onTap = onTap
    }

    @objc private func tapped() { onTap?() }
}
