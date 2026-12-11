import Foundation
#if canImport(IOKit)
import IOKit.ps
#endif

/// One kind of background work.
public enum BackgroundJob: String, CaseIterable, Codable, Sendable {
    case fingerprintDocuments, fingerprintMedia, searchIndex, thumbnails, aiReading, faces, scoring,
         videoDurations, documentText, importantDates, photoContent, places, pool

    public enum Lane: String, Sendable { case documents, photos }

    /// Which lane does it in Faster mode. Each file kind belongs to one lane, so no file is worked on twice.
    public var lane: Lane {
        switch self {
        case .fingerprintDocuments, .searchIndex, .aiReading, .documentText, .importantDates: return .documents
        case .fingerprintMedia, .thumbnails, .faces, .scoring, .videoDurations, .photoContent, .places, .pool: return .photos
        }
    }

    /// The switch in Settings that turns it on or off.
    public var toggle: BackgroundToggle? {
        switch self {
        case .fingerprintDocuments, .fingerprintMedia: return .fingerprints
        case .thumbnails: return .thumbnails
        case .aiReading: return .aiSorting
        case .documentText: return .documentText
        case .importantDates: return .importantDates
        case .faces: return .faces
        case .scoring, .videoDurations: return .photoQuality
        case .photoContent: return .photoContent
        case .places: return nil  // its own setting (Look up place names)
        case .searchIndex: return nil  // cheap and needed for search: always on
        case .pool: return nil  // the backup pool: Pause stops it
        }
    }

    public var label: String {
        switch self {
        case .fingerprintDocuments: return "Fingerprinting documents"
        case .fingerprintMedia: return "Fingerprinting photos and videos"
        case .searchIndex: return "Updating search"
        case .thumbnails: return "Preparing thumbnails"
        case .aiReading: return "AI reading documents"
        case .faces: return "Finding faces"
        case .scoring: return "Checking photo quality"
        case .videoDurations: return "Reading video lengths"
        case .documentText: return "Reading document text"
        case .importantDates: return "Finding important dates"
        case .photoContent: return "Looking at photos for search"
        case .places: return "Looking up places"
        case .pool: return "Copying to the backup pool"
        }
    }
}

/// The switches in Settings > Background work.
public enum BackgroundToggle: String, CaseIterable, Codable, Sendable, Identifiable {
    case fingerprints, thumbnails, aiSorting, documentText, importantDates, faces, photoQuality, photoContent
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .fingerprints: return "Fingerprints"
        case .thumbnails: return "Thumbnails"
        case .aiSorting: return "AI document sorting"
        case .documentText: return "Document text and OCR"
        case .importantDates: return "Important dates"
        case .faces: return "Faces"
        case .photoQuality: return "Photo quality and similar shots"
        case .photoContent: return "What's in photos (search)"
        }
    }
    public var detail: String {
        switch self {
        case .fingerprints: return "Needed for duplicates and backup: files without a fingerprint are not checked for copies or backed up."
        case .thumbnails: return "Without them the photo grid is slower the first time."
        case .aiSorting: return "Suggestions in To sort."
        case .documentText: return "Searching inside documents, Ask, and important dates."
        case .importantDates: return "Coming up on Today and By Person."
        case .faces: return "People in photos."
        case .photoQuality: return "Best photos, similar shots, video lengths."
        case .photoContent: return "Finding photos by what is in them."
        }
    }
}

public enum WorkPriority: String, CaseIterable, Codable, Sendable {
    case balanced, documentsFirst, photosFirst
    public var label: String {
        switch self {
        case .balanced: return "Balanced"
        case .documentsFirst: return "Documents first"
        case .photosFirst: return "Photos first"
        }
    }
}

public enum WorkSpeed: String, CaseIterable, Codable, Sendable {
    case gentle, faster
    public var label: String { self == .gentle ? "Gentle" : "Faster when plugged in" }
}

/// What the Mac's power is like now.
public struct PowerState: Equatable, Sendable {
    public var onACPower: Bool
    public var lowPowerMode: Bool
    /// Thermal state serious or critical.
    public var hot: Bool
    public init(onACPower: Bool, lowPowerMode: Bool = false, hot: Bool = false) {
        self.onACPower = onACPower; self.lowPowerMode = lowPowerMode; self.hot = hot
    }

    public static var current: PowerState {
        let p = ProcessInfo.processInfo
        let hot = p.thermalState == .serious || p.thermalState == .critical
        return PowerState(onACPower: isOnACPower(), lowPowerMode: p.isLowPowerModeEnabled, hot: hot)
    }

