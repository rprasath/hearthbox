import OrganizerCore
import SwiftUI

/// Today: one card per thing worth doing, each with one button to its screen.
struct TodayView: View {
    @EnvironmentObject var model: AppModel

    private var inputs: TodayInputs {
        var i = TodayInputs()
        i.documentsToSort = model.documentSuggestions.count
        i.duplicateGroups = model.duplicateGroups.count
        i.duplicateBytes = model.duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
        i.similarStacks = model.stacks.count
        i.reviewCount = model.reviewItems.count
        i.reviewBytes = model.reviewItems.reduce(0) { $0 + $1.size }
        i.backupConfigured = model.config.backupFolder != nil
        i.backupDriveConnected = model.backupDestination != nil
        i.lastBackup = model.backupStatus?.lastBackup
        i.filesWaitingForBackup = model.backupStatus?.pendingFiles ?? 0
        i.cloudOnly = model.cloudOnlyCount
        return i
    }

    var body: some View {
        let cards = TodayCards.cards(inputs)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(Date().formatted(date: .complete, time: .omitted)).font(.title3).foregroundStyle(.secondary)
                Text("\(model.photos.count.formatted()) photos · \(model.videos.count.formatted()) videos · \(model.documents.count.formatted()) documents")
                    .font(.callout).foregroundStyle(.secondary)
                if cards.isEmpty {
                    ContentUnavailableView("All done", systemImage: "checkmark.circle",
                                           description: Text("Nothing needs you right now. Background work keeps going on its own."))
                        .frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                        ForEach(cards) { card($0) }
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("Today")
        .onAppear { if !model.reviewLoaded { model.loadReview() } }
    }

    private func card(_ c: TodayCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(c.title, systemImage: icon(c.kind)).font(.headline).foregroundStyle(color(c.kind))
            Text(c.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(c.button) { model.screen = c.target }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color(c.kind).opacity(0.08)))
    }

    private func icon(_ k: TodayCard.Kind) -> String {
        switch k {
        case .toSort: "tray.and.arrow.down"
        case .duplicates: "square.on.square"
        case .similar: "square.stack.3d.down.right"
        case .review: "tray.2"
        case .backup: "externaldrive.badge.exclamationmark"
        case .iCloud: "icloud"
        }
    }

    private func color(_ k: TodayCard.Kind) -> Color {
        switch k {
        case .backup: .orange
        case .toSort: .blue
        case .duplicates, .similar: .purple
        case .review: .gray
        case .iCloud: .teal
        }
    }
}
