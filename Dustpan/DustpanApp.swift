import DustpanSystem
import SwiftUI

@main
struct DustpanApp: App {
    @State private var selection = AppSection.overview
    @State private var history: HistoryModel

    init() {
        CloudFiles.disableDownloads()
        #if DEBUG
            if AppMode.isDemo {
                let folder = DemoData.folder
                _history = State(
                    initialValue: HistoryModel(database: folder.appending(path: "history.sqlite")) {
                        try DemoData.makeExecutor(folder: folder)
                    }
                )
                _selection = State(initialValue: .history)
                return
            }
        #endif
        let database = AppMode.databaseURL
        let isDryRun = AppMode.isDryRun
        _history = State(
            initialValue: HistoryModel(database: database) {
                try AppMode.makeExecutor(database: database, isDryRun: isDryRun)
            }
        )
    }

    var body: some Scene {
        Window("Dustpan", id: "main") {
            RootView(selection: $selection, history: history)
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            SidebarCommands()
            CommandGroup(before: .sidebar) {
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.title) { selection = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                Divider()
            }
        }

        Settings {
            SettingsView(history: history)
        }
    }
}
