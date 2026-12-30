import SwiftUI

/// Faint logo colors behind the content. The colors in the catalog are transparent, so text keeps its contrast.
struct Backdrop: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if contrast == .standard {
            LinearGradient(
                colors: [Color(.backdropPeach), Color(.backdropCoral), Color(.backdropPlum)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }
}
