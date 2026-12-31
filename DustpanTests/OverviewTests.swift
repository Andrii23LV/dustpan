import AppKit
import SwiftUI
import Testing

@testable import Dustpan

@MainActor struct OverviewTests {
    /// The tooltip of a transparent section used to come up over the section in front of it.
    @Test func `a section that is not shown has no tooltips`() async throws {
        func hasTooltip(isShown: Bool) async throws -> Bool {
            let view = NSHostingView(
                rootView: Text(verbatim: "Row").tip("Created 2 weeks ago").opacity(isShown ? 1 : 0)
                    .environment(\.isSectionShown, isShown).frame(width: 200, height: 100)
            )
            let window = NSWindow(
                contentRect: NSRect(x: -3000, y: -3000, width: 200, height: 100),
                styleMask: .titled,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderBack(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            return !view.trackingAreas.isEmpty
        }
        #expect(try await hasTooltip(isShown: true))
        #expect(try await !hasTooltip(isShown: false))
    }

    @Test func `FR-004 the progress counts all sections`() {
        #expect(ScanningBar.fraction(development: 0, others: [true, true, true]) == 0)
        #expect(ScanningBar.fraction(development: 1, others: [false, false, false]) == 1)
        let half = ScanningBar.fraction(development: 0.5, others: [false, false, false])
        #expect(half > 0.5 && half < 0.6)
    }
}
