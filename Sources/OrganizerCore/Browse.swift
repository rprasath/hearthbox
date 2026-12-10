import Foundation

/// How the photo library is browsed: Years → Months → Days, or everything at once.
public enum BrowseLevel: Hashable, Sendable {
    case years
    /// Months of one year (nil: every year).
    case months(year: Int?)
    /// Days of one month of one year (nil: every month).
    case days(year: Int?, month: Int?)
    case all

    /// The segmented control's choice for this level.
    public var tab: BrowseTab {
        switch self {
        case .years: return .years
        case .months: return .months
        case .days: return .days
        case .all: return .all
        }
    }

    /// "Back" from a drilled-in level, if any.
    public var parent: BrowseLevel? {
        switch self {
        case .months(.some): return .years
        case .days(let y?, .some): return .months(year: y)
        case .days(.some, nil): return .years
        default: return nil
        }
    }

    /// Crumb shown above the grid, e.g. "2024 · Months".
    public func crumb(calendar: Calendar = .current) -> String? {
        switch self {
        case .months(let y?): return "\(y) · Months"
        case .days(let y?, let m?):
            let name = calendar.monthSymbols[max(0, min(11, m - 1))]
            return "\(name) \(y) · Days"
        default: return nil
        }
    }
}

public enum BrowseTab: String, CaseIterable, Sendable {
    case years = "Years", months = "Months", days = "Days", all = "All Photos"
}

/// What the filter bar shows.
public enum MediaFilter: String, CaseIterable, Sendable {
    case everything = "Everything", photos = "Photos", videos = "Videos", favourites = "Favorites", screenshots = "Screenshots"

    public func includes(_ f: IndexedFile, favourites: Set<String>, utility: Set<String> = []) -> Bool {
        switch self {
        case .everything: return f.kind == .photo || f.kind == .video
        case .photos: return f.kind == .photo
        case .videos: return f.kind == .video
        case .favourites: return favourites.contains(f.path)
        case .screenshots: return f.kind == .photo && (CleanupScanner.isScreenshot(f.name) || utility.contains(f.path))
        }
    }
}

/// A cover card in the Years view.
public struct YearCard: Identifiable, Hashable, Sendable {
    public var id: Int { year }
    public let year: Int
    public let cover: IndexedFile
    public let photoCount: Int
    public let videoCount: Int
    /// Most-photographed places that year, most first (empty when no place names yet).
    public let topPlaces: [String]

