import AppKit
import OrganizerCore
import SwiftUI

extension AppModel {
    /// The person's documents, planned for export (topic folders).
    func exportPlan(for person: FamilyProfile) async -> [ExportItem] {
        let chosen = Dictionary(documentSuggestions.map { ($0.file.path, $0.chosenTopic) }, uniquingKeysWith: { a, _ in a })
        let index = self.index, root = config.documentLibraryRoot, review = config.reviewPrefixes
        return await Task.detached(priority: .userInitiated) {
            let analyses = (try? index.analyses()) ?? [:]
            let paths = (try? PersonDocuments.paths(for: person, index: index, limit: 5000)) ?? []
            return (try? PersonExport.plan(paths: paths, index: index, topic: { f in
                DocumentTopics.topic(of: f, libraryRoot: root, chosen: chosen[f.path], analysis: analyses[f.path])
            }, excludedPrefixes: review)) ?? []
        }.value
    }
}

/// Builds an AES-256 encrypted disk image with hdiutil. The password goes to hdiutil on its
/// standard input and is never written anywhere. Files are copied straight into the mounted,
/// encrypted image (no unencrypted copy is made on disk).
enum EncryptedImage {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @discardableResult
    static func hdiutil(_ args: [String], password: String?) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = errors
        try p.run()
        if let password {
            // -stdinpass reads a NUL-terminated passphrase.
            input.fileHandleForWriting.write(Data(password.utf8) + Data([0]))
        }
        try? input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(message: String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func make(items: [ExportItem], person: String, password: String, to dmg: URL,
                     progress: @Sendable (Int, Int) -> Void) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dmg.path) { throw Failure(message: "A file with that name is already there.") }
        let volume = "\(FileNames.sanitizeFolder(person)) documents"
        try hdiutil(["create", "-size", "\(PersonExport.imageSizeMB(for: items))m", "-fs", "APFS", "-volname", volume,
                     "-encryption", "AES-256", "-stdinpass", "-type", "UDIF", "-quiet", dmg.path], password: password)
        let mount = fm.temporaryDirectory.appendingPathComponent("hearthbox-export-\(UUID().uuidString)")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            try hdiutil(["attach", dmg.path, "-stdinpass", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, "-quiet"], password: password)
        } catch {
            try? fm.removeItem(at: dmg)
            try? fm.removeItem(at: mount)
            throw error
        }
        var copyError: Error?
        for (i, item) in items.enumerated() {
            progress(i + 1, items.count)
            let dest = mount.appendingPathComponent(item.relativePath)
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: URL(fileURLWithPath: item.source), to: dest)
            } catch { copyError = error; break }
        }
        if copyError == nil {
            do {
                try PersonExport.indexHTML(person: person, items: items).write(to: mount.appendingPathComponent("index.html"),
                                                                              atomically: true, encoding: .utf8)
            } catch { copyError = error }
        }
        _ = try? hdiutil(["detach", mount.path, "-quiet"], password: nil)
        if (try? fm.contentsOfDirectory(atPath: mount.path))?.isEmpty ?? true { try? fm.removeItem(at: mount) }
        if let copyError {
            try? fm.removeItem(at: dmg)
            throw copyError
        }
    }
}

/// By Person > Export…: password twice, then an encrypted disk image of the person's documents.
struct PersonExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let person: FamilyProfile
    @State private var items: [ExportItem]?
    @State private var password = ""
    @State private var again = ""
    @State private var working: String?
    @State private var error: String?
    @State private var done: URL?

    private var problem: String? {
        if password.count < 8 { return "Use at least 8 characters." }
        if password != again { return "The two passwords are different." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export \(person.name)'s documents").font(.title2.bold())
            if let done {
                Label("Saved \(done.lastPathComponent)", systemImage: "lock.doc.fill").foregroundStyle(.green)
                Text("Open it and enter the password to see the documents and index.html. Keep the password somewhere safe: it can't be recovered, and Hearthbox doesn't keep it.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([done]) }
                    ShareButton(url: done)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                if let items {
                    let size = ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.size }, countStyle: .file)
                    Text(items.isEmpty ? "No documents for \(person.name) yet."
                         : "\(items.count) documents (\(size)) in \(Set(items.map(\.topic)).count) topic folders, with an index.html summary, in an encrypted disk image (AES-256).")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView().controlSize(.small)
                }
                SecureField("Password", text: $password)
                SecureField("Password again", text: $again)
                Text(problem ?? "The password isn't saved anywhere. Without it the image can't be opened.")
                    .font(.caption).foregroundStyle(problem == nil ? Color.secondary : Color.orange)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                HStack {
                    if let working { ProgressView().controlSize(.small); Text(working).font(.caption) }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working != nil)
                    Button("Export…") { export() }.keyboardShortcut(.defaultAction)
                        .disabled(problem != nil || (items ?? []).isEmpty || working != nil)
                }
            }
        }
        .padding(22)
        .frame(width: 480)
        .task { items = await model.exportPlan(for: person) }
    }

    private func export() {
        guard let items else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = PersonExport.fileName(person: person.name)
        panel.allowedContentTypes = [.diskImage]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            // The save panel already asked to replace it; move the old one to the Trash rather than delete it.
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        let pw = password, name = person.name
        working = "Creating the encrypted image…"
        error = nil
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try EncryptedImage.make(items: items, person: name, password: pw, to: url) { i, n in
                        Task { @MainActor in working = "Copying \(i) of \(n)…" }
                    }
                }
            }.value
            working = nil
            password = ""; again = ""
            switch result {
            case .success: done = url
            case .failure(let e): error = "Couldn't create the image: \(e.localizedDescription)"
            }
        }
    }
}

/// Hands a file to the share sheet (AirDrop, Mail, Messages…).
struct ShareButton: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: "Share…", target: context.coordinator, action: #selector(Coordinator.share(_:)))
        b.bezelStyle = .rounded
        return b
    }
    func updateNSView(_ v: NSButton, context: Context) { context.coordinator.url = url }
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    final class Coordinator: NSObject {
        var url: URL
        init(url: URL) { self.url = url }
        @objc func share(_ sender: NSButton) {
            NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}
