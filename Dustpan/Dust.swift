import DustpanModel
import SwiftUI

/// One thing that can be cleaned up, as a speck on the overview: the bigger, the more space (FR-608).
struct Speck: Identifiable, Hashable {
    let id: String
    let name: String
    let size: Int64
    /// `nil` when nobody knows how long it has been there.
    let days: Int?

    /// "design-export, 100.5 MB, 160 days"
    var text: String {
        [name, size.sizeText, String(localized: days.map { "\($0) days" } ?? "No date")].joined(separator: ", ")
    }
}

extension Reason {
    /// How long the thing has not been needed, as its section says it too.
    var days: Int? {
        switch self {
        case .projectInactive(let days), .notOpened(let days), .worktreeInactive(let days), .added(let days),
            .unchanged(let days), .notLaunched(let days):
            days
        case .cache, .ignoredInWorktree, .unusedInDocker, .installer, .duplicate, .launchUnknown, .leftover, .sorted:
            nil
        }
    }
}

extension CleaningModel {
    /// Together as large as `removableSize`, except for files that are in two findings.
    var specks: [Speck] {
        suggested.map { Speck(id: $0.id, name: $0.title, size: $0.size, days: $0.reason.days) }
    }
}

extension DockerModel {
    func specks(now: Date = .now) -> [Speck] {
        (rows + volumes).map { row in
            // The newest of several, as in the row itself.
            let date = row.items.compactMap { $0.stoppedAt ?? $0.createdAt }.max()
            let days = row.id == .buildCache ? nil : date.map { DustScale.days(since: $0, now: now) }
            return Speck(id: "\(row.id)", name: row.title, size: row.size, days: days)
        }
    }
}

/// The time under the specks. Not linear, or two years would push the last months into one point.
enum DustScale {
    static let stops: [(days: Int, title: LocalizedStringResource)] = [
        (0, "Today"), (30, "1 mo"), (90, "3 mo"), (180, "6 mo"), (365, "1 yr"), (730, "2 yr+"),
    ]
    /// Left of the time: things without a date.
    static let unknown = 0.0
    static let start = 0.18

    /// A damaged saved result may have any date in it.
    static func days(since date: Date, now: Date) -> Int {
        Int(min(max(0, now.timeIntervalSince(date) / 86_400), 1_000_000))
    }

    /// From 0 to 1.
    static func position(days: Int?) -> Double {
        guard let days = days.map({ max(0, $0) }) else { return unknown }
        let last = stops.count - 1
        let next = stops.firstIndex { $0.days > days } ?? last + 1
        guard next <= last else { return 1 }
        let (from, to) = (stops[next - 1].days, stops[next].days)
        let part = Double(next - 1) + Double(days - from) / Double(to - from)
        return start + part / Double(last) * (1 - start)
    }

    private static let largestDiameter = 26.0
    static let shift = 30.0

    struct Place: Identifiable {
        var id: String { speck.id }
        let speck: Speck
        let x: Double
        let diameter: Double
    }

    /// The center of a time in a lane: a speck on either end still fits.
    static func x(days: Int?, width: Double) -> Double {
        largestDiameter / 2 + (width - largestDiameter) * position(days: days)
    }

    /// Largest first, so small ones are drawn in front. The area shows the share of the largest in the same lane.
    /// Those of the same time stand side by side, never farther than `shift` from it. Too many cover each other.
    static func places(_ specks: [Speck], width: Double, limit: Int = 40) -> [Place] {
        let sorted = specks.sorted { ($0.size, $1.id) > ($1.size, $0.id) }.prefix(limit)
        let largest = Double(max(1, sorted.first?.size ?? 1))
        var places: [Place] = []
        for speck in sorted {
            let radius = max(6, largestDiameter * (Double(speck.size) / largest).squareRoot()) / 2
            let time = x(days: speck.days, width: width)
            // Without a date there is a place of its own, and the time starts after it.
            let today = x(days: 0, width: width)
            let from = speck.days == nil ? radius : max(today, time - shift)
            let to = speck.days == nil ? today - largestDiameter / 2 - radius : min(time + shift, width - radius)
            var best: Double?
            func consider(_ x: Double) {
                guard x >= from, x <= to, abs(x - time) < abs((best ?? .infinity) - time) else { return }
                let isFree = places.allSatisfy { abs($0.x - x) >= $0.diameter / 2 + radius + 0.99 }
                if isFree { best = x }
            }
            consider(time)
            for other in places {
                let distance = other.diameter / 2 + radius + 1
                consider(other.x + distance)
                consider(other.x - distance)
            }
            places.append(Place(speck: speck, x: best ?? time, diameter: radius * 2))
        }
        return places
    }
}

/// The specks of one section. Those that are gone are swept away to the left.
struct DustLane: View {
    static let height = 28.0

    let specks: [Speck]
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary).frame(height: 2)
                .frame(maxHeight: .infinity)
            ForEach(DustScale.places(specks, width: geometry.size.width)) { place in
                Circle()
                    .fill(color.opacity(0.75))
                    .strokeBorder(color, lineWidth: 1)
                    .frame(width: place.diameter, height: place.diameter)
                    .tip(place.speck.text)
                    .position(x: place.x, y: Self.height / 2)
                    .transition(
                        reducesMotion
                            ? .identity
                            : .asymmetric(
                                insertion: .scale(
                                    scale: 0.2,
                                    // The view of a positioned speck is the whole lane.
                                    anchor: UnitPoint(x: place.x / max(1, geometry.size.width), y: 0.5)
                                ).combined(with: .opacity),
                                removal: .offset(x: -90).combined(with: .opacity)
                            )
                    )
            }
        }
        .frame(height: Self.height)
        // The list of the section says the same in words.
        .accessibilityHidden(true)
    }
}

/// The names of the times, once for all lanes.
struct DustAxis: View {
    var body: some View {
        GeometryReader { geometry in
            Text("No date").fixedSize().frame(width: 80, alignment: .leading).position(x: 40, y: 8)
            ForEach(DustScale.stops, id: \.days) { stop in
                Text(stop.title).fixedSize()
                    .position(x: DustScale.x(days: stop.days, width: geometry.size.width), y: 8)
            }
        }
        .font(.caption).foregroundStyle(.quiet)
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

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
