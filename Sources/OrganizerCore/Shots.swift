import CoreGraphics
import Foundation
import ImageIO

/// What the image analyzer found in one photo.
public struct ShotAnalysis: Sendable, Equatable {
    /// Apple's overall aesthetics score, −1 (poor) … 1 (great); nil where not available (macOS 14).
    public var aesthetics: Double?
    /// Screenshots, receipts, whiteboards, photos of documents.
    public var isUtility: Bool
    /// Variance of the Laplacian on a small grey copy: higher is sharper.
    public var sharpness: Double
    /// Average face capture quality 0…1, nil when there are no faces.
    public var faceQuality: Double?
    public var faces: Int
    /// Faces (normalized, top-left origin) whose eyes look closed.
    public var eyesClosed: [CGRect]
    /// Image feature print, for telling similar shots apart (only for stack candidates).
    public var feature: [Float]?

    public init(aesthetics: Double? = nil, isUtility: Bool = false, sharpness: Double = 0, faceQuality: Double? = nil,
                faces: Int = 0, eyesClosed: [CGRect] = [], feature: [Float]? = nil) {
        self.aesthetics = aesthetics; self.isUtility = isUtility; self.sharpness = sharpness
        self.faceQuality = faceQuality; self.faces = faces; self.eyesClosed = eyesClosed; self.feature = feature
    }
}

/// Looks at photos. The real one uses Vision; tests use fakes.
public protocol ShotAnalyzing: Sendable {
    func analyze(_ url: URL, wantFeature: Bool) throws -> ShotAnalysis
}

/// A photo's stored score, with what the grid and stacks need.
public struct ShotScore: Sendable, Equatable {
    public let path: String
    public let analysis: ShotAnalysis
    public init(path: String, analysis: ShotAnalysis) { self.path = path; self.analysis = analysis }
}

// MARK: Storage

public struct ShotStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    /// Fingerprinted photos with no score yet (or changed since), newest first.
    public func photosNeedingScores(limit: Int) throws -> [IndexedFile] {
        try index.db.query("""
            SELECT f.* FROM files f LEFT JOIN shot_scores s ON s.path = f.path
            WHERE f.kind='photo' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND f.fingerprinted IS NOT NULL AND (s.path IS NULL OR s.modified != f.modified)
            ORDER BY COALESCE(f.captured, f.modified) DESC LIMIT ?
            """, [limit]).map(FileIndex.decode)
    }

    public func pendingCount() throws -> Int {
        Int(try index.db.query("""
            SELECT COUNT(*) AS n FROM files f LEFT JOIN shot_scores s ON s.path = f.path
            WHERE f.kind='photo' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND f.fingerprinted IS NOT NULL AND (s.path IS NULL OR s.modified != f.modified)
            """).first?.int("n") ?? 0)
    }

    public func save(_ a: ShotAnalysis, for f: IndexedFile) throws {
        let eyes = a.eyesClosed.map { "\($0.minX),\($0.minY),\($0.width),\($0.height)" }.joined(separator: ";")
        try index.db.execute("""
            INSERT OR REPLACE INTO shot_scores (path, modified, aesthetics, utility, sharpness, face_quality, faces,
                eyes_closed, feature, analyzed) VALUES (?,?,?,?,?,?,?,?,?,?)
            """, [f.path, f.modified, a.aesthetics, a.isUtility, a.sharpness, a.faceQuality, a.faces, eyes,
                  a.feature.map(FeatureCoding.encode), Date()])
        try index.setMeta("stacks_dirty", "1")
    }

    /// All scores. Feature prints are only read when `features` is true (they are large).
    public func scores(features: Bool = true) throws -> [String: ShotAnalysis] {
        var out: [String: ShotAnalysis] = [:]
        let columns = features ? "*" : "path, aesthetics, utility, sharpness, face_quality, faces, eyes_closed"
        for r in try index.db.query("SELECT \(columns) FROM shot_scores") {
            guard let p = r.string("path") else { continue }
            let eyes = (r.string("eyes_closed") ?? "").split(separator: ";").compactMap { s -> CGRect? in
                let v = s.split(separator: ",").compactMap { Double($0) }
                return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
            }
            out[p] = ShotAnalysis(aesthetics: r.double("aesthetics"), isUtility: (r.int("utility") ?? 0) != 0,
                                  sharpness: r.double("sharpness") ?? 0, faceQuality: r.double("face_quality"),
                                  faces: Int(r.int("faces") ?? 0), eyesClosed: eyes,
                                  feature: r.string("feature").flatMap(FeatureCoding.decode))
        }
        return out
    }

    /// Bumped when the grouping rules change, so stacks are rebuilt once with the new rules.
    public static let stacksVersion = "2"

    /// True when scores or the grouping rules changed since stacks were last built.
    public var stacksNeedRebuild: Bool {
        index.meta("stacks_dirty") == "1" || index.meta("stacks_version") != Self.stacksVersion
    }

    /// Replaces all stacks. `groups` are path lists; the first path of each is the suggested best.
    public func saveStacks(_ groups: [[String]]) throws {
        try index.db.transaction {
            try index.db.execute("DELETE FROM stacks")
            for g in groups {
                guard let first = g.first else { continue }
                let id = "s" + String(first.hashValue & 0x7fffffff, radix: 36) + String(g.count)
                for p in g { try index.db.execute("INSERT OR REPLACE INTO stacks (path, stack_id, best) VALUES (?,?,?)", [p, id, p == first]) }
            }
            try index.setMeta("stacks_dirty", "0")
            try index.setMeta("stacks_version", Self.stacksVersion)
        }
    }

    /// Stack id → paths, best first.
    public func stacks() throws -> [String: [String]] {
        var out: [String: [(String, Bool)]] = [:]
        for r in try index.db.query("SELECT path, stack_id, best FROM stacks") {
            guard let p = r.string("path"), let id = r.string("stack_id") else { continue }
            out[id, default: []].append((p, (r.int("best") ?? 0) != 0))
        }
        return out.mapValues { $0.sorted { a, b in a.1 != b.1 ? a.1 : a.0 < b.0 }.map(\.0) }
    }

    /// The user's ticks (path → keep).
    public func keepChoices() throws -> [String: Bool] {
        var out: [String: Bool] = [:]
        for r in try index.db.query("SELECT path, keep FROM stack_keep") {
            if let p = r.string("path") { out[p] = (r.int("keep") ?? 0) != 0 }
        }
        return out
    }

    public func setKeep(_ keep: Bool, path: String) throws {
        try index.db.execute("INSERT OR REPLACE INTO stack_keep (path, keep) VALUES (?,?)", [path, keep])
    }
}

