import AppKit
import OrganizerCore
import PDFKit
import Vision

extension AppModel {
    var photosAccessOK: Bool { [.allowed, .limited].contains(ApplePhotosLibrary.access) }

    /// Finds candidates. With `analyze`, also reads the local thumbnails of photos not analyzed yet
    /// (in the background, a batch at a time) and refreshes as it goes.
    func refreshRelief(analyze: Bool) {
        reliefTask?.cancel()
        let index = self.index, libraryRoots = config.libraryRoots, settings = config.relief
        let archive: ReliefArchive? = reliefArchive
        let engine = makePoolEngine()
        let readPhotos = photosAccessOK
        let mobile = homePath + "/Library/Mobile Documents/"
        reliefStatus = "Looking through Photos and iCloud Drive…"
        reliefTask = Task.detached(priority: .utility) { [weak self] in
            let store = ReliefFactsStore(index: index)
            var family: [VNFeaturePrintObservationBox]? = nil
            for round in 0..<10_000 {
                if Task.isCancelled { return }
                let hashes = Dictionary(((try? ApplePhotosStore(index: index).all()) ?? []).compactMap { a in a.perceptualHash.map { (a.id, $0) } },
                                        uniquingKeysWith: { a, _ in a })
                let assets = readPhotos ? ApplePhotosRelief.assets(store: store, hashes: hashes) : []
                let files = (try? index.files()) ?? []
                let drive = files.filter { $0.path.hasPrefix(mobile) }
                let pool = (try? engine?.verifiedPoolCopies()) ?? [:]
                let copies = libraryRoots.isEmpty ? [:] : OneLibrary.copiesOutside(poolCopies: pool, files: files, libraryRoots: libraryRoots)
                let found = ICloudRelief.candidates(assets, driveFiles: drive, copiesOutside: copies, settings: settings)
                let archived = (try? archive?.archived()) ?? [:]
                let removable = Set((try? archive?.removable(Array(archived.keys), poolCopies: pool)) ?? [])
                let toAnalyze = assets.filter { !$0.isVideo && $0.analysis == nil }.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }.map(\.id)
                let byID = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                await MainActor.run {
                    guard let self else { return }
                    self.reliefItems = found
                    self.reliefArchived = archived
                    self.reliefRemovable = removable
                    self.reliefAssetsByID = byID
                    self.reliefAnalysisLeft = analyze ? toAnalyze.count : 0
                    self.reliefStatus = analyze && !toAnalyze.isEmpty ? "Looking at \(toAnalyze.count.formatted()) photos on this Mac (bursts, people, receipts)…" : nil
                }
                guard analyze, !toAnalyze.isEmpty, !Task.isCancelled else { return }
                if family == nil { family = [VNFeaturePrintObservationBox(ReliefVision.familyPrints(index: index))] }
                let prints = family?.first?.prints ?? []
                // Bigger batches between refreshes as it goes.
                _ = ApplePhotosRelief.analyze(toAnalyze, store: store, family: prints.isEmpty ? nil : prints, limit: min(400, 50 * (round + 1)))
            }
        }
    }

    /// Exports originals to the library's "Archive from iCloud" folder (downloading from iCloud as needed).
    func archiveRelief(_ items: [ReliefItem], alsoPDF: Bool = false) {
        guard let archive = reliefArchive else { lastMessage = "Choose where your library keeps photos and videos first (Safety & Setup > One library)."; return }
        let assets = items.filter { !$0.isDriveFile }.compactMap { reliefAssetsByID[$0.id] }
        guard !assets.isEmpty, activity == nil else { return }
        let index = self.index, documents = config.documentLibraryRoot
        activity = "Archiving from Photos…"
        Task {
            _ = await ApplePhotosLibrary.requestAccess()
            // Photos go to the Photos base, videos to the Videos base: each drive's room is checked.
            let probe = SystemVolumeProbe()
            let pf = probe.facts(for: LibraryBases.existingAncestor(archive.libraryRoot))
            let vf = probe.facts(for: LibraryBases.existingAncestor(archive.videoRoot))
            let free = pf?.free ?? 0
            let videoFree: Int64? = pf?.volumeUUID == vf?.volumeUUID ? nil : (vf?.free ?? 0)
            do {
                let rep = try await archive.archive(assets, access: PhotoKitWriter(), freeBytes: free, videoFreeBytes: videoFree, progress: { i, n in
                    Task { @MainActor in self.activity = "Archiving from Photos: \(i.formatted()) of \(n.formatted())" }
                })
                var pdfs = 0
                if alsoPDF, let documents { pdfs = Self.fileReceiptsAsPDF(assets.map(\.id), archive: archive, documents: documents) }
                activity = nil
                let failed = rep.failed.isEmpty ? "" : " \(rep.failed.count) could not be exported."
                lastMessage = "Archived \(rep.archived.formatted()) items (\(ByteCountFormatter.string(fromByteCount: rep.bytes, countStyle: .file))) to your library.\(failed)"
                    + (pdfs > 0 ? " \(pdfs) filed into Documents as PDF." : "")
                    + " They can leave Photos once the backup pool has its copy."
                scanAll()
                refreshProtection()
                refreshRelief(analyze: false)
            } catch ArchiveError.notEnoughSpace(let needed, let free) {
                activity = nil
                lastMessage = "Not enough room on the library's disk: \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) needed, \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free."
            } catch {
                activity = nil
                lastMessage = "Could not archive: \(error.localizedDescription)"
            }
        }
    }

    nonisolated static func fileReceiptsAsPDF(_ ids: [String], archive: ReliefArchive, documents: String) -> Int {
        guard let archived = try? archive.archived() else { return 0 }
        var n = 0
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        for id in ids {
            guard let a = archived[id], let image = a.files.keys.sorted().first(where: { !["mov", "mp4"].contains(($0 as NSString).pathExtension.lowercased()) }),
                  let ns = NSImage(contentsOfFile: image), let page = PDFPage(image: ns) else { continue }
            let doc = PDFDocument()
            doc.insert(page, at: 0)
            let name = df.string(from: a.archivedAt) + " " + ((image as NSString).lastPathComponent as NSString).deletingPathExtension + ".pdf"
            let dest = FileMover.freePath(documents + "/Receipts/" + name)
            try? FileManager.default.createDirectory(atPath: documents + "/Receipts", withIntermediateDirectories: true)
            if doc.write(toFile: dest) { n += 1 }
        }
        return n
    }

    /// Photos items: album (and, unless the setting says album only, Photos' own delete confirmation).
    /// iCloud Drive files: to the Trash, in History. Only items with two verified copies.
    func removeRelief(_ items: [ReliefItem]) {
        guard activity == nil, let archive = reliefArchive else { return }
        let libraryRoots = config.libraryRoots
        let index = self.index, onlyAlbum = config.relief.onlyFillAlbum
        let engine = makePoolEngine()
        let photoIDs = items.filter { !$0.isDriveFile }.map(\.id)
        let driveItems = items.filter(\.isDriveFile)
        activity = "Freeing iCloud space…"
        Task {
            let pool = (try? engine?.verifiedPoolCopies()) ?? [:]
            var parts: [String] = []
            if !photoIDs.isEmpty {
                do {
                    let r = try await archive.remove(photoIDs, poolCopies: pool, access: PhotoKitWriter(), onlyAlbum: onlyAlbum)
                    if r.removed > 0 {
                        parts.append("\(r.removed.formatted()) items deleted from Photos. Photos keeps them in Recently Deleted for 30 days before iCloud frees the space.")
                    } else if r.inAlbum > 0 {
                        parts.append(onlyAlbum ? "\(r.inAlbum.formatted()) items added to the \u{201C}\(ICloudRelief.albumName)\u{201D} album in Photos. Delete them there when you're ready; Recently Deleted keeps them 30 days before iCloud frees the space."
                                               : "Nothing was deleted (you cancelled in Photos).")
                    }
                    if !r.notSafe.isEmpty { parts.append("\(r.notSafe.count.formatted()) stay: they don't have two checked copies yet.") }
                } catch {
                    parts.append("Photos: \(error.localizedDescription)")
                }
            }
            if !driveItems.isEmpty {
                let files = (try? index.files()) ?? []
                let copies = OneLibrary.copiesOutside(poolCopies: pool, files: files, libraryRoots: libraryRoots)
                let n = driveItems.count
                if let r = try? ICloudDriveRelief.trash(driveItems, files: files, copiesOutside: copies, index: index,
                                                         label: "Moved \(n) iCloud Drive file\(n == 1 ? "" : "s") to the Trash") {
                    parts.append("\(r.trashed.formatted()) iCloud Drive files moved to the Trash (History can undo it).")
                    if r.trashed > 0 { UserDefaults.standard.set(r.batch, forKey: "lastUndoBatch") }
                }
            }
            activity = nil
            lastMessage = parts.joined(separator: " ")
            refreshRelief(analyze: false)
        }
    }

    /// A 1080p HEVC copy of an archived family video becomes a new Photos item; the original then
    /// leaves like any archived item.
    func lighterCopy(_ item: ReliefItem) {
        guard config.relief.lighterCopies, let archive = reliefArchive, activity == nil else { return }
        let index = self.index, engine = makePoolEngine()
        activity = "Making a lighter copy…"
        Task {
            let pool = (try? engine?.verifiedPoolCopies()) ?? [:]
            do {
                let made = try await archive
                    .lighterCopy(item.id, poolCopies: pool, access: PhotoKitWriter(), transcode: PhotoKitWriter.transcode)
                lastMessage = made == nil ? "Archive the video first, and let the backup pool copy it."
                                          : "Lighter copy added to Photos with the same date and place. It is not in the original's albums and has no edits."
            } catch {
                lastMessage = "Could not make a lighter copy: \(error.localizedDescription)"
            }
            activity = nil
            refreshRelief(analyze: false)
        }
    }

    /// Once a month: if a gigabyte or more could leave iCloud, say so.
    func monthlyReliefCheck() {
        guard ApplePhotosLibrary.access == .allowed, ApplePhotosRelief.writesAllowed else { return }
        if let last = config.relief.lastSuggestion, Date().timeIntervalSince(last) < 30 * 86_400 { return }
        let index = self.index, settings = config.relief
        Task.detached(priority: .background) {
            let hashes = Dictionary(((try? ApplePhotosStore(index: index).all()) ?? []).compactMap { a in a.perceptualHash.map { (a.id, $0) } },
                                    uniquingKeysWith: { a, _ in a })
            let found = ICloudRelief.candidates(ApplePhotosRelief.assets(store: ReliefFactsStore(index: index), hashes: hashes), settings: settings)
            await MainActor.run {
                self.reliefItems = found
                self.config.relief.lastSuggestion = Date()
                self.saveConfig()
                if let n = Notices.iCloudRelief(found) { self.post(n) }
            }
        }
    }

    static let iCloudManageURL = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings:icloud")!
}

/// Vision observations are not Sendable; kept in one box for the analysis task.
final class VNFeaturePrintObservationBox: @unchecked Sendable {
    let prints: [VNFeaturePrintObservation]
    init(_ p: [VNFeaturePrintObservation]) { prints = p }
}
