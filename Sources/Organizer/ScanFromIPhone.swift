import AppKit
import OrganizerCore
import PDFKit
import SwiftUI

/// Continuity Camera: File > Import from iPhone or iPad > Scan Documents / Take Photo, and a button
/// on To sort and Today. The iPhone hands back a PDF (scan) or an image (photo); both are saved
/// as PDFs in ~/Hearthbox Inbox, which Hearthbox reads and suggests a folder and name for.
extension AppModel {
    func importFromIPhone(_ pasteboard: NSPasteboard) -> Bool {
        let inbox = LibraryConfig.hearthboxInbox
        var data: Data?
        var photo = false
        if let pdf = pasteboard.data(forType: .pdf) {
            data = pdf
        } else if let image = NSImage(pasteboard: pasteboard), let page = PDFPage(image: image) {
            let doc = PDFDocument()
            doc.insert(page, at: 0)
            data = doc.dataRepresentation()
            photo = true
        }
        guard let data else { lastMessage = "Nothing came back from the iPhone."; return false }
        do {
            try FileManager.default.createDirectory(atPath: inbox, withIntermediateDirectories: true)
            let path = ScanImport.destination(inbox: inbox, photo: photo)
            try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
            if !config.inboxFolders.contains(inbox) { config.inboxFolders.append(inbox) }
            if ScanImport.inboxNeedsAdding(inbox, roots: config.sourceRoots) {
                addFolder(URL(fileURLWithPath: inbox), role: .documents)
                handleWatchEvents([WatchEvent(path: inbox, isDirectory: true, mustRescan: true)])
            } else {
                saveConfig()
                handleWatchEvents([WatchEvent(path: path)])
            }
            startBackgroundWork()
            lastMessage = "\((path as NSString).lastPathComponent) is in Hearthbox Inbox. Once it's read, To sort suggests a folder and a name."
            return true
        } catch {
            lastMessage = "Couldn't save the scan: \(error.localizedDescription)"
            return false
        }
    }
}

extension AppDelegate: @preconcurrency NSServicesMenuRequestor {
    /// Tells AppKit (Continuity Camera) that Hearthbox takes PDFs and images.
    @objc func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                              returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard sendType == nil, let returnType,
              returnType == .pdf || NSImage.imageTypes.contains(returnType.rawValue) else { return nil }
        return self
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        model?.importFromIPhone(pboard) ?? false
    }

    /// Adds File > Import from iPhone or iPad. AppKit fills it with nearby devices and their
    /// Take Photo / Scan Documents items. SwiftUI may rebuild the menu, so this is repeated.
    func installImportFromDeviceMenu() {
        guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
              !file.items.contains(where: { $0.identifier == NSMenuItem.importFromDeviceIdentifier }) else { return }
        let item = NSMenuItem(title: "Import from iPhone or iPad", action: nil, keyEquivalent: "")
        item.identifier = NSMenuItem.importFromDeviceIdentifier
        file.addItem(.separator())
        file.addItem(item)
    }
}

/// "Scan with iPhone": a menu of nearby iPhones and iPads with Scan Documents and Take Photo.
struct ScanWithIPhoneButton: NSViewRepresentable {
    var title = "Scan with iPhone"

    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.open(_:)))
        b.image = NSImage(systemSymbolName: "iphone.and.arrow.forward", accessibilityDescription: nil)
        b.imagePosition = .imageLeading
        b.bezelStyle = .rounded
        b.toolTip = "Scan paper with your iPhone's camera (Continuity Camera). The PDF goes to Hearthbox Inbox and is read like any document."
        return b
    }

    func updateNSView(_ v: NSButton, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        @MainActor @objc func open(_ sender: NSButton) {
            let menu = NSMenu()
            let item = NSMenuItem(title: "Import from iPhone or iPad", action: nil, keyEquivalent: "")
            item.identifier = NSMenuItem.importFromDeviceIdentifier
            menu.addItem(item)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        }
    }
}
