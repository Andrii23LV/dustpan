import SwiftUI

struct RootView: View {
    @Binding var selection: AppSection
    @Bindable var history: HistoryModel
    @Bindable var cleaning: CleaningModel
    let docker: DockerModel
    @Bindable var files: CleaningModel
    @Bindable var apps: CleaningModel
    let sorting: SortingModel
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
                        sizes: [
                            .docker: docker.removableSize, .development: cleaning.removableSize,
                            .files: files.removableSize, .apps: apps.removableSize,
                        ],
                        showsSizes: width >= 1000
                    )
                }
                if let model = [.development: cleaning, .apps: apps][selection] {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Show Details", systemImage: "sidebar.trailing") { model.showsDetails.toggle() }
                            .pointerStyle(.link)
                            .accessibilityValue(model.showsDetails ? Text("Expanded") : Text("Collapsed"))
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
                    await DemoData.play(
                        cleaning,
                        history,
                        docker,
                        files: files,
                        apps: apps,
                        sorting: sorting,
                        openSettings: { openSettings() },
                        select: { selection = $0 }
                    )
                }
            #endif
        }
        // The user may have emptied the Trash meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await history.load() }
        }
        .onChange(of: history.operations) {
            for model in models { model.refresh(from: history.operations) }
            sorting.refresh(from: history.operations)
        }
        .onChange(of: models.map(\.preferences)) { old, new in
            // They all show the same settings, wherever one was changed.
            guard let changed = zip(old, new).first(where: { $0 != $1 })?.1 else { return }
            for model in models where model.preferences != changed { model.preferences = changed }
        }
        .onChange(of: files.preferences.sortRules) { sorting.refresh() }
        .onChange(of: files.preferences.exclusions) { sorting.refresh() }
        .onChange(of: cleaning.isCleaning) { announce(cleaning) }
        .onChange(of: files.isCleaning) { announce(files) }
        .onChange(of: apps.isCleaning) { announce(apps) }
        .onChange(of: docker.isDeleting) { announceDocker() }
        // One scan for everything, wherever it was started.
        .onChange(of: cleaning.isScanning) { if cleaning.isScanning { scanRest() } }
        .onChange(of: undoManager, initial: true) { history.undoManager = undoManager }
    }

    @ViewBuilder private func content(of section: AppSection) -> some View {
        switch section {
        case .overview:
            OverviewView(
                model: cleaning,
                files: files,
                apps: apps,
                docker: docker,
                history: history,
                selection: $selection
            )
        case .development: DevelopmentView(model: cleaning, history: history)
        case .history: HistoryView(model: history)
        case .docker: DockerView(model: docker, history: history)
        case .apps: AppsView(model: apps, history: history)
        case .files: FilesView(model: files, sorting: sorting, history: history)
        }
    }

    private var models: [CleaningModel] { [cleaning, files, apps] }

    private func scanRest() {
        docker.scan()
        files.scan()
        apps.scan()
        sorting.plan()
    }

    private func announceDocker() {
        let text: LocalizedStringResource
        if docker.isDeleting {
            text = "Deleting…"
        } else if let summary = docker.summary {
            text = "Deleted \(summary.deleted.count) of \(summary.total), \(summary.size.aboutText)."
        } else {
            return
        }
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }

    /// The start and the result, not every file.
    private func announce(_ cleaning: CleaningModel) {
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
