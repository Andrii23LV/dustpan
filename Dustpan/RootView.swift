import SwiftUI

struct RootView: View {
    @Binding var selection: AppSection
    @Bindable var history: HistoryModel
    @Bindable var cleaning: CleaningModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @Environment(\.undoManager) private var undoManager
    #if DEBUG
        @Environment(\.openSettings) private var openSettings
    #endif
    @State private var width: CGFloat = 1100

    var body: some View {
        VStack(spacing: 0) {
            StatusBanners(history: history)
            if cleaning.needsSetup {
                WelcomeView(model: cleaning)
            } else {
                // All of them stay alive, so each keeps its scroll position and search.
                ZStack {
                    ForEach(AppSection.allCases) { section in
                        content(of: section)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(section == selection ? 1 : 0)
                            .allowsHitTesting(section == selection)
                            .disabled(section != selection)
                            .accessibilityHidden(section != selection)
                    }
                }
            }
        }
        .background { Backdrop() }
        .frame(minWidth: 860, minHeight: 560)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            if !cleaning.needsSetup {
                ToolbarItem(placement: .principal) {
                    SectionTabs(
                        selection: $selection,
                        sizes: [.development: cleaning.removableSize],
                        showsSizes: width >= 1000
                    )
                }
                if selection == .development {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Show Details", systemImage: "sidebar.trailing") { cleaning.showsDetails.toggle() }
                            .pointerStyle(.link)
                            .accessibilityValue(cleaning.showsDetails ? Text("Expanded") : Text("Collapsed"))
                    }
                }
            }
        }
        .sheet(item: $history.conflict) { ConflictSheet(conflict: $0, model: history) }
        .task {
            await history.load(keepingDays: keepingDays)
            #if DEBUG
                if AppMode.isDemo {
                    await history.fillWithDemo(home: cleaning.workspace.home)
                    await DemoData.play(cleaning, history, openSettings: { openSettings() }, select: { selection = $0 })
                }
            #endif
        }
        // The user may have emptied the Trash meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await history.load() }
        }
        .onChange(of: history.operations) { cleaning.refresh(from: history.operations) }
        .onChange(of: cleaning.isCleaning) { announce() }
        .onChange(of: undoManager, initial: true) { history.undoManager = undoManager }
    }

    @ViewBuilder private func content(of section: AppSection) -> some View {
        switch section {
        case .overview: OverviewView(model: cleaning, history: history, selection: $selection)
        case .development: DevelopmentView(model: cleaning, history: history)
        case .history: HistoryView(model: history)
        case .docker, .apps, .files:
            VStack(spacing: 0) {
                SectionHeader(section: section) {}
                ContentUnavailableView("Not ready yet", systemImage: section.symbol)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The start and the result, not every file.
    private func announce() {
        let text: LocalizedStringResource
        if cleaning.isCleaning {
            text = "Cleaning up…"
        } else if let summary = cleaning.summary {
            text = "Done: \(summary.moved.count) of \(summary.total) items, \(summary.size.aboutText)."
        } else {
            return
        }
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }
}
