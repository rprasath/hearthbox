import AppKit
import OrganizerCore
import SwiftUI

/// The guided setup: one window, seven steps, resumable. Clean up first (find, fingerprint,
/// duplicates), then organize and back up, then make the library searchable.
struct GuideView: View {
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GuideStepsBar(current: model.guideStep)
                .padding(.horizontal, 28).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch model.guideStep {
                    case .choose: GuideChoose()
                    case .find: GuideFind()
                    case .fingerprint: GuideFingerprint()
                    case .duplicates: GuideDuplicates()
                    case .organize: GuideOrganize()
                    case .backUp: GuideBackUp()
                    case .searchable: GuideComingNext()
                    }
                }
                .padding(28)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $model.pendingPlan) { plan in PlanPreviewSheet(plan: plan).environmentObject(model) }
        .onAppear {
            model.refreshFolderProgress()
            // Resumed after a relaunch: list the folders again (unchanged files are quick), then
            // carry on with fingerprints.
            if model.guideStep.rawValue > GuideStep.choose.rawValue && model.activity == nil { model.scanAll() }
        }
        .onReceive(timer) { _ in if model.guideStep == .find || model.guideStep == .fingerprint { model.refreshFolderProgress() } }
    }
}

private struct GuideStepsBar: View {
    @EnvironmentObject var model: AppModel
    let current: GuideStep

    var body: some View {
        HStack(spacing: 6) {
            ForEach(GuideStep.allCases) { s in
                let done = s.rawValue < current.rawValue
                Button { if done { model.goToGuideStep(s) } } label: {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle().fill(s == current ? Color.accentColor : (done ? Color.green : Color.secondary.opacity(0.25)))
                                .frame(width: 20, height: 20)
                            if done { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.white) }
                            else { Text("\(s.rawValue)").font(.caption2.bold()).foregroundStyle(s == current ? .white : .secondary) }
                        }
                        Text(s.title).font(.callout.weight(s == current ? .semibold : .regular))
                            .foregroundStyle(s == current ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!done)
                .help(done ? "Go back to \(s.title)" : "")
                if s != .searchable { Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1).frame(maxWidth: 24) }
            }
            Spacer()
            if model.config.isSetUp {
                Button("Later") { model.guideLater = true }
                    .help("Use Hearthbox now and come back to the setup from the banner at the top")
            }
        }
    }
}

/// Title, a line under it, and the buttons at the bottom of each step.
private struct StepHeader: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.largeTitle.bold())
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct StepButtons: View {
    @EnvironmentObject var model: AppModel
    var back: GuideStep?
    var note: String?
    var nextTitle: String
    var nextDisabled = false
    var next: () -> Void

    var body: some View {
        HStack {
            if let back { Button("Back") { model.goToGuideStep(back) } }
            Spacer()
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            Button(nextTitle, action: next).keyboardShortcut(.defaultAction).disabled(nextDisabled)
        }
        .padding(.top, 8)
    }
}

// MARK: 1 Choose

private struct GuideChoose: View {
    @EnvironmentObject var model: AppModel
    private var sources: [String] { model.config.folders.filter { $0.role != .backup }.map(\.path) }
    private var blocker: String? {
        if sources.isEmpty { return "Tick at least one folder or drive." }
        if !model.config.hasLibrary { return "Choose where the library keeps photos, videos and documents." }
        return nil
    }

    var body: some View {
        StepHeader(title: "Choose your folders and your library",
                   detail: "Tick the folders and drives that hold your photos, videos and documents. Then choose where the clean library goes: Photos, Videos and Documents can each be on a different drive. Nothing moves in this step.")
        Text("Where your files are now").font(.headline)
        FolderTreePicker()
            .onAppear { model.applyDefaultFolderTicksIfNew() }
        Text("Where the library goes").font(.headline).padding(.top, 6)
        Form { LibraryBaseRows() }.formStyle(.grouped)
        StepButtons(note: blocker, nextTitle: "Find My Files", nextDisabled: blocker != nil) {
            model.finishChooseStep()
        }
    }
}

// MARK: 2 Find

private struct GuideFind: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let rows = model.chosenFolderProgress
        let total = rows.reduce(into: FolderProgress(root: "")) { t, r in
            t.files += r.files; t.bytes += r.bytes; t.photos += r.photos; t.videos += r.videos; t.documents += r.documents
        }
        StepHeader(title: model.activity != nil ? "Finding your files…" : "Here's what you have",
                   detail: "Hearthbox lists each file with its size, dates and, for photos, where and when it was taken. Nothing is opened in full and no thumbnails are made yet.")
        if let a = model.activity {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(a).foregroundStyle(.secondary)
                if let c = model.scanCancel { Button("Stop") { c.set() } }
            }
        }
        TotalsStrip(files: total.files, bytes: total.bytes, photos: total.photos, videos: total.videos, documents: total.documents,
                    folders: rows.filter { $0.files > 0 }.count)
        FolderTable(rows: rows, column: .found)
        StepButtons(back: .choose, note: model.activity != nil ? "You can go on while it finishes." : nil, nextTitle: "Fingerprint Files") {
            model.goToGuideStep(.fingerprint)
        }
    }
}

