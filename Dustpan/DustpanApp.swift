import DustpanSystem
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Whether files are moving right now.
    var isChanging: () -> Bool = { false }

    /// Work that has started goes on without the window; the Dock icon brings the window back (FR-609).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !isChanging() }
}

@main
struct DustpanApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var selection = AppSection.overview
    @State private var history: HistoryModel
    @State private var cleaning: CleaningModel
    @State private var docker: DockerModel
    @State private var files: CleaningModel
    @State private var apps: CleaningModel
    @State private var sorting: SortingModel
    @State private var space: SpaceModel
    @State private var cleanup: Cleanup

    init() {
        CloudFiles.disableDownloads()
        let workspace = Self.workspace()
        let history = HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        _history = State(initialValue: history)
        let docker = DockerModel(workspace)
        _docker = State(initialValue: docker)
        let cleaning = CleaningModel(workspace)
        let files = CleaningModel(workspace, section: .files)
        let apps = CleaningModel(workspace, section: .apps)
        _cleaning = State(initialValue: cleaning)
        _files = State(initialValue: files)
        _apps = State(initialValue: apps)
        _cleanup = State(initialValue: Cleanup([cleaning, apps, files]))
        let sorting = SortingModel(workspace)
        _sorting = State(initialValue: sorting)
        _space = State(
            initialValue: SpaceModel(workspace, scans: [cleaning, files, apps], sorting: sorting, history: history)
        )
        delegate.isChanging = { history.isWorking || docker.isDeleting }
    }

    private static func workspace() -> Workspace {
        #if DEBUG
            if AppMode.isDemo {
                let isSlow = ProcessInfo.processInfo.arguments.contains("--slow")
                do {
                    return try DemoData.start(pause: isSlow ? .seconds(1) : .zero)
                } catch {
                    fatalError("The demo files could not be made: \(error)")
                }
            }
        #endif
        return .onThisMac(isDryRun: AppMode.isDryRun)
    }

    private var canRemove: Bool {
        guard !cleaning.needsSetup, !history.isWorking, !history.isUnavailable, !cleanup.isConfirming
        else { return false }
        if selection == .docker { return !docker.chosen.isEmpty && !docker.isBusy }
        if selection == .overview { return cleanup.canStart(with: history) }
        return active.map { !$0.chosen.isEmpty && !$0.isBusy } ?? false
    }

    /// The list the menu commands work with.
    private var active: CleaningModel? {
        switch selection {
        case .development: cleaning
        case .files: sorting.isShown ? nil : files
        case .apps: apps
        case .overview, .docker, .history: nil
        }
    }

    /// The list the preview window follows.
    private var previewList: (any PreviewList)? {
        switch selection {
        case .docker: docker
        case .history: history
        default: active
        }
    }

    private var checkList: (any CheckList)? { selection == .docker ? docker : active }

    private var showsDetails: Binding<Bool> {
        Binding {
            active?.showsDetails ?? false
        } set: {
            active?.showsDetails = $0
        }
    }

    private var isSectionBusy: Bool {
        switch selection {
        case .docker: docker.isBusy
        case .overview, .history: true
        case .development, .files, .apps: active?.isBusy ?? files.isBusy
        }
    }

    private var isBusy: Bool { cleaning.isBusy || files.isBusy || apps.isBusy || docker.isWorking }

    private var scans: Scans {
        Scans(development: cleaning, files: files, apps: apps, docker: docker, sorting: sorting)
    }

    private func documentWindow(_ document: TermsDocument) -> some Scene {
        Window(Text(document.title), id: document.rawValue) { TermsDocumentView(document: document) }
            .defaultSize(width: 560, height: 680)
            .windowResizability(.contentMinSize)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            // The Help menu has them.
            .commandsRemoved()
    }

    var body: some Scene {
        Window("Dustpan", id: "main") {
            RootView(
                selection: $selection,
                history: history,
                cleaning: cleaning,
                docker: docker,
                files: files,
                apps: apps,
                sorting: sorting,
                space: space,
                cleanup: cleanup
            )
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(before: .toolbar) {
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { selection = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                        .disabled(cleaning.needsSetup)
                }
                Divider()
                Toggle("Show Details", isOn: showsDetails)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(cleaning.needsSetup || active == nil)
            }
            CommandGroup(after: .textEditing) {
                Button("Find", systemImage: "magnifyingglass") {
                    if let list = scans.searched(in: selection) {
                        list.findRequests += 1
                    } else {
                        selection = .history
                        history.findRequests += 1
                    }
                }
                .keyboardShortcut("f")
                .disabled(cleaning.needsSetup)
            }
            CommandGroup(replacing: .help) { TermsButtons() }
            CommandMenu("Item") {
                Button("Scan Everything", systemImage: "arrow.clockwise") { scans.all() }
                    .keyboardShortcut("r")
                    .disabled(isBusy || cleaning.needsSetup)
                Button("Scan This Section") { scans.only(selection) }
                    .disabled(isSectionBusy || cleaning.needsSetup)
                Button("Stop", systemImage: "stop.fill") {
                    for model in [cleaning, files, apps] { model.stop() }
                    docker.stop()
                    space.stop()
                    cleanup.stop()
                }
                .keyboardShortcut(".")
                .disabled(!isBusy && !docker.isStarting && !space.isCounting)
                Divider()
                Button(
                    selection == .docker
                        ? "Delete Selected from Docker…"
                        : selection == .overview ? "Clean Up Suggested…" : "Move Selected to Trash…",
                    systemImage: "trash"
                ) {
                    switch selection {
                    case .docker: docker.confirmSelection()
                    case .overview:
                        // The progress and the result are under the overview, not under the map.
                        space.isShown = false
                        cleanup.isConfirming = true
                    default: active?.isConfirming = true
                    }
                }
                .keyboardShortcut(.delete)
                .disabled(!canRemove)
                Divider()
                Button("Select All", systemImage: "checkmark.square") { checkList?.selectAll() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(cleaning.needsSetup || checkList?.canSelectAll != true)
                Button("Deselect All", systemImage: "square") { checkList?.deselectAll() }
                    .keyboardShortcut("a", modifiers: [.command, .option])
                    .disabled(cleaning.needsSetup || checkList?.canDeselectAll != true)
                Divider()
                if selection == .docker {
                    PreviewButton(row: docker.focusedRow, list: docker)
                        .keyboardShortcut("y")
                        .disabled(cleaning.needsSetup || docker.focusedRow == nil)
                } else if selection == .history {
                    PreviewButton(row: history.focusedRow, list: history)
                        .keyboardShortcut("y")
                        .disabled(cleaning.needsSetup || history.focusedRow == nil)
                } else {
                    FindingActions(finding: active?.focusedFinding, model: active ?? cleaning)
                        .disabled(cleaning.needsSetup || active?.focusedFinding == nil)
                }
            }
        }

        Window("Quick Look", id: PreviewWindow.id) {
            PreviewWindow(list: previewList, home: cleaning.workspace.home, scan: { scans.only(selection) }) {
                for model in [cleaning, files, apps] { model.closePreview() }
                docker.closePreview()
                history.closePreview()
            }
        }
        .defaultSize(width: 760, height: 600)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // The Item menu has it.
        .commandsRemoved()

        documentWindow(.access)
        documentWindow(.terms)

        Settings {
            SettingsView(cleaning: cleaning, others: [files, apps], docker: docker, history: history)
        }
    }
}
