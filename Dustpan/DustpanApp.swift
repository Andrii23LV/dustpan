import DustpanSystem
import SwiftUI

@main
struct DustpanApp: App {
    @State private var selection = AppSection.overview
    @State private var history: HistoryModel
    @State private var cleaning: CleaningModel
    @State private var docker: DockerModel
    @State private var files: CleaningModel
    @State private var apps: CleaningModel
    @State private var sorting: SortingModel

    init() {
        CloudFiles.disableDownloads()
        let workspace = Self.workspace()
        _history = State(
            initialValue: HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        )
        _cleaning = State(initialValue: CleaningModel(workspace))
        _docker = State(initialValue: DockerModel(workspace))
        _files = State(initialValue: CleaningModel(workspace, section: .files))
        _apps = State(initialValue: CleaningModel(workspace, section: .apps))
        _sorting = State(initialValue: SortingModel(workspace))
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
        guard !cleaning.needsSetup, !history.isWorking, !history.isUnavailable else { return false }
        if selection == .docker { return !docker.chosen.isEmpty && !docker.isBusy }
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

    private var isBusy: Bool { cleaning.isBusy || files.isBusy || apps.isBusy || docker.isWorking }

    private func scan() {
        switch selection {
        case .docker: docker.scan()
        case .apps: apps.scan()
        case .files:
            files.scan()
            sorting.plan()
        case .overview, .development, .history: cleaning.scan()
        }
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
                sorting: sorting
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
                    selection = .history
                    history.findRequests += 1
                }
                .keyboardShortcut("f")
                .disabled(cleaning.needsSetup)
            }
            CommandGroup(replacing: .help) { TermsButtons() }
            CommandMenu("Item") {
                Button("Scan Again", systemImage: "arrow.clockwise") { scan() }
                    .keyboardShortcut("r")
                    .disabled(isBusy || cleaning.needsSetup || (selection == .docker && docker.isBusy))
                Button("Stop", systemImage: "stop.fill") {
                    for model in [cleaning, files, apps] { model.stop() }
                    docker.stop()
                }
                .keyboardShortcut(".")
                .disabled(!isBusy && !docker.isStarting)
                Divider()
                Button(
                    selection == .docker ? "Delete Selected from Docker…" : "Move Selected to Trash…",
                    systemImage: "trash"
                ) {
                    if selection == .docker { docker.confirmSelection() } else { active?.isConfirming = true }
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
            PreviewWindow(list: previewList, home: cleaning.workspace.home, scan: scan) {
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
            SettingsView(
                cleaning: cleaning,
                // A history that cannot be opened cannot be erased either.
                erase: isBusy || docker.isStarting || history.isWorking || history.isUnavailable
                    ? nil : { await history.erase([cleaning, files, apps], docker) }
            )
        }
    }
}
