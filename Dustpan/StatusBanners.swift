import SwiftUI

/// Shown in every section while something limits what the app can do.
struct StatusBanners: View {
    let history: HistoryModel

    var body: some View {
        if history.isUnavailable {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(.blockedReason))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cleaning is off: history can't be saved.").fontWeight(.semibold)
                    Text("Without it, actions couldn't be undone. Check that your disk isn't full.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Try Again", systemImage: "arrow.clockwise") { Task { await history.load() } }.pointerStyle(
                    .link
                )
                Button("Show File", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([history.database])
                }
                .pointerStyle(.link)
            }
            .buttonBorderShape(.roundedRectangle(radius: 7))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
        }
        if AppMode.isDryRun {
            Label {
                Text(AppMode.isDemo ? "Demo: only sample files are used" : "Test mode: nothing on the disk changes")
            } icon: {
                Image(systemName: "testtube.2")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}
