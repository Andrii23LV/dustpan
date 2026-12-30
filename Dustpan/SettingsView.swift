import DustpanSystem
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Access", systemImage: "lock.shield") { AccessSettings() }
        }
        .frame(width: 480)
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
