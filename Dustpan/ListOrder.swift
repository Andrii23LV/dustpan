import DustpanModel
import SwiftUI

/// A row that can be put in order.
protocol Orderable {
    var title: String { get }
    var daysUnused: Int? { get }
    var size: Int64 { get }
    var canBeRemoved: Bool { get }
    /// Decides between equal rows.
    var orderID: String { get }
}

/// The order of the rows inside every group of a list (FR-015).
enum ListOrder: CaseIterable {
    case size, date, name

    /// What cannot be removed goes last. Equal rows stay largest first, so the order is always the same.
    func sorted<Row: Orderable>(_ rows: [Row]) -> [Row] {
        let bySize = rows.sorted { first, second in
            if first.canBeRemoved != second.canBeRemoved { return first.canBeRemoved }
            return first.size == second.size ? first.orderID < second.orderID : first.size > second.size
        }
        switch self {
        case .size: return bySize
        case .date: return bySize.sorted(by: { $0.daysUnused ?? -1 }, >)
        case .name: return bySize.sorted(by: \.title) { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .size: "Largest First"
        case .date: "Oldest First"
        case .name: "By Name"
        }
    }
}

extension Array where Element: Orderable {
    /// Every key is made once: a title is a translated text. Rows with equal keys keep their places.
    fileprivate func sorted<Key>(by key: (Element) -> Key, _ goesFirst: (Key, Key) -> Bool) -> [Element] {
        enumerated().map { (index: $0.offset, key: key($0.element), row: $0.element) }
            .sorted { first, second in
                if first.row.canBeRemoved != second.row.canBeRemoved { return first.row.canBeRemoved }
                if goesFirst(first.key, second.key) { return true }
                return !goesFirst(second.key, first.key) && first.index < second.index
            }
            .map(\.row)
    }
}

extension DockerContent.Row: Orderable {
    var canBeRemoved: Bool { true }
    /// By the date that the subtitle shows.
    var daysUnused: Int? { Age.days(since: items.compactMap { $0.stoppedAt ?? $0.createdAt }.max(), now: .now) }
    var orderID: String { items[0].id }
}

extension Finding: Orderable {
    var orderID: String { id }
    /// `nil` when nobody knows, and for caches: the date of the folder says nothing about its use.
    var daysUnused: Int? {
        switch reason {
        case .projectInactive(let days), .worktreeInactive(let days), .notOpened(let days), .added(let days),
            .unchanged(let days), .notLaunched(let days):
            days
        case .installer, .duplicate: Age.days(since: items.map(\.identity.modifiedAt).max(), now: .now)
        case .cache, .launchUnknown, .leftover, .ignoredInWorktree, .unusedInDocker, .sorted: nil
        }
    }
}

struct OrderMenu: View {
    @Binding var order: ListOrder

    var body: some View {
        Menu {
            Picker("Order", selection: $order) { ForEach(ListOrder.allCases, id: \.self) { Text($0.title) } }
                .pickerStyle(.inline)
        } label: {
            Label("Order", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerStyle(.link)
        .accessibilityValue(Text(order.title))
        .tip(String(localized: order.title))
    }
}
