import Quartz
import SwiftUI

/// The system view of a file. Only for what `FilePreview` allows: the content of a wrong type could reach the network.
struct QuickLookView: NSViewRepresentable {
    let path: String

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        view.autostarts = false
        // SwiftUI may take the view away before the window closes.
        view.shouldCloseWithWindow = false
        view.previewItem = URL(filePath: path) as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}