    /// "3,412 photos · 96 videos · Goa, Chennai, Singapore"
    public var subtitle: String {
        var parts = ["\(photoCount.formatted()) \(photoCount == 1 ? "photo" : "photos")"]
        if videoCount > 0 { parts.append("\(videoCount.formatted()) \(videoCount == 1 ? "video" : "videos")") }
        if !topPlaces.isEmpty { parts.append(topPlaces.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// A titled run of items in the grid.
public struct BrowseSection: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let items: [IndexedFile]
    /// Where clicking the title drills to (Years → that year's months, Months → that month's days).
    public let drill: BrowseLevel?

    public init(id: String, title: String, subtitle: String, items: [IndexedFile], drill: BrowseLevel? = nil) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.items = items; self.drill = drill
    }
}

public enum PhotoBrowser {
    /// Year cards, newest first. The cover is the best-scored photo (`score`), else the photo with
    /// the most pixels, never a screenshot or utility photo (receipts, documents) when there is a choice; `placeOf` names a file's place, for the top three places.
    public static func yearCards(_ items: [IndexedFile], score: (IndexedFile) -> Double? = { _ in nil },
                                 placeOf: (IndexedFile) -> String? = { _ in nil },
                                 isUtility: (IndexedFile) -> Bool = { _ in false },
                                 calendar: Calendar = .current) -> [YearCard] {
        Dictionary(grouping: items) { calendar.component(.year, from: $0.bestDate) }
            .compactMap { year, files -> YearCard? in
                let photos = files.filter { $0.kind == .photo }
                let real = photos.filter { !CleanupScanner.isScreenshot($0.name) && !isUtility($0) }
                let pool = !real.isEmpty ? real : photos.isEmpty ? files : photos
                guard let cover = pool.max(by: { a, b in
                    let sa = score(a) ?? -.infinity, sb = score(b) ?? -.infinity
                    if sa != sb { return sa < sb }
                    if a.pixelCount != b.pixelCount { return a.pixelCount < b.pixelCount }
                    return a.path > b.path
                }) else { return nil }
                var counts: [String: Int] = [:]
                for f in files { if let p = placeOf(f) { counts[p, default: 0] += 1 } }
                let top = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key)
                return YearCard(year: year, cover: cover, photoCount: photos.count,
                                videoCount: files.count - photos.count, topPlaces: Array(top))
            }
            .sorted { $0.year > $1.year }
    }

    /// Sections for a level, newest first; items inside a section oldest first (like Photos).
    /// `eventName` titles a month by its named events ("Goa trip and 3 more").
    public static func sections(_ items: [IndexedFile], level: BrowseLevel, calendar: Calendar = .current,
                                eventTitles: (_ year: Int, _ month: Int) -> [String] = { _, _ in [] }) -> [BrowseSection] {
        let sorted = items.sorted { $0.bestDate < $1.bestDate }
        func count(_ files: [IndexedFile]) -> String {
            let v = files.filter { $0.kind == .video }.count, p = files.count - v
            var s = "\(p.formatted()) \(p == 1 ? "photo" : "photos")"
            if v > 0 { s += " · \(v.formatted()) \(v == 1 ? "video" : "videos")" }
            return s
        }
        switch level {
        case .years:
            return Dictionary(grouping: sorted) { calendar.component(.year, from: $0.bestDate) }
                .sorted { $0.key > $1.key }
                .map { BrowseSection(id: "y\($0.key)", title: String($0.key), subtitle: count($0.value), items: $0.value,
                                     drill: .months(year: $0.key)) }
        case .months(let year):
            let pool = year.map { y in sorted.filter { calendar.component(.year, from: $0.bestDate) == y } } ?? sorted
            let groups = Dictionary(grouping: pool) { f -> Int in
                let c = calendar.dateComponents([.year, .month], from: f.bestDate)
                return (c.year ?? 0) * 100 + (c.month ?? 0)
            }
            return groups.sorted { $0.key > $1.key }.map { key, files in
                let y = key / 100, m = key % 100
                let name = "\(calendar.monthSymbols[m - 1]) \(y)"
                let events = eventTitles(y, m)
                var sub = count(files)
                if let first = events.first {
                    sub = (events.count > 1 ? "\(first) and \(events.count - 1) more" : first) + " · " + sub
                }
                return BrowseSection(id: "m\(key)", title: name, subtitle: sub, items: files, drill: .days(year: y, month: m))
            }
        case .days(let year, let month):
            let pool = sorted.filter {
                let c = calendar.dateComponents([.year, .month], from: $0.bestDate)
                return (year == nil || c.year == year) && (month == nil || c.month == month)
            }
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone
            f.setLocalizedDateFormatFromTemplate("EEEE d MMMM yyyy")
            let groups = Dictionary(grouping: pool) { calendar.startOfDay(for: $0.bestDate) }
            return groups.sorted { $0.key > $1.key }.map { day, files in
                BrowseSection(id: "d\(Int(day.timeIntervalSince1970))", title: f.string(from: day), subtitle: count(files), items: files)
            }
        case .all:
            return sorted.isEmpty ? [] : [BrowseSection(id: "all", title: "All Photos", subtitle: count(sorted), items: sorted)]
        }
    }
}

/// Zoom: how many items per row (3 to 15), changed by pinch, ⌘+/⌘− or the slider.
public struct GridZoom: Equatable, Sendable {
    public static let range = 3...15
    public private(set) var columns: Int

    public init(columns: Int = 7) { self.columns = Self.clamp(columns) }

