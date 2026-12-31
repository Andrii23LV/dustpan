import DustpanSystem
import SwiftUI

struct SettingsView: View {
    let cleaning: CleaningModel
    /// `nil` when the history cannot be erased now.
    let erase: (() async -> Void)?

    var body: some View {
        if cleaning.needsConsent {
            // These tabs look at folders and at the access to the disk.
            ContentUnavailableView("Agree to the terms in the main window first", systemImage: "doc.text")
                .frame(width: 520, height: 260)
        } else {
            TabView {
                Tab("General", systemImage: "gearshape") { GeneralSettings(cleaning: cleaning, erase: erase) }
                Tab("Exclusions", systemImage: "hand.raised") { ExclusionSettings(cleaning: cleaning) }
                Tab("Access", systemImage: "lock.shield") {
                    AccessSettings(acceptedAt: cleaning.preferences.acceptedTermsAt)
                }
            }
            .frame(width: 520)
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var cleaning: CleaningModel
    let erase: (() async -> Void)?
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @State private var isConfirming = false

    var body: some View {
        Form {
            Section {
                FolderList(
                    title: "Project folders",
                    symbol: "folder",
                    paths: Binding(
                        get: { cleaning.preferences.projectFolders ?? [] },
                        set: { cleaning.preferences.projectFolders = $0 }
                    ),
                    home: cleaning.workspace.home
                )
            }
            Section {
                days("Files and apps", "doc", $cleaning.preferences.thresholds.files)
                days("Projects", "square.stack.3d.up", $cleaning.preferences.thresholds.projects)
                days("Worktrees", "arrow.triangle.branch", $cleaning.preferences.thresholds.worktrees)
            } header: {
                Text("Suggest after no changes for")
            } footer: {
                Text("Takes effect with the next scan.")
            }
            Section {
                Toggle(isOn: $cleaning.preferences.includesCloudDrive) {
                    Label("Check iCloud Drive", systemImage: "icloud")
                }
            } footer: {
                Text(
                    "Only big old files that are already on this Mac. Moving them to the Trash removes them from iCloud too."
                )
            }
            Section {
                Picker(selection: $keepingDays) {
                    ForEach(HistoryRetention.choices, id: \.self) { days in
                        if days == 0 { Text("Forever").tag(days) } else { Text("\(days) days").tag(days) }
                    }
                } label: {
                    Label("Keep history", systemImage: "clock.arrow.circlepath")
                }
                Button("Erase History…", systemImage: "trash", role: .destructive) { isConfirming = true }
                    .pointerStyle(.link)
                    .disabled(erase == nil)
            } footer: {
                Text("A shorter period takes effect the next time you open Dustpan.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Erase the history?", isPresented: $isConfirming) {
            Button("Erase History", role: .destructive) { Task { await erase?() } }
        } message: {
            Text(
                "Dustpan will no longer be able to put anything back. Files stay in the Trash. The saved results of the scans are erased too."
            )
        }
    }

    private func days(_ title: LocalizedStringKey, _ symbol: String, _ value: Binding<Int>) -> some View {
        LabeledContent {
            HStack {
                Text("\(value.wrappedValue) days").monospacedDigit()
                Stepper(title, value: value, in: 1...365).labelsHidden()
            }
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

private struct ExclusionSettings: View {
    @Bindable var cleaning: CleaningModel

    var body: some View {
        Form {
            Section {
                FolderList(
                    title: "Your exclusions",
                    symbol: "hand.raised",
                    paths: $cleaning.preferences.exclusions,
                    home: cleaning.workspace.home
                )
                .disabled(cleaning.isCleaning)
            } footer: {
                Text("Dustpan never suggests or moves these folders and anything inside them.")
            }
            Section {
                Label("Passwords, SSH keys, mail, messages, Photos and Music libraries", systemImage: "lock")
                Label("System files, hidden folders and ~/Library, except known caches", systemImage: "gearshape.2")
            } header: {
                Text("Always protected")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccessSettings: View {
    let acceptedAt: Date?
    @State private var isGranted = FullDiskAccess.isGranted

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Label(
                        isGranted ? "Granted" : "Not granted",
                        systemImage: isGranted ? "checkmark.circle" : "xmark.circle"
                    )
                } label: {
                    Label("Full Disk Access", systemImage: "externaldrive")
                }
                GrantAccessButton()
            } footer: {
                Text("Optional. Needed to see all caches and app leftovers.")
            }
            Section {
                TermsButtons()
            } footer: {
                if let acceptedAt {
                    Text("You agreed to the terms on \(acceptedAt.formatted(date: .long, time: .omitted)).")
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isGranted = FullDiskAccess.isGranted
        }
    }
}
