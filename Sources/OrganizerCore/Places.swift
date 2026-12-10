import Foundation

/// A place name for a coordinate. The real one asks Apple's on-device geocoder; tests use fakes.
public protocol PlaceNaming: Sendable {
    func name(latitude: Double, longitude: Double) async throws -> (name: String, country: String?)?
}

/// Pins on the map: photos grouped into grid cells sized for the visible map span.
public struct PlaceCluster: Identifiable, Hashable, Sendable {
    public let id: String
    public let latitude: Double
    public let longitude: Double
    public let paths: [String]
    public var count: Int { paths.count }
}

public enum PlaceClusters {
    /// Groups photos with a location into cells of `cellDegrees`. The pin sits at the average
    /// position of its photos. Biggest first.
    public static func cluster(_ photos: [IndexedFile], cellDegrees: Double) -> [PlaceCluster] {
        let cell = max(cellDegrees, 0.0001)
        let located = photos.filter { $0.latitude != nil && $0.longitude != nil }
        let cells = Dictionary(grouping: located) { p -> String in
            "\(Int((p.latitude! / cell).rounded(.down))):\(Int((p.longitude! / cell).rounded(.down)))"
        }
        return cells.map { key, files in
            PlaceCluster(id: key, latitude: files.map { $0.latitude! }.reduce(0, +) / Double(files.count),
                         longitude: files.map { $0.longitude! }.reduce(0, +) / Double(files.count),
                         paths: files.map(\.path).sorted())
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.id < $1.id }
    }

    /// Cell size for a map showing `spanDegrees` across: about eight cells across the map.
    public static func cellSize(forSpan spanDegrees: Double) -> Double { max(0.001, spanDegrees / 8) }

    /// Key of the place-name cache: about 11 km (0.1°), so one lookup covers a town.
    public static func key(latitude: Double, longitude: Double) -> String {
        String(format: "%.1f,%.1f", (latitude * 10).rounded(.down) / 10, (longitude * 10).rounded(.down) / 10)
    }
}

/// Place names, looked up once per area and kept in the index.
public struct PlaceStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    /// Areas with photos but no name yet, busiest first.
    public func pendingKeys(limit: Int) throws -> [(key: String, latitude: Double, longitude: Double)] {
        let known = Set(try index.db.query("SELECT key FROM places").compactMap { $0.string("key") })
        var counts: [String: (Int, Double, Double)] = [:]
        for r in try index.db.query("SELECT lat, lon FROM files WHERE lat IS NOT NULL AND lon IS NOT NULL") {
            guard let la = r.double("lat"), let lo = r.double("lon") else { continue }
            let k = PlaceClusters.key(latitude: la, longitude: lo)
            guard !known.contains(k) else { continue }
            let c = counts[k] ?? (0, la, lo)
            counts[k] = (c.0 + 1, c.1, c.2)
        }
        return counts.sorted { $0.value.0 != $1.value.0 ? $0.value.0 > $1.value.0 : $0.key < $1.key }
            .prefix(limit).map { ($0.key, $0.value.1, $0.value.2) }
    }

    public func pendingCount() throws -> Int { try pendingKeys(limit: .max).count }

    /// Saves a name (nil name: looked up, nothing found; it is not asked again).
    public func save(key: String, name: String?, country: String?) throws {
        try index.db.execute("INSERT OR REPLACE INTO places (key, name, country, at) VALUES (?,?,?,?)", [key, name, country, Date()])
    }

    /// Area key → place name.
    public func names() throws -> [String: String] {
        var out: [String: String] = [:]
        for r in try index.db.query("SELECT key, name FROM places WHERE name IS NOT NULL") {
            if let k = r.string("key"), let n = r.string("name") { out[k] = n }
        }
        return out
    }

    /// Place name of a photo, from the cache.
    public static func place(of f: IndexedFile, names: [String: String]) -> String? {
        guard let la = f.latitude, let lo = f.longitude else { return nil }
        return names[PlaceClusters.key(latitude: la, longitude: lo)]
    }

    /// Places with how many photos each, most first.
    public static func list(_ photos: [IndexedFile], names: [String: String]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for p in photos { if let n = place(of: p, names: names) { counts[n, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }
}

/// Background step: names one area at a time, no faster than `minInterval` (Apple's geocoder
/// rate-limits; this stays well under it).
public final class PlaceNamer: @unchecked Sendable {
    public let store: PlaceStore
    public let naming: any PlaceNaming
    public let minInterval: TimeInterval
    private var last = Date.distantPast
    private let lock = NSLock()
    /// Lookups that failed in a row (offline, throttled). The queue gives up for the session after a few.
    public private(set) var failures = 0

    public init(store: PlaceStore, naming: any PlaceNaming, minInterval: TimeInterval = 1.5) {
        self.store = store
        self.naming = naming
        self.minInterval = minInterval
    }

    /// Names at most one area. Returns 1 when it did, 0 when nothing is left or it must wait.
    public func step(now: Date = Date()) async throws -> Int {
        let wait = lock.withLock { () -> Bool in
            let w = now.timeIntervalSince(last) < minInterval
            if !w { last = now }
            return w
        }
        guard !wait, let next = try store.pendingKeys(limit: 1).first else { return 0 }
        do {
            let found = try await naming.name(latitude: next.latitude, longitude: next.longitude)
            try store.save(key: next.key, name: found?.name, country: found?.country)
        } catch {
            // Offline or throttled: try this area again later.
            lock.withLock { failures += 1 }
            return 0
        }
        lock.withLock { failures = 0 }
        return 1
    }
}

#if canImport(MapKit)
import CoreLocation
import MapKit

/// Apple's on-device geocoder: MapKit's reverse geocoding on macOS 26+, CLGeocoder before.
public struct ApplePlaceNaming: PlaceNaming {
    public init() {}

    public func name(latitude: Double, longitude: Double) async throws -> (name: String, country: String?)? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        // MKReverseGeocodingRequest needs the macOS 26 SDK (Swift 6.2); older SDKs build the CLGeocoder path only.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            let items = try await request.mapItems
            guard let a = items.first?.addressRepresentations else { return nil }
            guard let city = a.cityName ?? a.regionName else { return nil }
            return (city, a.regionName)
        }
        #endif
        let marks = try await CLGeocoder().reverseGeocodeLocation(location)
        guard let m = marks.first, let city = m.locality ?? m.subAdministrativeArea ?? m.administrativeArea else { return nil }
        return (city, m.country)
    }
}
#endif
