import AppKit
import EventKit
import OrganizerCore
import SwiftUI

/// Important dates: expiry, renewal, due, valid-until and warranty dates read from documents.
extension AppModel {
    func reloadImportantDates() {
        lastDatesReload = Date()
        let index = self.index, review = config.reviewPrefixes
        Task {
            let dates = await Task.detached(priority: .utility) {
                (try? ImportantDateStore(index: index).upcoming(excluded: review)) ?? []
            }.value
            if dates != upcomingDates { upcomingDates = dates }
        }
    }

    /// Called by background work as documents are read; reloads at most every 10 seconds.
    func importantDatesChanged() {
        guard Date().timeIntervalSince(lastDatesReload) > 10 else { return }
        reloadImportantDates()
    }

    func personName(_ id: Int64?) -> String? {
        id.flatMap { id in profiles.first { $0.id == id }?.name }
    }

    func dismissDate(_ d: ImportantDate) {
        try? ImportantDateStore(index: index).setDismissed(d)
        upcomingDates.removeAll { $0.id == d.id }
    }

    /// Notices 30 and 7 days before each upcoming date, once each (in one notification).
    func checkImportantDateNotices(now: Date = Date()) {
        guard config.notifyImportantDates else { return }
        let store = ImportantDateStore(index: index)
        guard let dates = try? store.upcoming(days: 31, pastDays: 0, now: now, excluded: config.reviewPrefixes) else { return }
        let due = ImportantDateNotices.due(dates, now: now)
        guard !due.isEmpty else { return }
        let lines = due.map { ImportantDateNotices.line($0.date, person: personName($0.date.personID), now: now) }
        if let notice = Notices.importantDates(lines) { post(notice) }
        for d in due { try? store.markNotified(d.date, d.flags) }
    }

    /// Adds a reminder in the Reminders app (default list), due on the date with an alert a week before.
    /// macOS asks for permission the first time.
    func addToReminders(_ d: ImportantDate) async -> String? {
        let store = EKEventStore()
        do {
            guard try await store.requestFullAccessToReminders() else {
                return "Hearthbox isn't allowed to add reminders. You can allow it in System Settings > Privacy & Security > Reminders."
            }
        } catch {
            return error.localizedDescription
        }
        guard let list = store.defaultCalendarForNewReminders() else { return "There is no Reminders list to add to." }
        let r = EKReminder(eventStore: store)
        let who = personName(d.personID).map { "\($0): " } ?? ""
        r.title = "\(who)\(ImportantDateNotices.title(d))"
        r.notes = "From \(d.name)\n\(d.context)\n\(d.path)"
        r.url = URL(fileURLWithPath: d.path)
        r.calendar = list
        var c = Calendar.current.dateComponents([.year, .month, .day], from: d.date)
        c.hour = 9
        r.dueDateComponents = c
        if let due = Calendar.current.date(from: c), d.daysLeft() > 7 {
            r.addAlarm(EKAlarm(absoluteDate: due.addingTimeInterval(-7 * 86_400)))
        }
        do {
            try store.save(r, commit: true)
            try? ImportantDateStore(index: index).setReminder(d, id: r.calendarItemIdentifier)
            if let i = upcomingDates.firstIndex(where: { $0.id == d.id }) { upcomingDates[i].reminder = r.calendarItemIdentifier }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// A list of upcoming dates (Today, By person).
struct UpcomingDatesList: View {
    @EnvironmentObject var model: AppModel
    let dates: [ImportantDate]
    var showPerson = true
    @State private var quickLook: URL?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(dates) { d in row(d) }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .quickLookPreview($quickLook, in: dates.map { URL(fileURLWithPath: $0.path) })
    }

    private func row(_ d: ImportantDate) -> some View {
        let left = d.daysLeft()
        let color: Color = left < 0 ? .red : left <= 7 ? .orange : left <= 30 ? .yellow : .secondary
        return HStack(spacing: 10) {
            Image(systemName: d.kind.symbol).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if showPerson, let p = model.personName(d.personID) { Text(p).fontWeight(.semibold) }
                    Text(ImportantDateNotices.title(d))
                }
                Text(d.context).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(d.date.formatted(date: .abbreviated, time: .omitted)).monospacedDigit()
                Text(left < 0 ? "\(d.kind == .due ? "was due" : "ended") \(d.relative())" : d.relative())
                    .font(.caption).foregroundStyle(color)
            }
            if d.reminder != nil {
                Image(systemName: "bell.fill").foregroundStyle(.secondary).help("In Reminders")
            }
            Menu {
                Button("Open \(d.name)") { NSWorkspace.shared.open(URL(fileURLWithPath: d.path)) }
                Button("Quick Look") { quickLook = URL(fileURLWithPath: d.path) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d.path)]) }
                Divider()
                Button(d.reminder == nil ? "Add to Reminders" : "Add to Reminders Again") {
                    Task { message = await model.addToReminders(d) ?? "Added to Reminders." }
                }
                Button("Not Important") { model.dismissDate(d) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.vertical, 6).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { quickLook = URL(fileURLWithPath: d.path) }
        .help(d.path)
    }
}