/// Feature prints stored compactly: half-precision floats, base64.
public enum FeatureCoding {
    public static func encode(_ v: [Float]) -> String {
        var halves = v.map { Float16($0).bitPattern }
        return Data(bytes: &halves, count: halves.count * 2).base64EncodedString()
    }

    public static func decode(_ s: String) -> [Float]? {
        guard let d = Data(base64Encoded: s), d.count % 2 == 0 else { return nil }
        return d.withUnsafeBytes { raw in raw.bindMemory(to: UInt16.self).map { Float(Float16(bitPattern: $0)) } }
    }

    public static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var sum: Float = 0
        for i in a.indices { let d = a[i] - b[i]; sum += d * d }
        return sum.squareRoot()
    }
}

// MARK: Grouping into stacks

public enum ShotStacks {
    /// Photos taken this close together can be one stack.
    public static let maxGapSeconds: Double = 120
    /// Feature distance under which two shots look alike. Tuned with Vision feature prints on 28
    /// macOS desktop photos and burst-like copies of each: small shifts, zoom and exposure changes
    /// measured 0.05–0.48; different scenes 0.50 at the closest (beach vs lake), 1.04 on average.
    /// A 2° tilt (up to 0.62) or a very blurred shot (≈1.0) is left out of the stack rather than
    /// risk grouping different scenes; the time limit keeps unrelated photos apart anyway.
    public static let similarityThreshold: Float = 0.48

    /// Photos that have another photo within `maxGapSeconds` (by capture time): the only ones that
    /// need a feature print. Photos without a capture date are left out (copied files share dates).
    public static func candidates(_ photos: [IndexedFile]) -> Set<String> {
        let dated = photos.filter { $0.captured != nil }.sorted { $0.captured! < $1.captured! }
        var out = Set<String>()
        for i in dated.indices {
            let t = dated[i].captured!
            if i > 0, t.timeIntervalSince(dated[i - 1].captured!) <= maxGapSeconds { out.insert(dated[i].path); out.insert(dated[i - 1].path) }
        }
        return out
    }

    /// Shots this close in time (a burst) may differ more: a blurred or darker frame of the same
    /// scene measured 0.45–0.61 on test bursts, while different scenes start at about 0.50, which
    /// only matters for shots seconds apart.
    public static let burstSeconds: Double = 15
    public static let burstThreshold: Float = 0.65

