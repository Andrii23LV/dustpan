import DustpanSystem
import SwiftUI

struct SettingsView: View {
    let cleaning: CleaningModel
    /// `nil` when the history cannot be erased now.
    let others: [CleaningModel]
    let docker: DockerModel
    let history: HistoryModel

    var body: some View {
        if cleaning.needsConsent {
            // These tabs look at folders and at the access to the disk.
            ContentUnavailableView("Agree to the terms in the main window first", systemImage: "doc.text")
                .frame(width: 520, height: 260)
        } else {
            TabView {
                Tab("General", systemImage: "gearshape") { GeneralSettings(cleaning: cleaning) }
                Tab("Exclusions", systemImage: "hand.raised") { ExclusionSettings(cleaning: cleaning) }
                Tab("Access", systemImage: "lock.shield") {
                    AccessSettings(acceptedAt: cleaning.preferences.acceptedTermsAt)
                }
                Tab("Privacy", systemImage: "eye.slash") {
                    PrivacySettings(sections: [cleaning] + others, docker: docker, history: history)
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .frame(width: 520)
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var cleaning: CleaningModel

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
                Text("Takes effect with the next scan")
            }
            Section {
                Toggle(isOn: $cleaning.preferences.includesCloudDrive) {
                    SettingLabel(title: "Check iCloud Drive", symbol: "icloud")
                }
            } footer: {
                Text(
                    "Only big old files that are already on this Mac. Moving them to the Trash removes them from iCloud too."
                )
            }
        }
        .formStyle(.grouped)
    }

    private func days(_ title: LocalizedStringKey, _ symbol: String, _ value: Binding<Int>) -> some View {
        LabeledContent {
            HStack {
                Text("\(value.wrappedValue) days").monospacedDigit()
                Stepper(title, value: value, in: 1...365).labelsHidden()
            }
        } label: {
            SettingLabel(title: title, symbol: symbol)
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
                Text("Dustpan never suggests or moves these folders and anything inside them")
            }
            Section {
                SettingLabel(title: "Passwords, SSH keys, mail, messages, Photos and Music libraries", symbol: "lock")
                SettingLabel(
                    title: "System files, hidden folders and ~/Library, except known caches",
                    symbol: "gearshape.2"
                )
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
                    SettingLabel(title: "Full Disk Access", symbol: "externaldrive")
                }
                GrantAccessButton()
            } footer: {
                Text("Optional. Needed to see all caches and app leftovers.")
            }
            Section {
                TermsButtons()
            } footer: {
                if let acceptedAt {
                    Text("You agreed to the terms on \(acceptedAt.formatted(date: .long, time: .omitted))")
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isGranted = FullDiskAccess.isGranted
        }
    }
}

/// What the app keeps, where, how much and for how long.
private struct PrivacySettings: View {
    let sections: [CleaningModel]
    let docker: DockerModel
    let history: HistoryModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @State private var isConfirming = false
    @State private var sizes = (history: Int64(0), results: Int64(0))

    /// Here and not in the app: only a view that reads the models itself follows them while its window is open.
    private var isBusy: Bool { sections.contains(where: \.isBusy) || docker.isBusy || history.isWorking }
    private var workspace: Workspace { sections[0].workspace }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    SettingLabel(title: "Everything stays on your Mac", symbol: "lock").fontWeight(.medium)
                    Text(
                        "Dustpan collects no data about you and sends nothing. No accounts, analytics, or ads. Your history is stored only here, and you can erase it."
                    )
                    .foregroundStyle(.quiet)
                }
            } footer: {
                Text("One exception: a file from iCloud is downloaded by macOS, and only after you press the button.")
            }
            Section {
                size("History of actions", "clock.arrow.circlepath", sizes.history)
                size("Results of the last scans", "magnifyingglass", sizes.results)
                Picker(selection: $keepingDays) {
                    ForEach(HistoryRetention.choices, id: \.self) { days in
                        if days == 0 { Text("Forever").tag(days) } else { Text("\(days) days").tag(days) }
                    }
                } label: {
                    SettingLabel(title: "Keep history", symbol: "calendar")
                }
                HStack {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([workspace.folder])
                    }
                    Spacer()
                    Button("Erase History…", systemImage: "trash", role: .destructive) { isConfirming = true }
                        // A history that cannot be opened cannot be erased either.
                        .disabled(isBusy || history.isUnavailable)
                }
                .pointerStyle(.link)
            } header: {
                Text("Kept on this Mac")
            } footer: {
                Text(
                    "Only your account can read these files. A shorter period takes effect the next time you open Dustpan. Your folders, exclusions and rules are settings, so erasing keeps them."
                )
            }
        }
        .formStyle(.grouped)
        // The window grows, so nothing here is below its edge.
        .fixedSize(horizontal: false, vertical: true)
        // The end of a scan, a cleanup or the erasing: the files have changed.
        .onChange(of: isBusy, initial: true) { measure() }
        .confirmationDialog("Erase the history?", isPresented: $isConfirming) {
            Button("Erase History", role: .destructive) {
                Task { await history.erase(sections, docker) }
            }
        } message: {
            Text(
                "Dustpan will no longer be able to put anything back. Files stay in the Trash. The saved results of the scans are erased too."
            )
        }
    }

    private func measure() {
        sizes = workspace.ownFiles.sizes(database: workspace.database.lastPathComponent)
    }

    private func size(_ title: LocalizedStringKey, _ symbol: String, _ size: Int64) -> some View {
        LabeledContent {
            Text(size.sizeText).monospacedDigit()
        } label: {
            SettingLabel(title: title, symbol: symbol)
        }
    }
}

/// As wide as the icon of `FolderList`, so all titles start on one line.
private struct SettingLabel: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            SymbolIcon(name: symbol)
            Text(title)
        }
    }
}
