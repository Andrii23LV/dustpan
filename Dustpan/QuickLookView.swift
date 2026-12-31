import DustpanModel
import DustpanSystem
import Quartz
import SwiftUI

/// The system view of a file. Only for what `FilePreview` allows: the content of a wrong type could reach the network.
struct QuickLookView: NSViewRepresentable {
    let path: String
    let identity: FileIdentity

    /// A link to the file itself: whatever takes its place later is not shown (PRV-SAFE-010).
    /// - Parameter meanwhile: for the tests.
    static func file(_ path: String, _ identity: FileIdentity, meanwhile: () -> Void = {}) -> NSURL? {
        // Called this way, for Swift would turn the result back into a path.
        let link = (URL(filePath: path) as NSURL).perform(#selector(NSURL.fileReferenceURL))
        meanwhile()
        // The link stays with a file that was renamed, but the type was checked by the old name.
        guard let link = link?.takeUnretainedValue() as? NSURL, let current = link.path,
            (current as NSString).lastPathComponent == (path as NSString).lastPathComponent,
            (try? FileStatus(path: current))?.identity == identity
        else { return nil }
        return link
    }

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        view.autostarts = false
        // SwiftUI may take the view away before the window closes.
        view.shouldCloseWithWindow = false
        view.previewItem = Self.file(path, identity)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}