// MARK: 3 Fingerprint

private struct GuideFingerprint: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let rows = model.chosenFolderProgress
        let left = rows.reduce(0) { $0 + $1.toFingerprint }
        let total = rows.reduce(0) { $0 + $1.files }
        StepHeader(title: left == 0 ? "Every file has its fingerprint" : "Fingerprinting \(left.formatted()) files",
                   detail: "A fingerprint (SHA-256) tells exact copies apart from different files, and photos also get a look-alike fingerprint for resized copies. Files only in iCloud are matched by name and size and are not downloaded. This is the only heavy job before the library is organized.")
        HStack(spacing: 10) {
            ProgressView(value: total == 0 ? 1 : Double(total - left) / Double(total)).frame(maxWidth: 360)
            Text(timeLeft(left)).foregroundStyle(.secondary)
            Spacer()
            if model.config.backgroundPaused {
                Button("Resume") { model.resumeBackgroundWork() }.buttonStyle(.borderedProminent)
            } else if left > 0 {
                Button("Pause") { model.pauseBackgroundWork() }
            }
        }
        FolderTable(rows: rows, column: .fingerprint)
        StepButtons(back: .find, note: left > 0 ? "Duplicates are found among files that have their fingerprint." : nil,
                    nextTitle: left > 0 ? "Find Duplicates So Far" : "Find Duplicates") {
            model.goToGuideStep(.duplicates)
        }
        .onAppear { model.startBackgroundWork() }
    }

    private func timeLeft(_ left: Int) -> String {
        if left == 0 { return "Done" }
        if model.config.backgroundPaused { return "Paused" }
        guard let r = model.fingerprintRate, r > 0 else { return "Working out the time left…" }
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute]
        f.unitsStyle = .short
        return "About \(f.string(from: max(60, Double(left) / r)) ?? "") left"
    }
}

// MARK: 4 Duplicates

private struct GuideDuplicates: View {
    @EnvironmentObject var model: AppModel
    @State private var open: Set<String> = []
    @State private var skipped: Set<String> = []

    private var pairs: [FolderPairs.Pair] { model.folderPairs.filter { !skipped.contains($0.id) } }

