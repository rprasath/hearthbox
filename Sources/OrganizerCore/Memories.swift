import Foundation

/// An album made from the library. Nothing on disk changes; it is a list of photos.
public struct MemoryAlbum: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case growingUp, trip, onThisDay, bestOfYear, user }

    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let items: [IndexedFile]
    /// Caption per photo path ("Age 2 · Mar 2023").
    public let captions: [String: String]
    /// The user album's id, for adding and removing photos.
    public let albumID: Int64?

    public init(id: String, kind: Kind, title: String, subtitle: String, items: [IndexedFile],
                captions: [String: String] = [:], albumID: Int64? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.subtitle = subtitle
        self.items = items; self.captions = captions; self.albumID = albumID
    }

    public var cover: IndexedFile? { items.last ?? items.first }
}

public enum Memories {
    // MARK: Children

    static let childWords = ["child", "son", "daughter", "kid", "baby", "grandson", "granddaughter"]

    /// Family members who are children: relationship says so, or born less than 18 years ago.
    public static func isChild(_ p: FamilyProfile, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let rel = p.relationship.lowercased()
        if childWords.contains(where: { rel.contains($0) }) { return true }
        if let dob = p.dateOfBirth, let years = calendar.dateComponents([.year], from: dob, to: now).year { return years < 18 }
        return false
    }

    /// "Newborn", "3 months", "Age 1", "Age 1½", "Age 3¾".
    public static func ageCaption(birth: Date, at date: Date, calendar: Calendar = .current) -> String {
        let months = max(0, calendar.dateComponents([.month], from: birth, to: date).month ?? 0)
        if months < 1 { return "Newborn" }
        if months < 12 { return months == 1 ? "1 month" : "\(months) months" }
        let years = months / 12, rest = months % 12
        let frac = rest < 3 ? "" : rest < 6 ? "¼" : rest < 9 ? "½" : "¾"
        return "Age \(years)\(frac)"
    }

    /// Start of each period, in months of age: the first year in small steps, then every six
    /// months to age 3, then yearly.
    public static func periodStarts(upTo months: Int) -> [Int] {
        var out = [0, 1, 3, 6, 9, 12, 18, 24, 30, 36]
        var m = 48
        while m <= months { out.append(m); m += 12 }
        return out.filter { $0 <= max(0, months) }
    }

    /// "<Name> growing up": the best photo of each period of the child's life, with age captions.
    /// `photosOfChild` are the photos the child is in (from People); `score` ranks them.
    public static func growingUp(_ child: FamilyProfile, photosOfChild: [IndexedFile],
                                 score: (IndexedFile) -> Double?, now: Date = Date(),
                                 calendar: Calendar = .current) -> MemoryAlbum? {
        guard let birth = child.dateOfBirth, !photosOfChild.isEmpty else { return nil }
        let ageMonths = calendar.dateComponents([.month], from: birth, to: now).month ?? 0
        let starts = periodStarts(upTo: ageMonths)
        let monthFmt = DateFormatter(); monthFmt.calendar = calendar; monthFmt.setLocalizedDateFormatFromTemplate("MMM yyyy")
        var picked: [IndexedFile] = []
        var captions: [String: String] = [:]
        for (i, start) in starts.enumerated() {
            guard let from = calendar.date(byAdding: .month, value: start, to: birth) else { continue }
            let to = i + 1 < starts.count ? calendar.date(byAdding: .month, value: starts[i + 1], to: birth)! : .distantFuture
            let inPeriod = photosOfChild.filter { $0.bestDate >= from && $0.bestDate < to }
            guard let best = inPeriod.max(by: { a, b in
                let sa = score(a) ?? 0, sb = score(b) ?? 0
                return sa != sb ? sa < sb : a.bestDate > b.bestDate
            }) else { continue }
            picked.append(best)
            captions[best.path] = "\(ageCaption(birth: birth, at: best.bestDate, calendar: calendar)) · \(monthFmt.string(from: best.bestDate))"
        }
        guard !picked.isEmpty else { return nil }
        let since = monthFmt.string(from: picked.first!.bestDate)
        return MemoryAlbum(id: "grow-\(child.id)", kind: .growingUp, title: "\(child.name) growing up",
                           subtitle: "\(since) to now · \(photosOfChild.count.formatted()) photos",
                           items: picked, captions: captions)
    }

