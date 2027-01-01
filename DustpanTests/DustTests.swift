import AppKit
import DustpanModel
import SwiftUI
import Testing

@testable import Dustpan

@MainActor struct DustTests {
    private func speck(_ id: String, _ size: Int64, days: Int?) -> Speck {
        Speck(id: id, name: id, size: size, days: days)
    }

    @Test func `FR-608 farther right means longer, and no date is apart`() {
        let days = [0, 14, 30, 64, 90, 180, 365, 729, 730]
        let positions = days.map { DustScale.position(days: $0) }
        #expect(positions == positions.sorted() && Set(positions).count == days.count)
        #expect(positions.first == DustScale.start && positions.last == 1 && DustScale.position(days: 5000) == 1)
        #expect(DustScale.position(days: nil) < DustScale.start)
        // The names under the lanes stand exactly there.
        for (index, stop) in DustScale.stops.enumerated() {
            let even = DustScale.start + (1 - DustScale.start) * Double(index) / 5
            #expect(abs(DustScale.position(days: stop.days) - even) < 0.0001)
        }
    }

    @Test func `FR-608 specks of the same day do not hide each other`() {
        let same = [speck("a", 100, days: 64), speck("b", 90, days: 64), speck("c", 1, days: 64)]
        let undated = [speck("d", 80, days: nil), speck("e", 70, days: nil)]
        let places = DustScale.places(same + undated, width: 600)
        #expect(places.map(\.id) == ["a", "b", "d", "e", "c"])
        for (index, one) in places.enumerated() {
            for other in places[(index + 1)...] where (one.speck.days == nil) == (other.speck.days == nil) {
                #expect(abs(one.x - other.x) >= (one.diameter + other.diameter) / 2)
            }
        }
        let today = DustScale.x(days: 0, width: 600)
        #expect(places.filter { $0.speck.days == nil }.allSatisfy { $0.x + $0.diameter / 2 <= today })
    }

    @Test func `FR-608 many specks stay near their day and inside the lane`() {
        let many = (0..<60).map { speck("\($0)", 100, days: $0 % 2 == 0 ? 730 : 64) }
        let places = DustScale.places(many, width: 500)
        #expect(places.count == 40)
        for place in places {
            #expect(abs(place.x - DustScale.x(days: place.speck.days, width: 500)) <= DustScale.shift)
            #expect(place.x + place.diameter / 2 <= 500 && place.x >= place.diameter / 2)
        }
    }

    @Test func `FR-608 every suggested thing is a speck with the days of its reason`() async throws {
        let workspace = try DemoData.start(pause: .zero)
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        let (development, docker) = (CleaningModel(workspace), DockerModel(workspace))
        development.scan()
        docker.scan()
        while development.isScanning || docker.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        let specks = development.specks
        #expect(specks.reduce(0) { $0 + $1.size } == development.removableSize)
        #expect(specks.contains { $0.days == 64 } && specks.contains { $0.days == nil })
        let found = docker.specks()
        #expect(found.count == docker.rows.count + docker.volumes.count && Set(found.map(\.id)).count == found.count)
        // Docker tells only that the cache is older than a month.
        #expect(found.first { $0.id == "buildCache" }?.days == nil)
        #expect(found.contains { ($0.days ?? 0) > 365 })
    }

    @Test func `the bar after a cleanup goes from everything to what stayed`() {
        #expect(SweepBar.share(before: 300, removed: 225) == 0.25)
        #expect(SweepBar.share(before: 10, removed: 10) == 0)
        #expect(SweepBar.share(before: 0, removed: 0) == 0)
        #expect(SweepBar.share(before: 5, removed: 10) == 0)
    }

    @Test func `FR-009 a damaged date does not stop the app`() {
        #expect(DustScale.position(days: -5) == DustScale.start && DustScale.position(days: .max) == 1)
        #expect(DustScale.days(since: Date(timeIntervalSinceReferenceDate: -1e300), now: .now) == 1_000_000)
        #expect(DustScale.days(since: .distantFuture, now: .now) == 0)
        let place = DustScale.places([speck("a", 1, days: .min), speck("b", .max, days: .max)], width: 300)
        #expect(place.count == 2)
    }

    @Test func `FR-608 things of today do not stand among those without a date`() {
        let specks = (0..<6).map { speck("\($0)", 100, days: 0) } + [speck("x", 100, days: nil)]
        let places = DustScale.places(specks, width: 380)
        let today = DustScale.x(days: 0, width: 380)
        #expect(places.allSatisfy { ($0.speck.days == nil) == ($0.x < today) })
    }

    /// 3:1 is what WCAG asks of symbols.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func `A11Y-005 symbols of every section are readable`(
        _ name: NSAppearance.Name
    ) throws {
        func luminance(_ color: NSColor) throws -> Double {
            let rgb = try #require(color.usingColorSpace(.sRGB))
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
        }
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            for section in AppSection.allCases {
                do {
                    let window = try #require(NSColor.windowBackgroundColor.usingColorSpace(.sRGB))
                    let (tint, fill) = (NSColor(section.tint), NSColor(section.color))
                    // In a list, in the selected tab, and on the tile of the overview.
                    for other in [tint, fill] {
                        let tile = try #require(window.blended(withFraction: 0.2, of: other))
                        for background in [window, tile] {
                            let pair = try [luminance(tint), luminance(background)].sorted()
                            #expect((pair[1] + 0.05) / (pair[0] + 0.05) >= 3, "\(section)")
                        }
                    }
                } catch { Issue.record(error) }
            }
        }
    }
}
