import SwiftUI

/// The order of the tabs is fixed, so sections do not jump around after a scan (FR-600).
enum AppSection: String, CaseIterable, Identifiable {
    case overview, docker, development, apps, files, history

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .overview: "Overview"
        case .docker: "Docker"
        case .development: "Development"
        case .apps: "Apps"
        case .files: "Files"
        case .history: "History"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "line.3.horizontal"
        case .docker: "shippingbox"
        case .development: "chevron.left.forwardslash.chevron.right"
        case .apps: "square.grid.2x2"
        case .files: "folder"
        case .history: "clock"
        }
    }
}

extension CleaningModel.Section {
    var tab: AppSection {
        switch self {
        case .development: .development
        case .files: .files
        case .apps: .apps
        }
    }
}

extension AppSection {
    /// For bars. Checked to be told apart with any color vision, in this order of the sections.
    /// Always next to the name: the color alone says nothing.
    var color: Color {
        switch self {
        case .docker: Color(.sectionBlue)
        case .development: Color(.sectionRose)
        case .apps: Color(.sectionCoral)
        case .files: Color(.sectionTeal)
        case .overview, .history: Accent.text
        }
    }

    /// For symbols: brighter in the dark, where a thin line needs it.
    var tint: Color {
        switch self {
        case .overview, .history: Accent.text
        case .docker: Color(.symbolBlue)
        case .development: Color(.symbolRose)
        case .apps: Color(.symbolCoral)
        case .files: Color(.symbolTeal)
        }
    }
}