    // MARK: Trips

    /// Kilometres between two coordinates.
    public static func distanceKm(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let r = 6371.0, toRad = Double.pi / 180
        let dLat = (b.0 - a.0) * toRad, dLon = (b.1 - a.1) * toRad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.0 * toRad) * cos(b.0 * toRad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    /// Where most photos with a location were taken (centre of the busiest half-degree cell).
    public static func home(_ photos: [IndexedFile]) -> (Double, Double)? {
        let located = photos.compactMap { p -> (Double, Double)? in
            guard let la = p.latitude, let lo = p.longitude else { return nil }
            return (la, lo)
        }
        guard !located.isEmpty else { return nil }
        let cells = Dictionary(grouping: located) { "\(Int((($0.0) * 2).rounded(.down))),\(Int((($0.1) * 2).rounded(.down)))" }
        guard let busiest = cells.max(by: { $0.value.count != $1.value.count ? $0.value.count < $1.value.count : $0.key > $1.key })?.value
        else { return nil }
        let lat = busiest.map(\.0).reduce(0, +) / Double(busiest.count)
        let lon = busiest.map(\.1).reduce(0, +) / Double(busiest.count)
        return (lat, lon)
    }

    /// Events (runs of photos) mostly taken more than `awayKm` from home. Newest first.
    public static func trips(_ photos: [IndexedFile], gapHours: Double = 8, awayKm: Double = 100, minPhotos: Int = 5,
                             placeName: (IndexedFile) -> String? = { _ in nil }) -> [MemoryAlbum] {
        guard let home = home(photos) else { return [] }
        return PhotoOrganizer.events(photos, gapHours: gapHours).compactMap { e -> MemoryAlbum? in
            let located = e.photos.filter { $0.latitude != nil && $0.longitude != nil }
            guard e.photos.count >= minPhotos, !located.isEmpty else { return nil }
            let away = located.filter { distanceKm(home, ($0.latitude!, $0.longitude!)) > awayKm }
            guard away.count * 2 > located.count else { return nil }
            let names = away.compactMap(placeName)
            let place = Dictionary(grouping: names, by: { $0 }).max { $0.value.count < $1.value.count }?.key
            return MemoryAlbum(id: "trip-\(e.id)", kind: .trip, title: place.map { "\($0) trip" } ?? "Trip, \(e.dateLabel)",
                               subtitle: "\(e.dateLabel) · \(e.photos.count.formatted()) photos", items: e.photos)
        }
        .reversed()
    }

    // MARK: On this day, best of the year

    /// Photos taken on this day (month and day) in earlier years.
    public static func onThisDay(_ items: [IndexedFile], now: Date = Date(), calendar: Calendar = .current) -> MemoryAlbum? {
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        let hits = items.filter {
            let c = calendar.dateComponents([.year, .month, .day], from: $0.bestDate)
            return c.month == today.month && c.day == today.day && (c.year ?? 0) < (today.year ?? 0)
        }.sorted { $0.bestDate < $1.bestDate }
        guard !hits.isEmpty else { return nil }
        let f = DateFormatter(); f.calendar = calendar; f.setLocalizedDateFormatFromTemplate("MMM d")
        return MemoryAlbum(id: "otd", kind: .onThisDay, title: "On this day",
                           subtitle: "\(f.string(from: now)) in past years · \(hits.count.formatted()) photos", items: hits)
    }

    /// The `count` best-rated photos of a year (only scored photos; utility photos left out).
    public static func bestOf(year: Int, _ photos: [IndexedFile], scores: [String: ShotAnalysis], count: Int = 100,
                              calendar: Calendar = .current) -> MemoryAlbum? {
        let ranked = photos.filter { calendar.component(.year, from: $0.bestDate) == year }
            .compactMap { p -> (IndexedFile, Double)? in
                guard let s = scores[p.path], !s.isUtility, let a = s.aesthetics else { return nil }
                return (p, a)
            }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path < $1.0.path }
            .prefix(count)
        guard ranked.count >= 10 else { return nil }
        return MemoryAlbum(id: "best-\(year)", kind: .bestOfYear, title: "Best of \(year)",
                           subtitle: "\(ranked.count) top-rated photos", items: ranked.map(\.0).sorted { $0.bestDate < $1.bestDate })
    }
}
