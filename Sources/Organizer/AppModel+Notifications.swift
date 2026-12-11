import AppKit
import Foundation
import OrganizerCore
import UserNotifications

/// Notifications: backup finished or failed, an automation filed files, a backup is overdue.
/// macOS asks for permission the first time one is needed; each kind can be turned off.
extension AppModel {
    /// UNUserNotificationCenter needs a real app bundle (not `swift run`).
    private var canNotify: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    func post(_ notice: Notice) {
        let enabled: Bool
        switch notice.kind {
        case .backupFinished, .backupFailed: enabled = config.notifyBackup
        case .automation: enabled = config.notifyAutomation
        case .backupOverdue, .poolDriveMissing, .iCloudRelief: enabled = config.notifyBackupOverdue
        case .importantDate: enabled = config.notifyImportantDates
        }
        guard enabled, canNotify else { return }
        let center = UNUserNotificationCenter.current()
        NotificationRouter.shared.model = self
        center.delegate = NotificationRouter.shared
        Task {
            // Asks once, on the first notification Hearthbox wants to show.
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.userInfo = ["screen": notice.target.rawValue]
            if notice.kind == .backupFailed { content.sound = .default }
            let request = UNNotificationRequest(identifier: "\(notice.kind.rawValue)-\(UUID().uuidString)", content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    /// An Automatic rule filed files.
    func automationFiled(count: Int, label: String) {
        post(Notices.automation(label: label, count: count))
    }

    /// Hourly (and soon after launch): reminds once a day when the backup is over a week old and the drive is away.
    func startOverdueBackupCheck() {
        overdueTimer?.invalidate()
        overdueTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkBackupOverdue(); self?.checkImportantDateNotices() }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            self?.checkBackupOverdue()
            self?.checkImportantDateNotices()
        }
    }

    func checkBackupOverdue() {
        refreshBackupStatus()
        let key = "lastBackupOverdueReminder"
        let last = UserDefaults.standard.object(forKey: key) as? Date
        guard let notice = Notices.backupOverdue(configured: config.backupFolder != nil, lastBackup: backupStatus?.lastBackup,
                                                 driveConnected: backupDestination != nil, lastReminder: last) else { return }
        UserDefaults.standard.set(Date(), forKey: key)
        post(notice)
    }
}

/// Opens the right screen when a notification is clicked, and shows notifications while Hearthbox is in front too.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()
    weak var model: AppModel?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo["screen"] as? String
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            if let raw, let screen = SidebarItem(rawValue: raw) { model?.screen = screen }
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }
}