    static func isOnACPower() -> Bool {
        #if canImport(IOKit)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
        #else
        return true
        #endif
    }
}

/// Decides what background work runs, in what order and in how many lanes. The app runs the
/// steps; the rules are here and tested.
public struct BackgroundScheduler: Sendable {
    public var priority: WorkPriority
    public var speed: WorkSpeed
    /// Switches that are off.
    public var off: Set<BackgroundToggle>
    public var lookUpPlaces: Bool
    /// With a priority, the other side still gets a turn every this many rounds.
    public var otherSideEvery = 4
    /// During the guided setup only fingerprints (and the cheap name search) run: thumbnails,
    /// faces, text and AI wait for step 7, so they are made once per unique file in the library
    /// instead of for every old copy. Backups already set up keep running.
    public var setupStage = false
    /// Backup 1 and 2 replaced the pool: its job no longer runs.
    public var poolOff = false
    public static let setupJobs: Set<BackgroundJob> = [.fingerprintDocuments, .fingerprintMedia, .searchIndex, .pool]

    public init(priority: WorkPriority = .balanced, speed: WorkSpeed = .gentle, off: Set<BackgroundToggle> = [], lookUpPlaces: Bool = false) {
        self.priority = priority; self.speed = speed; self.off = off; self.lookUpPlaces = lookUpPlaces
    }

    public func isEnabled(_ job: BackgroundJob) -> Bool {
        if setupStage && !Self.setupJobs.contains(job) { return false }
        if poolOff && job == .pool { return false }
        if job == .places { return lookUpPlaces }
        return job.toggle.map { !off.contains($0) } ?? true
    }

    /// Two lanes only in Faster mode, on power, not in Low Power Mode and not running hot.
    public func lanes(power: PowerState) -> Int {
        speed == .faster && power.onACPower && !power.lowPowerMode && !power.hot ? 2 : 1
    }

    /// The order of one lane's jobs (all jobs when there is one lane), before the priority rule.
    static let documentJobs: [BackgroundJob] = [.fingerprintDocuments, .searchIndex, .aiReading, .documentText, .importantDates]
    static let photoJobs: [BackgroundJob] = [.fingerprintMedia, .thumbnails, .faces, .scoring, .videoDurations, .photoContent, .places, .pool]
    /// Balanced, one lane: as before, but fingerprints are one batch per round instead of blocking everything.
    static let balancedOrder: [BackgroundJob] = [.fingerprintDocuments, .fingerprintMedia, .searchIndex, .thumbnails, .aiReading,
                                                 .faces, .scoring, .videoDurations, .documentText, .importantDates,
                                                 .photoContent, .places, .pool]

    /// The jobs of a lane that come first, and the ones that wait.
    public func groups(lane: BackgroundJob.Lane?) -> (first: [BackgroundJob], then: [BackgroundJob]) {
        let pick: ([BackgroundJob]) -> [BackgroundJob] = { $0.filter(self.isEnabled) }
        if let lane { return (pick(lane == .documents ? Self.documentJobs : Self.photoJobs), []) }
        switch priority {
        case .balanced: return (pick(Self.balancedOrder), [])
        case .documentsFirst: return (pick(Self.documentJobs), pick(Self.photoJobs))
        case .photosFirst: return (pick(Self.photoJobs), pick(Self.documentJobs))
        }
    }

    /// Bigger batches for the side that comes first.
    public func isBoosted(_ job: BackgroundJob) -> Bool {
        switch priority {
        case .balanced: return false
        case .documentsFirst: return job.lane == .documents
        case .photosFirst: return job.lane == .photos
        }
    }

    /// Runs one round of a lane (nil: the only lane). `step` does a batch of the job and returns how
    /// much it did. The side that waits runs only when the first side had nothing to do, or every
    /// `otherSideEvery` rounds. Returns whether anything was done.
    public func round(_ n: Int, lane: BackgroundJob.Lane? = nil, isCancelled: () -> Bool = { false },
                      step: (BackgroundJob, _ boosted: Bool) async -> Int) async -> Bool {
        let (first, then) = groups(lane: lane)
        var worked = false
        for job in first {
            if isCancelled() { return worked }
            if await step(job, isBoosted(job)) > 0 { worked = true }
        }
        guard !then.isEmpty, !worked || n % otherSideEvery == 0 else { return worked }
        for job in then {
            if isCancelled() { return worked }
            if await step(job, false) > 0 { worked = true }
        }
        return worked
    }
}