    static func clamp(_ n: Int) -> Int { min(range.upperBound, max(range.lowerBound, n)) }

    /// ⌘+ shows bigger photos: fewer per row.
    public mutating func zoomIn() { columns = Self.clamp(columns - 1) }
    public mutating func zoomOut() { columns = Self.clamp(columns + 1) }
    public mutating func set(_ n: Int) { columns = Self.clamp(n) }

    /// Pinch: `magnification` is the gesture's accumulated amount (0 = none, +1 = twice as big).
    /// Returns the columns for a pinch that started at `start` columns.
    public static func columns(start: Int, magnification: Double) -> Int {
        let scale = max(0.1, 1 + magnification)
        return clamp(Int((Double(start) / scale).rounded()))
    }

    /// Side of a square cell for a row `width` wide with `gap` between cells.
    public func cellSide(width: Double, gap: Double) -> Double {
        let n = Double(columns)
        return max(20, ((width - gap * (n - 1)) / n).rounded(.down))
    }

    /// Scroll position that keeps the item under the pointer in place after zooming:
    /// `itemY` was the item's top before, `pointerY` the pointer in content coordinates,
    /// `newItemY` its top after; `oldSide`/`newSide` the cell sides.
    public static func anchoredOffset(scrollY: Double, itemY: Double, pointerY: Double,
                                      newItemY: Double, oldSide: Double, newSide: Double) -> Double {
        let fraction = oldSide > 0 ? (pointerY - itemY) / oldSide : 0
        let newPointerY = newItemY + fraction * newSide
        return max(0, scrollY + (newPointerY - pointerY))
    }
}

/// Collapsed sections show one row and a "Show all N" button.
public enum SectionCollapse {
    public static func visibleCount(total: Int, collapsed: Bool, columns: Int) -> Int {
        collapsed ? min(total, max(1, columns)) : total
    }

    /// Whether a collapsed section needs "Show all N" (more than one row).
    public static func needsShowAll(total: Int, collapsed: Bool, columns: Int) -> Bool {
        collapsed && total > columns
    }
}

/// The timeline scrubber at the right edge.
public enum Scrubber {
    public struct Mark: Hashable, Sendable {
        public let label: String
        public let section: Int
    }

    /// Up to `maxMarks` evenly spread labels for sections (always the first and last).
    public static func marks(_ labels: [String], maxMarks: Int) -> [Mark] {
        guard !labels.isEmpty, maxMarks > 0 else { return [] }
        if labels.count <= maxMarks { return labels.enumerated().map { Mark(label: $1, section: $0) } }
        let step = Double(labels.count - 1) / Double(max(1, maxMarks - 1))
        var seen = Set<Int>()
        return (0..<maxMarks).compactMap { i in
            let s = Int((Double(i) * step).rounded())
            guard seen.insert(s).inserted else { return nil }
            return Mark(label: labels[s], section: s)
        }
    }

    /// The section to jump to when dragging at `fraction` (0 top … 1 bottom) of the scrubber.
    public static func section(at fraction: Double, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return min(count - 1, max(0, Int((fraction * Double(count)).rounded(.down))))
    }

    /// Short label for a section: years "2024", months "Dec" (with the year at January or the first).
    public static func shortLabels(_ sections: [BrowseSection], calendar: Calendar = .current) -> [String] {
        var lastYear: Int?
        return sections.map { s in
            guard let d = s.items.first?.bestDate else { return s.title }
            let c = calendar.dateComponents([.year, .month], from: d)
            if s.id.hasPrefix("m") {
                defer { lastYear = c.year }
                if lastYear != c.year && lastYear != nil { return String(c.year ?? 0) }
                return calendar.shortMonthSymbols[(c.month ?? 1) - 1]
            }
            if s.id.hasPrefix("d") { return "\(c.month.map { calendar.shortMonthSymbols[$0 - 1] } ?? "") \(calendar.component(.day, from: d))" }
            return s.title
        }
    }
}