    var body: some View {
        let extras = pairs.reduce(0) { $0 + $1.extras.count }
        let bytes = pairs.reduce(Int64(0)) { $0 + $1.bytes }
        let parked = pairs.reduce(0) { $0 + $1.parkCount }
        StepHeader(title: model.computingPairs && model.folderPairs.isEmpty ? "Looking for duplicates…"
                   : (extras == 0 ? "No duplicates left" : "\(extras.formatted()) extra copies in \(pairs.count.formatted()) folder pairs"),
                   detail: "Copies are grouped by the two folders they are in, with a suggested keeper: one already in the library, in a named folder rather than DCIM or Untitled, the original rather than an edit or copy, on this Mac rather than an old drive, then the oldest. Nothing is deleted: extras on the same drive go to Review (kept 30 days); extras on another drive stay where they are and count as a backup copy.")
        if extras > 0 {
            HStack {
                Button("Accept All \(pairs.count.formatted()) Suggestions") { model.acceptPairs(pairs) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.activity != nil)
                Text("\(parked.formatted()) to Review · \((extras - parked).formatted()) stay as backup copies · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                    .foregroundStyle(.secondary)
                Spacer()
                if model.computingPairs { ProgressView().controlSize(.small) }
            }
        }
        VStack(spacing: 0) {
            ForEach(pairs) { p in
                PairRow(pair: p, open: open.contains(p.id),
                        toggle: { if open.contains(p.id) { open.remove(p.id) } else { open.insert(p.id) } },
                        accept: { model.acceptPairs([p]) },
                        skip: { skipped.insert(p.id) })
                Divider()
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
        StepButtons(back: .fingerprint, note: extras > 0 ? "Skipped pairs stay as they are." : nil, nextTitle: "Organize") {
            model.goToGuideStep(.organize)
        }
        .onAppear { model.refreshFolderPairs() }
    }
}

private struct PairRow: View {
    let pair: FolderPairs.Pair
    let open: Bool
    let toggle: () -> Void
    let accept: () -> Void
    let skip: () -> Void

    private func short(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Button(action: toggle) { Image(systemName: open ? "chevron.down" : "chevron.right") }.buttonStyle(.borderless)
                VStack(alignment: .leading, spacing: 3) {
                    Label(short(pair.keepFolder), systemImage: "checkmark.circle").foregroundStyle(.green)
                    Label(pair.keepFolder == pair.extraFolder ? "\(pair.extras.count.formatted()) copies in the same folder"
                          : "\(pair.extras.count.formatted()) copies in \(short(pair.extraFolder))",
                          systemImage: pair.backupCount == pair.extras.count ? "externaldrive" : "tray.and.arrow.down")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(ByteCountFormatter.string(fromByteCount: pair.bytes, countStyle: .file)).font(.callout.monospacedDigit())
                    Text(pair.backupCount == pair.extras.count ? "stay as backup copies"
                         : (pair.backupCount == 0 ? "to Review" : "\(pair.parkCount) to Review, \(pair.backupCount) stay"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Accept", action: accept)
                Button("Skip", action: skip).buttonStyle(.borderless)
            }
            if open {
                ForEach(pair.extras.prefix(200)) { e in
                    HStack {
                        Text(e.file.name).lineLimit(1)
                        Text(e.match == .exact ? "exact copy" : (e.match == .lookAlike ? "same picture, smaller" : "in iCloud, same name and size"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("keep: \(e.keep.name)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .font(.callout)
                    .padding(.leading, 28)
                }
                if pair.extras.count > 200 { Text("and \((pair.extras.count - 200).formatted()) more").font(.caption).padding(.leading, 28) }
            }
        }
        .padding(10)
    }
}

// MARK: 5–7 (1.4.0 and 1.5.0)

private struct GuideComingNext: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let rows = model.chosenFolderProgress
        let photos = rows.reduce(0) { $0 + $1.photos }, docs = rows.reduce(0) { $0 + $1.documents }
        StepHeader(title: "Make the library searchable",
                   detail: "Thumbnails, faces, photo content, document text and AI sorting are made now, once for each file: on the library's copy, or on one copy of a file not in the library yet. They waited until the library was organized so they aren't made for every old copy. Results already made are kept.")
        VStack(alignment: .leading, spacing: 6) {
            Label("\(photos.formatted()) photos and \(docs.formatted()) documents in your folders", systemImage: "photo.on.rectangle")
            Label(model.processOnceSkipped == 0 ? "No extra copies to skip" : "\(model.processOnceSkipped.formatted()) extra copies are skipped: their library copy is used",
                  systemImage: "square.on.square.dashed")
            Label("It runs in the background at the pace you set; you can use Hearthbox meanwhile.", systemImage: "clock")
        }
        .font(.callout)
        .onAppear { model.refreshProcessOnce() }
        StepButtons(back: .backUp, nextTitle: "Make Searchable Now") { model.goToGuideStep(.searchable) }
    }
}

// MARK: Shared pieces

struct TotalsStrip: View {
    let files: Int, bytes: Int64, photos: Int, videos: Int, documents: Int, folders: Int

    var body: some View {
        HStack(spacing: 10) {
            tile("\(files.formatted())", "files · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))", "doc.on.doc")
            tile("\(photos.formatted())", "photos", "photo")
            tile("\(videos.formatted())", "videos", "video")
            tile("\(documents.formatted())", "documents", "doc.text")
            tile("\(folders.formatted())", folders == 1 ? "folder" : "folders", "folder")
        }
    }

    private func tile(_ n: String, _ label: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(n).font(.title2.bold().monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}

struct FolderTable: View {
    enum Column { case found, fingerprint }
    let rows: [FolderProgress]
    let column: Column

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text("Folder"); Text("Files"); Text("Photos"); Text("Videos"); Text("Documents"); Text("Size")
                if column == .fingerprint { Text("Fingerprint") }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Divider()
            ForEach(rows) { r in
                GridRow {
                    Label((r.root as NSString).abbreviatingWithTildeInPath,
                          systemImage: r.root.hasPrefix("/Volumes/") ? "externaldrive" : "folder")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(FileManager.default.fileExists(atPath: r.root) ? .primary : .secondary)
                        .help(FileManager.default.fileExists(atPath: r.root) ? r.root : "\(r.root) (not plugged in)")
                    Text(r.files.formatted()).monospacedDigit()
                    Text(r.photos.formatted()).monospacedDigit()
                    Text(r.videos.formatted()).monospacedDigit()
                    Text(r.documents.formatted()).monospacedDigit()
                    Text(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)).monospacedDigit()
                    if column == .fingerprint {
                        if r.files == 0 { Text("–").foregroundStyle(.secondary) }
                        else if r.fingerprintDone { Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        else {
                            HStack(spacing: 6) {
                                ProgressView(value: r.fingerprintFraction).frame(width: 70)
                                Text("\(r.toFingerprint.formatted()) left").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .font(.callout)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }
}

/// On the main window while the guide is put off: where it is, and Continue.
struct GuideBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.config.guideFinished && model.guideLater {
            HStack(spacing: 10) {
                Image(systemName: "list.number").foregroundStyle(.blue)
                Text("Guided setup: step \(model.guideStep.rawValue) of 7, \(model.guideStep.title)").font(.callout)
                Spacer()
                Button("Continue Setup") { model.guideLater = false }.buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.blue.opacity(0.08))
        }
    }
}
