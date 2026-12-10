import Foundation

/// A version like 0.2.0 or v1.10.3-beta. Missing parts count as 0; a pre-release suffix sorts
/// before the same version without one.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]
    public let prerelease: String?

    public init?(_ s: String) {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        let split = t.split(separator: "-", maxSplits: 1).map(String.init)
        guard let core = split.first, !core.isEmpty else { return nil }
        let nums = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !nums.isEmpty, !nums.contains(where: { $0 == nil }) else { return nil }
        parts = nums.map { $0! }
        prerelease = split.count > 1 ? split[1] : nil
    }

    public var description: String { parts.map(String.init).joined(separator: ".") + (prerelease.map { "-\($0)" } ?? "") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil), (nil, _?): return false
        case (_?, nil): return true
        case let (x?, y?): return x.compare(y, options: .numeric) == .orderedAscending
        }
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// The newest release on GitHub.
public struct ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let tag: String
    public let name: String
    public let pageURL: URL
}

/// Asks GitHub for the latest release of Hearthbox: no account, no keys, nothing about the user is
/// sent. Any failure (offline, private repo 404, rate limit, odd JSON) is silent: nil.
public enum UpdateCheck {
    public static let repository = "rprasath/hearthbox"
    public static let interval: TimeInterval = 24 * 3600
    public static var latestURL: URL { URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }

    /// Automatic checks run at most once a day.
    public static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }

    /// Reads GitHub's /releases/latest answer. Drafts and pre-releases are ignored.
    public static func parse(_ data: Data) -> ReleaseInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String, let version = AppVersion(tag),
              let page = (obj["html_url"] as? String).flatMap(URL.init(string:)),
              (obj["draft"] as? Bool) != true, (obj["prerelease"] as? Bool) != true else { return nil }
        let name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Hearthbox \(version)"
        return ReleaseInfo(version: version, tag: tag, name: name, pageURL: page)
    }

    /// The release, if it is newer than `current`.
    public static func newer(_ release: ReleaseInfo?, than current: String) -> ReleaseInfo? {
        guard let release, let mine = AppVersion(current) else { return nil }
        return mine < release.version ? release : nil
    }

    /// Fetches the latest release; nil on any error.
    public static func fetchLatest(session: URLSession = .shared) async -> ReleaseInfo? {
        var req = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Hearthbox-update-check", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }
}
