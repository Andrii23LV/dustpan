import DustpanSystem
import SwiftUI

struct SettingsView: View {
    let history: HistoryModel

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings(history: history) }
            Tab("Access", systemImage: "lock.shield") { AccessSettings() }
        }
        .frame(width: 480)
    }
}

private struct GeneralSettings: View {
    let history: HistoryModel
    @AppStorage(HistoryRetention.key) private var keepingDays = HistoryRetention.standard
    @State private var isConfirming = false

    var body: some View {
        Form {
            Section {
                Picker("Keep history", selection: $keepingDays) {
                    ForEach(HistoryRetention.choices, id: \.self) { days in
                        if days == 0 { Text("Forever").tag(days) } else { Text("\(days) days").tag(days) }
                    }
                }
                Button("Clear History…", role: .destructive) { isConfirming = true }
                    .pointerStyle(.link)
                    .disabled(history.operations.isEmpty)
            } footer: {
                Text("A shorter period takes effect the next time you open Dustpan.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear the history?", isPresented: $isConfirming) {
            Button("Clear History", role: .destructive) { Task { await history.clear() } }
        } message: {
            Text("Dustpan will no longer be able to put these items back. Files stay in the Trash.")
        }
    }
}

private struct AccessSettings: View {
    @State private var isGranted = FullDiskAccess.isGranted
    @Environment(\.openURL) private var openURL

    private static let privacyPane = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    )!

    var body: some View {
        Form {
            Section {
                LabeledContent("Full Disk Access") {
                    Text(isGranted ? "Granted" : "Not granted")
                }
                Button("Open System Settings") { openURL(Self.privacyPane) }
                    .pointerStyle(.link)
            } footer: {
                Text("Optional. Needed to see all caches and app leftovers.")
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isGranted = FullDiskAccess.isGranted
        }
    }
}
