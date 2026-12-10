import AppKit
import OrganizerCore
import SwiftUI

/// App-level events: closing the last window, and (Finder integration) files opened with Hearthbox.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel? {
        didSet { flushPendingOpens() }
    }
    /// Files opened before the window (and its model) was ready.
    private var pendingOpens: [URL] = []
    private let services = ServicesProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        services.delegate = self
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        installImportFromDeviceMenu()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.installImportFromDeviceMenu() }
        }
    }

    /// Open With > Hearthbox, a drop on the Dock icon, or `open -a Hearthbox file`: "Sort these".
    func application(_ application: NSApplication, open urls: [URL]) {
        receive(urls.filter(\.isFileURL))
    }

    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingOpens += urls
        flushPendingOpens()
    }

    private func flushPendingOpens() {
        guard let model, !pendingOpens.isEmpty else { return }
        let urls = pendingOpens
        pendingOpens = []
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        model.sortThese(urls)
    }

    /// With "Keep running in the menu bar" on, closing the window leaves Hearthbox in the menu bar
    /// (no Dock icon), still watching folders. Otherwise closing the window quits, like before.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard let c = model?.config else { return false }
        let stay = c.keepRunningInMenuBar && c.showMenuBarExtra
        if stay { NSApp.setActivationPolicy(.accessory) }
        return !stay
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NSApp.setActivationPolicy(.regular) }
        return true
    }

    /// Brings the main window back (opening a new one if it was closed) and the Dock icon with it.
    static func showMainWindow(_ openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Finder > Services > Sort with Hearthbox (declared in Info.plist as NSServices).
final class ServicesProvider: NSObject {
    weak var delegate: AppDelegate?

    @objc func sortWithHearthbox(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "Choose files or folders in Finder first." as NSString
            return
        }
        Task { @MainActor in self.delegate?.receive(urls) }
    }
}
