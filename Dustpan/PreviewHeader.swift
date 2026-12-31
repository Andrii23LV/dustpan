import DustpanModel
import DustpanPreview
import DustpanSystem
import SwiftUI
import UniformTypeIdentifiers

/// What the selected file looks like, or why it is not shown. Give it a new `id` for another file.
struct PreviewHeader: View {
    let item: Item
    let isBusy: Bool
    let scan: () -> Void

    @State private var preview: PreviewContent?
    @State private var picture: CGImage?
    @State private var isSlow = false
    @State private var isDownloading = false
    @State private var hasDownloadFailed = false
    @Environment(\.displayScale) private var scale

    private static let size = CGSize(width: 238, height: 180)

    var body: some View {
        VStack(spacing: 8) {
            if let picture {
                Image(decorative: picture, scale: scale)
                    .resizable()
                    .scaledToFit()
                    // A small picture stays small.
                    .frame(maxWidth: CGFloat(picture.width) / scale, maxHeight: Self.size.height)
                    .accessibilityHidden(false)
                    .accessibilityLabel(Text(verbatim: item.name))
                    .accessibilityValue(Text(verbatim: typeName))
            } else {
                // By the name only, so that the file itself is not touched.
                Image(nsImage: NSWorkspace.shared.icon(for: type ?? .data))
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                explanation
            }
        }
        // The rest of the panel does not jump when the picture comes (PRV-003).
        .frame(maxWidth: .infinity, minHeight: Self.size.height)
        .task { await load() }
        .task(id: isDownloading) { if isDownloading { await download() } }
    }

    private var type: UTType? { UTType(filenameExtension: (item.name as NSString).pathExtension) }
    private var typeName: String { type?.localizedDescription ?? "" }

    @ViewBuilder private var explanation: some View {
        switch preview {
        case .quickLook:
            if isSlow { caption("Preparing preview…", "hourglass") }
        case .secret(let variables):
            caption("May contain passwords or keys, so the contents are hidden", "lock")
            if !variables.isEmpty {
                Text("Variables: \(variables.joined(separator: ", ")). Values are hidden")
                    .font(.callout).foregroundStyle(.quiet).lineLimit(3).multilineTextAlignment(.center)
            }
        case .unavailable(let obstacle):
            caption(obstacle.text, obstacle.symbol)
            if obstacle == .cloudOnly {
                if isDownloading {
                    ProgressView().controlSize(.small)
                } else {
                    if hasDownloadFailed { caption("The file couldn't be downloaded", "exclamationmark.triangle") }
                    Button("Download (\(item.identity.size.sizeText))", systemImage: "icloud.and.arrow.down") {
                        isDownloading = true
                    }
                    .buttonBorderShape(.roundedRectangle(radius: 7))
                    .pointerStyle(.link)
                }
            } else if obstacle == .changed || obstacle == .missing {
                Button("Scan Again", systemImage: "arrow.clockwise", action: scan)
                    .buttonBorderShape(.roundedRectangle(radius: 7))
                    .pointerStyle(.link)
                    .disabled(isBusy)
            } else if obstacle == .noAccess {
                GrantAccessButton().buttonBorderShape(.roundedRectangle(radius: 7))
            }
        case .text, .address, .archive, nil: EmptyView()
        }
    }

    private func caption(_ text: LocalizedStringResource, _ symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.callout)
        .foregroundStyle(.quiet)
        .multilineTextAlignment(.center)
    }

    private func load() async {
        let file = FilePreview(path: item.path, identity: item.identity)
        preview = await file.preview(isRevealed: false)
        #if DEBUG
            if let sample = DemoData.preview {
                preview = sample
                return
            }
        #endif
        guard preview == .quickLook else { return }
        let slow = Task {
            try await Task.sleep(for: .milliseconds(500))
            isSlow = true
        }
        let result = await Thumbnails.shared.thumbnail(of: file, size: Self.size, scale: scale)
        slow.cancel()
        isSlow = false
        switch result {
        case .image(let image): picture = image
        case .failed: preview = .unavailable(.damaged)
        case .none: break
        }
    }

    /// The system goes on with the download when another row is selected; only the waiting ends.
    private func download() async {
        defer { isDownloading = false }
        hasDownloadFailed = false
        do {
            try CloudFiles.download(item.path)
            while CloudFiles.isWaiting(item.path) { try await Task.sleep(for: .milliseconds(300)) }
            await load()
            hasDownloadFailed = preview == .unavailable(.cloudOnly)
        } catch {
            hasDownloadFailed = !(error is CancellationError)
        }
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
