import SwiftUI

/// Before and after a cleanup: the bar starts with everything found and is swept down to what stayed.
struct SweepBar: View {
    let before: Int64
    let removed: Int64
    let color: Color
    /// Kept outside: the bar comes back with the summary, but the sweep is only once.
    let isSwept: Bool
    let sweep: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    /// How much of the bar stays.
    static func share(before: Int64, removed: Int64) -> Double {
        before > 0 ? min(1, max(0, 1 - Double(removed) / Double(before))) : 0
    }

    var body: some View {
        let share = isSwept ? Self.share(before: before, removed: removed) : 1
        GeometryReader { geometry in
            let edge = geometry.size.width * share
            Capsule().fill(.quaternary)
            Capsule().fill(color).frame(width: edge)
            // The edge of the dustpan.
            Capsule().fill(.primary).frame(width: 3, height: 12)
                .position(x: max(1.5, edge - 1.5), y: 3)
        }
        .frame(maxWidth: 280).frame(height: 6)
        .animation(reducesMotion ? nil : .slow.delay(0.3), value: isSwept)
        .onAppear(perform: sweep)
        .accessibilityHidden(true)
    }
}
