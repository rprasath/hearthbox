import OrganizerCore
import SwiftUI

/// Organize summary: what step 5 would do.
struct OrganizeSummary {
    var plan: [OneLibrary.PlannedCopy] = []
    var preview = LibraryBases.Preview()
    var albums: [String] = []
    var albumFiles = 0
    var byDate = 0
    var moves: Int { plan.filter(\.move).count }
    var copies: Int { plan.count - moves }
}

extension AppModel {
    func prepareOrganize() {
        organizeSummary = nil
        Task {
            let (plan, preview) = await libraryCopyPlan()
            var s = OrganizeSummary(plan: plan, preview: preview)
            let index = self.index
            let named = await Task.detached(priority: .userInitiated) { () -> [String: String] in
                var out: [String: String] = [:]
                for p in plan {
                    if let f = try? index.file(at: p.from), let a = OneLibrary.albumFolder(of: f) { out[p.from] = a.name }
                }
                return out
            }.value
            var albums = Set<String>()
            for p in plan {
                if let a = named[p.from] { albums.insert(a); s.albumFiles += 1 } else { s.byDate += 1 }
            }
            s.albums = albums.sorted()
            organizeSummary = s
        }
    }
}

struct GuideOrganize: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Organize into the library").font(.largeTitle.bold())
                Text("One copy of each file goes into the library. Folders with a name of their own (\u{201C}Goa trip\u{201D}, \u{201C}Taxes 2023\u{201D}) stay whole, as albums. Only loose photos and camera folders (DCIM, Untitled, date folders) are sorted by date. Files already on the library's drive are moved there; files on other drives are copied, and their originals stay until the library and both backups have them.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LibraryBaseRows()
            if !model.config.hasLibrary {
                Label("Choose where the library's Photos, Videos and Documents go first.", systemImage: "info.circle").foregroundStyle(.orange)
            } else if let s = model.organizeSummary {
                if s.plan.isEmpty {
                    Label("Everything is already in the library.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    HStack(spacing: 10) {
                        tile("\(s.albums.count.formatted())", "folders kept whole (\(s.albumFiles.formatted()) files)", "rectangle.stack")
                        tile("\(s.byDate.formatted())", "loose files, sorted by date or topic", "calendar")
                        tile("\(s.moves.formatted())", "moved on the same drive", "arrow.right.doc.on.clipboard")
                        tile("\(s.copies.formatted())", "copied from other drives", "doc.on.doc")
                    }
                    if !s.albums.isEmpty {
                        Text("Albums: " + s.albums.prefix(12).joined(separator: ", ") + (s.albums.count > 12 ? " and \(s.albums.count - 12) more" : ""))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                    ForEach(s.preview.lines, id: \.self) { Text($0).font(.callout) }
                    HStack {
                        Spacer()
                        Button("Organize \(s.plan.count.formatted()) Files") { model.copyToLibrary(s.plan) }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.activity != nil || s.preview.blocked || s.preview.sameDriveTooFull)
                    }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Working out the plan…").foregroundStyle(.secondary) }
            }
            if let a = model.activity { Text(a).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Back") { model.goToGuideStep(.duplicates) }
                Spacer()
                Text("History can undo moves; copies leave the originals.").font(.callout).foregroundStyle(.secondary)
                Button("Back Up") { model.goToGuideStep(.backUp) }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .onAppear { model.prepareOrganize() }
        .onChange(of: model.activity == nil) { _, idle in if idle { model.prepareOrganize() } }
        .onChange(of: model.config.libraryRoots) { _, _ in model.prepareOrganize() }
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

struct GuideBackUp: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Back up the library").font(.largeTitle.bold())
                Text("Choose a drive for Backup 1 and, if you have one, a different drive for Backup 2. Each gets a \u{201C}\(BackupSets.folderName)\u{201D} folder with Photos, Videos and Documents; you can change any of those folders.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            BackupTargetsPanel()
            HStack {
                Button("Back") { model.goToGuideStep(.organize) }
                Spacer()
                Text("Once the library and both backups have a file, its old copies can be cleared in Clean up.").font(.callout).foregroundStyle(.secondary)
                Button("Make Searchable") { model.goToGuideStep(.searchable) }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
    }
}
