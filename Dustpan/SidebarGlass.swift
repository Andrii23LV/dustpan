import SwiftUI

/// Liquid Glass panel behind the sidebar. Glass alone samples only the window, which is opaque,
/// so the layer below it lets the desktop through.
struct SidebarGlass: View {
    var body: some View {
        ZStack {
            BehindWindow()
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
                .padding(4)
        }
        .ignoresSafeArea()
    }
}

/// SwiftUI materials blend only within the window.
private struct BehindWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
