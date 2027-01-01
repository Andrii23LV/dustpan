import AppKit
import SwiftUI
import Testing

@testable import Dustpan

@MainActor struct SectionColorTests {
    @Test func `the bar after a cleanup goes from everything to what stayed`() {
        #expect(SweepBar.share(before: 300, removed: 225) == 0.25)
        #expect(SweepBar.share(before: 10, removed: 10) == 0)
        #expect(SweepBar.share(before: 0, removed: 0) == 0)
        #expect(SweepBar.share(before: 5, removed: 10) == 0)
    }

    /// 3:1 is what WCAG asks of symbols.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func `A11Y-005 symbols of every section are readable`(
        _ name: NSAppearance.Name
    ) throws {
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            for section in AppSection.allCases {
                do {
                    let window = try #require(NSColor.windowBackgroundColor.usingColorSpace(.sRGB))
                    let (tint, fill) = (NSColor(section.tint), NSColor(section.color))
                    // In a list, in the selected tab, and on the tile of the overview.
                    for other in [tint, fill] {
                        let tile = try #require(window.blended(withFraction: 0.2, of: other))
                        for background in [window, tile] {
                            #expect(try contrast(tint, background) >= 3, "\(section)")
                        }
                    }
                } catch { Issue.record(error) }
            }
        }
    }
}
