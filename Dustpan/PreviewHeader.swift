import DustpanModel
import DustpanPreview
import SwiftUI
import UniformTypeIdentifiers

/// What the selected file looks like, or why it is not shown. Give it a new `id` for another file.
struct PreviewHeader: View {
    let isBusy: Bool
    let scan: () -> Void
    @State private var state: PreviewState
    @Environment(\.displayScale) private var scale

    init(finding: Finding, isBusy: Bool, scan: @escaping () -> Void) {
        self.isBusy = isBusy
        self.scan = scan
        _state = State(initialValue: PreviewState(finding))
    }

    var body: some View {
        VStack(spacing: 8) {
            if let picture = state.picture {
                Image(decorative: picture, scale: scale)
                    .resizable()
                    .scaledToFit()
                    // A small picture stays small.
                    .frame(maxWidth: CGFloat(picture.width) / scale, maxHeight: PreviewState.size.height)
                    .accessibilityHidden(false)
                    .accessibilityLabel(Text(verbatim: state.item.name.escaped))
                    .accessibilityValue(Text(verbatim: state.item.typeName))
            } else {
                PreviewExplanation(state: state, isBusy: isBusy, scan: scan)
            }
        }
        // The rest of the panel does not jump when the picture comes (PRV-003).
        .frame(maxWidth: .infinity, minHeight: PreviewState.size.height)
        .task {
            await state.load(scale: scale)
            await state.watch(scale: scale)
        }
    }
}

/// The icon, why there is nothing else, and what can be done about it.
struct PreviewExplanation: View {
    let state: PreviewState
    let isBusy: Bool
    /// `nil` for a file in the Trash: a scan does not look there.
    let scan: (() -> Void)?
    /// In the window: the content of a secret file can be shown there.
    var reveal: (() -> Void)?
    /// How many times the user asked for the download.
    @State private var downloads = 0
    @Environment(\.displayScale) private var scale

    var body: some View {
        VStack(spacing: 8) {
            // By the name only, so that the file itself is not touched.
            Image(nsImage: NSWorkspace.shared.icon(for: state.item.type ?? .data))
                .resizable()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            explanation
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .task(id: downloads) { if downloads > 0 { await state.download(scale: scale) } }
    }

    @ViewBuilder private var explanation: some View {
        switch state.content {
        case .quickLook:
            if state.isBroken {
                caption(PreviewContent.Obstacle.damaged.text, PreviewContent.Obstacle.damaged.symbol)
            } else if state.isSlow {
                caption("Preparing preview…", "hourglass")
            }
        case .secret(let variables):
            caption("May contain passwords or keys, so the contents are hidden", "lock")
            if !variables.isEmpty {
                Text("Variables: \(variables.joined(separator: ", ")). Values are hidden")
                    .font(.callout).foregroundStyle(.quiet).lineLimit(3).multilineTextAlignment(.center)
            }
            if let reveal { button("Show Contents…", "eye", reveal) }
        case .unavailable(let obstacle):
            caption(obstacle.text, obstacle.symbol)
            if obstacle == .cloudOnly {
                if state.isDownloading {
                    ProgressView().controlSize(.small)
                } else {
                    if state.isDownloadLate {
                        caption("Not downloaded yet. Check the internet connection", "exclamationmark.triangle")
                    }
                    button("Download (\(state.item.identity.size.sizeText))", "icloud.and.arrow.down") {
                        downloads += 1
                    }
                }
            } else if let scan, obstacle == .changed || obstacle == .missing {
                button("Scan Again", "arrow.clockwise", scan).disabled(isBusy)
            } else if obstacle == .noAccess {
                GrantAccessButton().keyboardShortcut(reveal == nil ? nil : .defaultAction)
            }
        case .archive, .entries, .text, .address, .folder, .worktree, .app, nil: EmptyView()
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .pointerStyle(.link)
            // The window has nothing else to press.
            .keyboardShortcut(reveal == nil ? nil : .defaultAction)
    }

    private func caption(_ text: LocalizedStringResource, _ symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            if symbol == "exclamationmark.triangle" {
                StatusIcon(status: .warning)
            } else {
                Image(systemName: symbol)
            }
        }
        .font(.callout)
        .foregroundStyle(.quiet)
        .multilineTextAlignment(.center)
    }
}

extension PreviewContent.Obstacle {
    var text: LocalizedStringResource {
        switch self {
        case .noPreview: "No preview for this type"
        case .tooLarge: "The file is too large to preview"
        case .cloudOnly: "The file is stored in iCloud"
        case .changed: "The file has changed since the scan"
        case .missing: "The file is no longer there"
        case .noAccess: "No access to the file"
        case .damaged: "The file can't be shown. It may be damaged"
        }
    }

    var symbol: String {
        switch self {
        case .noPreview: "eye.slash"
        case .tooLarge: "arrow.up.left.and.arrow.down.right"
        case .cloudOnly: "icloud"
        case .changed: "arrow.triangle.2.circlepath"
        case .missing: "questionmark.folder"
        case .noAccess: "lock.shield"
        case .damaged: "exclamationmark.triangle"
        }
    }
}
