import DustpanModel
import DustpanPreview
import DustpanSystem
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What is known about the look of one file. The details and the preview window have one each.
@Observable
final class PreviewState {
    let item: Item
    private(set) var content: PreviewContent?
    private(set) var picture: CGImage?
    /// Long enough to say that the work goes on.
    private(set) var isSlow = false
    private(set) var isDownloading = false
    private(set) var isDownloadLate = false

    /// The same in both places, so that the system makes one picture for them.
    static let size = CGSize(width: 238, height: 180)

    init(_ item: Item) { self.item = item }

    /// - Parameter isRevealed: the user agreed to see the content of a secret file.
    func load(scale: CGFloat, isRevealed: Bool = false) async {
        let file = FilePreview(path: item.path, identity: item.identity)
        content = await file.preview(isRevealed: isRevealed)
        #if DEBUG
            if let sample = DemoData.preview {
                content = isRevealed ? .text("API_KEY=demo\n", isCut: false, isWeb: false) : sample
                return
            }
        #endif
        guard content == .quickLook else { return }
        let slow = Task {
            try await Task.sleep(for: .milliseconds(500))
            isSlow = true
        }
        let result = await Thumbnails.shared.thumbnail(of: file, size: Self.size, scale: scale)
        slow.cancel()
        isSlow = false
        switch result {
        case .image(let image): picture = image
        case .failed: content = .unavailable(.damaged)
        case .none: break
        }
    }

    /// The system goes on with the download when another row is selected; only the waiting ends.
    func download(scale: CGFloat) async {
        isDownloading = true
        isDownloadLate = false
        let start = ContinuousClock.now
        try? CloudFiles.download(item.path)
        // Also after the message: a big file takes its time.
        while (try? FileStatus(path: item.path))?.isCloudOnly == true {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            if CloudFiles.isLate(after: start.duration(to: .now), hasError: CloudFiles.hasDownloadError(item.path)) {
                isDownloading = false
                isDownloadLate = true
            }
        }
        isDownloading = false
        await load(scale: scale)
    }
}

extension Item {
    var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }
    var typeName: String { type?.localizedDescription ?? "" }
}
