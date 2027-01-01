import DustpanModel
import Foundation
import Testing

@testable import Dustpan

@MainActor @Suite(.serialized) struct ListOrderTests {
    @Test func `FR-015 rows by size, age and name, what cannot go is last`() async throws {
        let workspace = try DemoData.start(pause: .zero)
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        let files = CleaningModel(workspace, section: .files)
        let models = [CleaningModel(workspace), files, CleaningModel(workspace, section: .apps)]
        for model in models { model.scan() }
        while models.contains(where: \.isScanning) { try await Task.sleep(for: .milliseconds(5)) }
        for model in models {
            for order in ListOrder.allCases {
                model.order = order
                for group in CleaningModel.Group.allCases {
                    let all = model.rows(of: group)
                    let rows = all.filter(\.canBeRemoved)
                    #expect(all.prefix(rows.count).allSatisfy { $0.canBeRemoved })
                    for (first, second) in zip(rows, rows.dropFirst()) {
                        switch order {
                        case .size: #expect(first.size >= second.size)
                        case .date: #expect(first.daysUnused ?? -1 >= second.daysUnused ?? -1)
                        case .name: #expect(first.title.localizedStandardCompare(second.title) != .orderedDescending)
                        }
                    }
                }
            }
        }
        #expect(files.rows.contains { $0.daysUnused != nil })
        files.order = .size
        let bySize = files.shownRows.map(\.id)
        files.order = .name
        #expect(files.shownRows.map(\.id) != bySize && Set(files.shownRows.map(\.id)) == Set(bySize))
    }
}
