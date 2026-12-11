import OrganizerCore
import SwiftUI

/// Today: one card per thing worth doing, each with one button to its screen.
struct TodayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let cards = TodayCards.cards(model.todayInputs)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(Date().formatted(date: .complete, time: .omitted)).font(.title3).foregroundStyle(.secondary)
                HStack {
                    Text("\(model.photos.count.formatted()) photos · \(model.videos.count.formatted()) videos · \(model.documents.count.formatted()) documents")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    ScanWithIPhoneButton().fixedSize()
                }
                HomeSection()
                ProtectionTodayLine()
                if let q = model.queue.label(paused: model.config.backgroundPaused) {
                    HStack(spacing: 8) {
                        if model.queue.running && !model.config.backgroundPaused { ProgressView().controlSize(.small) }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q).font(.callout)
                            Text(backgroundOrder).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        BackgroundWorkMenu()
                        PauseResumeButton()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
                }
                if !model.upcomingDates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Coming up", systemImage: "calendar").font(.headline)
                        UpcomingDatesList(dates: Array(model.upcomingDates.prefix(8)))
                        if model.upcomingDates.count > 8 {
                            Text("and \(model.upcomingDates.count - 8) more in By Person").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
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
        .navigationTitle("Home")
        .onAppear { if !model.reviewLoaded { model.loadReview() } }
    }

    /// "Documents first · two lanes (plugged in)": the order background work follows.
    private var backgroundOrder: String {
        let c = model.config
        var parts = [c.backgroundPriority.label]
        if c.backgroundSpeed == .faster {
            parts.append(model.queue.twoLanes ? "two lanes (documents and photos side by side)" : "one lane until the Mac is plugged in")
        }
        let order = BackgroundScheduler(priority: c.backgroundPriority, off: c.backgroundOff, lookUpPlaces: c.lookUpPlaceNames)
            .groups(lane: nil)
        let names = (order.first + order.then).map(\.label)
        if !names.isEmpty { parts.append("then " + names.prefix(4).joined(separator: ", ") + (names.count > 4 ? "…" : "")) }
        return parts.joined(separator: " · ")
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
        case .automations: "wand.and.stars"
        case .alreadyInPhotos: "photo.stack"
        case .duplicates: "square.on.square"
        case .similar: "square.stack.3d.down.right"
        case .review: "tray.2"
        case .backup: "externaldrive.badge.exclamationmark"
        case .iCloud: "icloud"
        case .homeMac: "desktopcomputer"
        case .libraryPlace: "folder.badge.gearshape"
        }
    }

    private func color(_ k: TodayCard.Kind) -> Color {
        switch k {
        case .backup: .orange
        case .toSort, .automations: .blue
        case .duplicates, .similar, .alreadyInPhotos: .purple
        case .review: .gray
        case .iCloud: .teal
        case .homeMac: .green
        case .libraryPlace: .orange
        }
    }
}