    /// Groups look-alike photos taken close together. Two shots are linked when they are within
    /// `maxGap` of each other and look alike (a looser bar inside a burst); stacks are the linked
    /// sets, so one odd frame in the middle does not split a stack. Exact copies (same fingerprint)
    /// count once: the duplicates screen handles those. Returns stacks of two or more paths, in time order.
    public static func group(_ photos: [IndexedFile], features: [String: [Float]],
                             threshold: Float = similarityThreshold, maxGap: Double = maxGapSeconds,
                             burstThreshold: Float = burstThreshold, burstGap: Double = burstSeconds) -> [[String]] {
        var seenSha = Set<String>()
        let dated = photos.filter { $0.captured != nil && features[$0.path] != nil }
            .sorted { $0.captured! != $1.captured! ? $0.captured! < $1.captured! : $0.path < $1.path }
            .filter { $0.sha256.isEmpty || seenSha.insert($0.sha256).inserted }
        var parent = Array(dated.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in dated.indices {
            var j = i + 1
            while j < dated.count {
                let gap = dated[j].captured!.timeIntervalSince(dated[i].captured!)
                if gap > maxGap { break }
                let limit = gap <= burstGap ? max(threshold, burstThreshold) : threshold
                if FeatureCoding.distance(features[dated[i].path]!, features[dated[j].path]!) <= limit {
                    let a = root(i), b = root(j)
                    if a != b { parent[max(a, b)] = min(a, b) }
                }
                j += 1
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in dated.indices { groups[root(i), default: []].append(i) }
        return groups.values.filter { $0.count >= 2 }
            .map { $0.sorted() }
            .sorted { $0[0] < $1[0] }
            .map { $0.map { dated[$0].path } }
    }
}

// MARK: Picking the best shot

public struct RankedShot: Sendable, Equatable {
    public let path: String
    public let score: Double
    /// Why it is the best ("Sharpest · everyone's eyes open · 12 MP") or why not ("Slightly blurry").
    public let reasons: [String]
    public var reasonText: String { reasons.joined(separator: " · ") }
}

public enum ShotRanking {
    /// Ranks the shots of one stack, best first. `pixels` gives each photo's pixel count and
    /// `eyesClosedNames` the people whose eyes are closed (names, or "someone").
    public static func rank(_ shots: [ShotScore], pixels: [String: Int],
                            eyesClosedNames: [String: [String]] = [:]) -> [RankedShot] {
        guard !shots.isEmpty else { return [] }
        let maxSharp = max(shots.map(\.analysis.sharpness).max() ?? 0, 0.000_001)
        let maxPixels = max(shots.map { pixels[$0.path] ?? 0 }.max() ?? 0, 1)
        let maxAesthetics = shots.compactMap(\.analysis.aesthetics).max()

        func value(_ s: ShotScore) -> Double {
            let a = s.analysis
            let aesthetics = a.aesthetics.map { ($0 + 1) / 2 } ?? 0.5
            let sharp = a.sharpness / maxSharp
            let face = a.faceQuality ?? 0.5
            let res = Double(pixels[s.path] ?? 0) / Double(maxPixels)
            let closedShare = a.faces > 0 ? Double(a.eyesClosed.count) / Double(a.faces) : 0
            return 0.40 * aesthetics + 0.30 * sharp + 0.15 * face + 0.15 * res - 0.6 * closedShare
        }

        let ordered = shots.sorted { a, b in
            let va = value(a), vb = value(b)
            return va != vb ? va > vb : a.path < b.path
        }
        let best = ordered[0]
        return ordered.enumerated().map { i, s in
            let a = s.analysis
            var reasons: [String] = []
            let sharp = a.sharpness / maxSharp
            let mp = Double(pixels[s.path] ?? 0) / 1_000_000
            if i == 0 {
                if sharp >= 0.999 { reasons.append("Sharpest") }
                if a.faces > 0 && a.eyesClosed.isEmpty { reasons.append(a.faces == 1 ? "eyes open" : "everyone's eyes open") }
                if let m = maxAesthetics, let v = a.aesthetics, v >= m { reasons.append(reasons.isEmpty ? "Best looking" : "best looking") }
                if mp >= 1 { reasons.append("\(Int(mp.rounded())) MP") }
                if reasons.isEmpty { reasons.append("Best of these") }
            } else {
                if sharp < 0.4 { reasons.append("Blurry") } else if sharp < 0.7 { reasons.append("Slightly blurry") }
                if !a.eyesClosed.isEmpty {
                    let names = eyesClosedNames[s.path] ?? []
                    reasons.append(names.isEmpty ? "Eyes closed" : "Eyes closed: " + names.joined(separator: ", "))
                }
                if let v = a.aesthetics, let b = best.analysis.aesthetics, b - v > 0.25 { reasons.append("Not as well composed") }
                let bestPixels = pixels[best.path] ?? 0
                if bestPixels > 0, Double(pixels[s.path] ?? 0) < 0.7 * Double(bestPixels) { reasons.append("Lower resolution") }
                if reasons.isEmpty { reasons.append("Almost the same as the best one") }
            }
            return RankedShot(path: s.path, score: value(s), reasons: reasons)
        }
    }

    /// Paths to keep in a stack: the user's ticks where set, else the best one only.
    public static func kept(_ ranked: [RankedShot], choices: [String: Bool]) -> Set<String> {
        var keep = Set<String>()
        for (i, r) in ranked.enumerated() {
            if choices[r.path] ?? (i == 0) { keep.insert(r.path) }
        }
        return keep
    }
}

// MARK: Sharpness

public enum Sharpness {
    /// Variance of the 4-neighbour Laplacian over a grey image (`width`×`height`, one byte per pixel).
    public static func laplacianVariance(gray: [UInt8], width: Int, height: Int) -> Double {
        guard width > 2, height > 2, gray.count >= width * height else { return 0 }
        var sum = 0.0, sumSq = 0.0
        var n = 0.0
        for y in 1..<(height - 1) {
            let row = y * width
            for x in 1..<(width - 1) {
                let c = Int(gray[row + x])
                let l = Int(gray[row + x - 1]) + Int(gray[row + x + 1]) + Int(gray[row - width + x]) + Int(gray[row + width + x]) - 4 * c
                let v = Double(l)
                sum += v; sumSq += v * v; n += 1
            }
        }
        let mean = sum / n
        return sumSq / n - mean * mean
    }

    /// Sharpness of an image, measured on a copy at most `maxPixel` wide.
    public static func of(_ image: CGImage, maxPixel: Int = 512) -> Double {
        let scale = min(1, Double(maxPixel) / Double(max(image.width, image.height)))
        let w = max(3, Int(Double(image.width) * scale)), h = max(3, Int(Double(image.height) * scale))
        var buf = [UInt8](repeating: 0, count: w * h)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? laplacianVariance(gray: buf, width: w, height: h) : 0
    }
}

// MARK: Background step

/// Phase of the background queue: scores photos, then rebuilds stacks when scores changed.
public final class ShotScanner: @unchecked Sendable {
    public let store: ShotStore
    public let analyzer: any ShotAnalyzing
    private let lock = NSLock()
    private var candidates: Set<String>?

    public init(store: ShotStore, analyzer: any ShotAnalyzing) {
        self.store = store
        self.analyzer = analyzer
    }

    /// Scores up to `limit` photos; when none are left, rebuilds stacks once if needed.
    /// Returns the work done (0: nothing to do).
    public func step(limit: Int) throws -> Int {
        let batch = try store.photosNeedingScores(limit: limit)
        if !batch.isEmpty {
            let wanted = candidateSet()
            for f in batch {
                if store.index.skipIfInCloud(f) { continue }
                let a = (try? analyzer.analyze(f.url, wantFeature: wanted.contains(f.path))) ?? ShotAnalysis()
                try store.save(a, for: f)
            }
            return batch.count
        }
        if store.stacksNeedRebuild {
            try rebuildStacks()
            return 1
        }
        return 0
    }

    public func rebuildStacks() throws {
        let photos = try store.index.files(kind: .photo)
        let scores = try store.scores()
        let features = scores.compactMapValues(\.feature)
        let pixels = Dictionary(photos.map { ($0.path, $0.pixelCount) }, uniquingKeysWith: { a, _ in a })
        let groups = ShotStacks.group(photos, features: features).map { g -> [String] in
            ShotRanking.rank(g.compactMap { p in scores[p].map { ShotScore(path: p, analysis: $0) } }, pixels: pixels).map(\.path)
        }
        try store.saveStacks(groups)
        lock.lock(); candidates = nil; lock.unlock()
    }

    private func candidateSet() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        if let candidates { return candidates }
        let c = ShotStacks.candidates((try? store.index.files(kind: .photo)) ?? [])
        candidates = c
        return c
    }
}
