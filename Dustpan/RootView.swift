import DustpanPreview
import SwiftUI

struct RootView: View {
    @Binding var selection: AppSection
    @Bindable var history: HistoryModel
    @Bindable var cleaning: CleaningModel
    let docker: DockerModel
    @Bindable var files: CleaningModel
    @Bindable var apps: CleaningModel
    let sorting: SortingModel
    let space: SpaceModel
    let cleanup: Cleanup
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
        @Environment(\.openSettings) private var openSettings
    #endif
    @State private var width: CGFloat = 1100
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 0) {
            StatusBanners(history: history)
            if cleaning.needsConsent {
                ConsentView(model: cleaning)
            } else if cleaning.needsSetup {
                WelcomeView(model: cleaning, scan: scans.all)
            } else {
                // All of them stay alive, so each keeps its scroll position and search.
                ZStack {
                    ForEach(AppSection.allCases) { section in
                        content(of: section)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(section == selection ? 1 : 0)
                            .offset(y: section == selection || reducesMotion ? 0 : 8)
                            .allowsHitTesting(section == selection)
                            .disabled(section != selection)
                            .accessibilityHidden(section != selection)
                            .environment(\.isSectionShown, section == selection)
                            .environment(\.sectionTint, section.tint)
                    }
                }
                .animation(reducesMotion ? nil : .quick, value: selection)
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
                if let model = detailed {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Show Details", systemImage: "sidebar.trailing") { model.showsDetails.toggle() }
                            .pointerStyle(.link)
                            .accessibilityValue(model.showsDetails ? Text("Expanded") : Text("Collapsed"))
                    }
                }
            }
        }
        .sheet(item: $history.conflict) { ConflictSheet(conflict: $0, model: history) }
        // Nothing is read or written before the consent, not even the history (TERMS-001).
        .task(id: cleaning.needsConsent) {
            guard !cleaning.needsConsent else { return }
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
                        space: space,
                        scans: scans,
                        cleanup: cleanup,
                        openSettings: { openSettings() },
                        openWindow: { openWindow(id: $0) },
                        select: { selection = $0 }
                    )
                }
            #endif
        }
        // The user may have emptied the Trash meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            files.checkAppList()
            if !cleaning.needsConsent { Task { await history.load() } }
        }
        .onChange(of: history.operations) {
            for model in models { model.refresh(from: history.operations) }
            sorting.refresh(from: history.operations)
            files.checkAppList()
        }
        .onChange(of: cleaning.isCleaning) { announce(cleaning) }
        .onChange(of: files.isCleaning) { announce(files) }
        .onChange(of: apps.isCleaning) { announce(apps) }
        .onChange(of: cleanup.isCleaning) { announce(isCleaning: cleanup.isCleaning, cleanup.summary) }
        .onChange(of: docker.isDeleting) { announceDocker() }
        .onChange(of: models.map(\.isScanning)) {
            // What came back during a stopped scan belongs to the earlier list.
            for model in models { model.refresh(from: history.operations) }
            files.checkAppList()
        }
        .onChange(of: detailed?.previewRequests) {
            if detailed?.hasPreview == true { openWindow(id: PreviewWindow.id) }
        }
        .onChange(of: docker.previewRequests) {
            if docker.hasPreview { openWindow(id: PreviewWindow.id) }
        }
        .onChange(of: history.previewRequests) {
            if history.hasPreview { openWindow(id: PreviewWindow.id) }
        }
        // The pictures are not needed without the window (PRV-PERF-004).
        .onDisappear {
            for model in models { model.closePreview() }
            docker.closePreview()
            history.closePreview()
            Task { await Thumbnails.shared.clear() }
        }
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
                space: space,
                scans: scans,
                cleanup: cleanup,
                selection: $selection
            )
        case .development: DevelopmentView(model: cleaning, history: history)
        case .history: HistoryView(model: history)
        case .docker: DockerView(model: docker, history: history)
        case .apps: AppsView(model: apps, history: history)
        case .files: FilesView(model: files, sorting: sorting, history: history)
        }
    }

    /// The section whose panel with details the button shows and hides.
    private var detailed: CleaningModel? {
        switch selection {
        case .development: cleaning
        case .apps: apps
        case .files: sorting.isShown ? nil : files
        case .overview, .docker, .history: nil
        }
    }

    private var models: [CleaningModel] { [cleaning, files, apps] }

    private var scans: Scans {
        Scans(development: cleaning, files: files, apps: apps, docker: docker, sorting: sorting)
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
        if !cleaning.isPart { announce(isCleaning: cleaning.isCleaning, cleaning.summary) }
    }

    private func announce(isCleaning: Bool, _ summary: CleaningModel.Summary?) {
        let text: LocalizedStringResource
        if isCleaning {
            text = "Cleaning up…"
        } else if let summary {
            text = "Done: \(summary.moved.count) of \(summary.total) items, \(summary.size.aboutText)."
        } else {
            return
        }
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }
}
