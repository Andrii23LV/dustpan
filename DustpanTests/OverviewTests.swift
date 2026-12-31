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
            // A slow Mac needs longer to draw the window.
            let end = ContinuousClock.now + (isShown ? .seconds(10) : .milliseconds(300))
            while view.trackingAreas.isEmpty, .now < end { try await Task.sleep(for: .milliseconds(20)) }
            return !view.trackingAreas.isEmpty
        }
        #expect(try await hasTooltip(isShown: true))
        #expect(try await !hasTooltip(isShown: false))
    }

    @Test func `FR-004 the percentage is only for a scan that knows it`() async throws {
        let workspace = try DemoData.workspace()
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        let model = CleaningModel(workspace)
        #expect(ScanningBar.fraction(of: model) == nil)
        model.scan()
        #expect(ScanningBar.fraction(of: model) == 0)
        while model.isScanning { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ScanningBar.fraction(of: model) == nil)
    }
}
