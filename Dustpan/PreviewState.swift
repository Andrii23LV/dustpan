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
    private let copies: [String]
    /// The large view: an archive shows what is inside.
    private let isLarge: Bool
    private(set) var content: PreviewContent?
    private(set) var picture: CGImage?
    /// The system knows the type but could not make a picture. The large view may still work.
    private(set) var isBroken = false
    /// Long enough to say that the work goes on.
    private(set) var isSlow = false
    private(set) var isDownloading = false
    private(set) var isDownloadLate = false

    /// The same in both places, so that the system makes one picture for them.
    static let size = CGSize(width: 238, height: 180)

    init(_ item: Item, copies: [String] = [], isLarge: Bool = false) {
        self.item = item
        self.isLarge = isLarge
        self.copies = copies
    }

    /// The copies are the same, so the one that stays speaks for all.
    /// - Parameter names: of copies that the finding does not know.
    convenience init(_ finding: Finding, names: [String] = [], isLarge: Bool = false) {
        self.init(
            finding.duplicate?.kept ?? finding.items[0],
            copies: finding.items.map(\.name) + names,
            isLarge: isLarge
        )
    }

    /// - Parameter isRevealed: the user agreed to see the content of a secret file.
    func load(scale: CGFloat, isRevealed: Bool = false) async {
        let file = FilePreview(path: item.path, identity: item.identity, copies: copies)
        var new = await file.preview(isRevealed: isRevealed)
        if isLarge, new == .archive {
            // Only the first time: after a download the view that runs this must stay until the end.
            if content == nil { content = new }
            new = await file.entries()
        }
        content = new
        isBroken = false
        #if DEBUG
            if let sample = DemoData.preview {
                content = isRevealed ? .text("API_KEY=demo\n", isCut: false, isWeb: false) : sample
                return
            }
        #endif
        guard content == .quickLook else {
            picture = nil
            return
        }
        let slow = Task {
            try await Task.sleep(for: .milliseconds(500))
            isSlow = true
        }
        let result = await Thumbnails.shared.thumbnail(of: file, size: Self.size, scale: scale)
        slow.cancel()
        isSlow = false
        switch result {
        case .image(let image): picture = image
        case .failed: isBroken = true
        case .none: break
        }
    }

    /// Until the view goes away: the file may be deleted or changed while the user looks at it.
    func watch(scale: CGFloat) async {
        while (try? await Task.sleep(for: .seconds(1))) != nil {
            let isSame = (try? FileStatus(path: item.path))?.identity == item.identity
            let isKnown = [.unavailable(.changed), .unavailable(.missing), .unavailable(.noAccess)].contains(content)
            if isSame == isKnown { await load(scale: scale) }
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
        await load(scale: scale)
        isDownloading = false
    }
}

extension Item {
    var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }
    var typeName: String { type?.localizedDescription ?? "" }
}
