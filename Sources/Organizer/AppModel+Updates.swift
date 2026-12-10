import AppKit
import OrganizerCore

/// "Check for Updates…": asks GitHub for the latest release and offers to open its page.
extension AppModel {
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// At launch: at most once a day, when the setting is on. Silent unless there is a new version.
    func checkForUpdatesIfDue() {
        guard config.checkForUpdates else { return }
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
        guard UpdateCheck.isDue(lastCheck: last) else { return }
        checkForUpdates(userAsked: false)
    }

    func checkForUpdates(userAsked: Bool) {
        Task {
            let latest = await UpdateCheck.fetchLatest()
            if latest != nil { UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck") }
            if let newer = UpdateCheck.newer(latest, than: Self.currentVersion) {
                let alert = NSAlert()
                alert.messageText = "\(newer.name) is available"
                alert.informativeText = "You have Hearthbox \(Self.currentVersion). Download the new version from GitHub and drag it to Applications to replace this one. Your library and settings stay as they are."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(newer.pageURL) }
            } else if userAsked {
                lastMessage = latest == nil
                    ? "Couldn't reach GitHub to check for updates. Try again when you're online."
                    : "You have the latest version of Hearthbox (\(Self.currentVersion))."
            }
        }
    }
}
