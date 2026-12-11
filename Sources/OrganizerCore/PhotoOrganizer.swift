import Foundation

/// A run of photos taken close together in time: a trip, a party, a day out.
public struct PhotoEvent: Identifiable, Hashable, Sendable {
    public var id: String { "\(start.timeIntervalSince1970)-\(photos.count)" }
    public var photos: [IndexedFile]
    public var name: String?
    public var start: Date { photos.first?.bestDate ?? .distantPast }
    public var end: Date { photos.last?.bestDate ?? .distantPast }

    /// "Dec 21–27, 2024" style label.
    public var dateLabel: String {
        let f = DateIntervalFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: start, to: end)
    }
    public var title: String { name ?? dateLabel }
}

public struct YearGroup: Identifiable, Hashable, Sendable {
    public var id: Int { year }
    public var year: Int
    public var photos: [IndexedFile]
}

public enum PhotoLayout: String, Codable, CaseIterable, Sendable {
    /// Photos/2024/2024-12/IMG.HEIC
    case byYear
    /// Photos/2024/2024-12-21 Goa trip/IMG.HEIC
    case byEvent
}

public enum PhotoOrganizer {
    /// Splits photos into events: a new event starts after a gap of `gapHours` with no photos.
    /// Single stray photos are kept as their own small events.
    public static func events(_ photos: [IndexedFile], gapHours: Double = 8, calendar: Calendar = .current) -> [PhotoEvent] {
        let sorted = photos.sorted { $0.bestDate < $1.bestDate }
        var events: [PhotoEvent] = []
        var current: [IndexedFile] = []
        for p in sorted {
            if let last = current.last, p.bestDate.timeIntervalSince(last.bestDate) > gapHours * 3600 {
                events.append(PhotoEvent(photos: current))
                current = []
            }
            current.append(p)
        }
        if !current.isEmpty { events.append(PhotoEvent(photos: current)) }
        return events
    }

    public static func years(_ photos: [IndexedFile], calendar: Calendar = .current) -> [YearGroup] {
        Dictionary(grouping: photos) { calendar.component(.year, from: $0.bestDate) }
            .map { YearGroup(year: $0.key, photos: $0.value.sorted { $0.bestDate < $1.bestDate }) }
            .sorted { $0.year > $1.year }
    }

    /// Where each photo should live under `libraryRoot` for the chosen layout.
    /// `eventNames` lets the user name events ("Goa trip"); unnamed ones use the date.
    /// With `videoRoot`, videos go there (same year/event folders); a Live Photo's movie stays with its photo.
    public static func plan(_ photos: [IndexedFile], layout: PhotoLayout, libraryRoot: String, videoRoot: String? = nil,
                            eventNames: [String: String] = [:], renameByDate: Bool = false,
                            calendar: Calendar = .current) -> [PlannedMove] {
        let livePhotoMovies = videoRoot == nil || videoRoot == libraryRoot ? [] : AssetGroups.companionPaths(in: photos)
        let ym = DateFormatter(); ym.dateFormat = "yyyy-MM"; ym.calendar = calendar; ym.timeZone = calendar.timeZone
        let ymd = DateFormatter(); ymd.dateFormat = "yyyy-MM-dd"; ymd.calendar = calendar; ymd.timeZone = calendar.timeZone
        var taken = Set<String>()
        var moves: [PlannedMove] = []

        func add(_ p: IndexedFile, folder: String) {
            // Optional: "IMG_1234.HEIC" -> "2024-12-22 18.14.05.heic" (only for meaningless names).
            let name = renameByDate ? (FileNames.photoName(for: p, calendar: calendar) ?? p.name) : p.name
            let root = p.kind == .video && !livePhotoMovies.contains(p.path) ? (videoRoot ?? libraryRoot) : libraryRoot
            let target = (root as NSString).appendingPathComponent(folder + "/" + name)
            if target == p.path { taken.insert(target); return }
            let dest = FileMover.freePath(target, taken: taken)
            taken.insert(dest)
            moves.append(PlannedMove(from: p.path, to: dest))
        }

        switch layout {
        case .byYear:
            for p in photos {
                let year = calendar.component(.year, from: p.bestDate)
                add(p, folder: "\(year)/\(ym.string(from: p.bestDate))")
            }
        case .byEvent:
            for e in events(photos, calendar: calendar) {
                let year = calendar.component(.year, from: e.start)
                var folder = ymd.string(from: e.start)
                if let n = eventNames[e.id], !n.isEmpty { folder += " " + sanitize(n) }
                for p in e.photos { add(p, folder: "\(year)/\(folder)") }
            }
        }
        return moves
    }

    static func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
