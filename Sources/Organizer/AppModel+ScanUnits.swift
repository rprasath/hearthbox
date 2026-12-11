import Foundation
import OrganizerCore

extension AppModel {
    /// Once, after upgrading to 0.5: files an older version indexed inside code projects, app
    /// libraries and VMs come out of the index (the files are not touched) and the folders are listed.
    func leaveOutCodeProjectsOnce() {
        let marker = LibraryConfig.supportDirectory.appendingPathComponent(".code-projects-left-out")
        guard config.isSetUp, !FileManager.default.fileExists(atPath: marker.path) else { return }
        let index = self.index
        let explicit = config.explicitScanPaths
        Task.detached(priority: .utility) {
            guard let r = try? ScanUnits.cleanUpIndex(index, explicit: explicit) else { return }
            FileManager.default.createFile(atPath: marker.path, contents: Data())
            await MainActor.run {
                self.reloadScanUnits()
                guard r.files > 0 else { return }
                self.reloadFromIndex()
                let projects = r.units.filter { $0.kind == .code }.count
                let what = projects == r.units.count
                    ? "\(projects) code project\(projects == 1 ? "" : "s")"
                    : "\(r.units.count) code projects, app libraries and virtual machines"
                self.lastMessage = "Left out \(r.files.formatted()) files inside \(what). Your files were not touched."
            }
        }
    }

    func reloadScanUnits() {
        scanUnits = (try? ScanUnits.all(index: index)) ?? []
    }
}
