import DustpanSystem
import SwiftUI

@main
struct DustpanApp: App {
    @State private var selection = AppSection.overview
    @State private var history: HistoryModel
    @State private var cleaning: CleaningModel
    @State private var docker: DockerModel

    init() {
        CloudFiles.disableDownloads()
        let workspace = Self.workspace()
        _history = State(
            initialValue: HistoryModel(database: workspace.database) { try workspace.makeExecutor() }
        )
        _cleaning = State(initialValue: CleaningModel(workspace))
        _docker = State(initialValue: DockerModel(workspace))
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
        guard !history.isWorking, !history.isUnavailable else { return false }
        return switch selection {
        case .development: !cleaning.chosen.isEmpty && !cleaning.isBusy
        case .docker: !docker.chosen.isEmpty && !docker.isBusy
        default: false
        }
    }

    var body: some Scene {
        Window("Dustpan", id: "main") {
            RootView(selection: $selection, history: history, cleaning: cleaning, docker: docker)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(before: .toolbar) {
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { selection = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                Divider()
                Toggle("Show Details", isOn: $cleaning.showsDetails)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(selection != .development)
            }
            CommandGroup(after: .textEditing) {
                Button("Find", systemImage: "magnifyingglass") {
                    selection = .history
                    history.findRequests += 1
                }
                .keyboardShortcut("f")
            }
            CommandMenu("Item") {
                Button("Scan Again", systemImage: "arrow.clockwise") {
                    if selection == .docker { docker.scan() } else { cleaning.scan() }
                }
                .keyboardShortcut("r")
                .disabled(cleaning.isBusy || cleaning.needsSetup)
                Button("Stop", systemImage: "stop.fill") {
                    cleaning.stop()
                    docker.stop()
                }
                .keyboardShortcut(".")
                .disabled(!cleaning.isBusy && !docker.isBusy)
                Divider()
                Button(
                    selection == .docker ? "Delete Selected from Docker…" : "Move Selected to Trash…",
                    systemImage: "trash"
                ) {
                    if selection == .docker { docker.confirmSelection() } else { cleaning.isConfirming = true }
                }
                .keyboardShortcut(.delete)
                .disabled(!canRemove)
                Divider()
                FindingActions(finding: cleaning.focusedFinding, model: cleaning)
                    .disabled(selection != .development || cleaning.focusedFinding == nil)
            }
        }

        Settings {
            SettingsView(history: history, cleaning: cleaning)
        }
    }
}
