import DustpanSystem
import SwiftUI

@main
struct DustpanApp: App {
    @State private var selection = AppSection.overview

    init() {
        CloudFiles.disableDownloads()
    }

    var body: some Scene {
        Window("Dustpan", id: "main") {
            RootView(selection: $selection)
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
            SettingsView()
        }
    }
}
