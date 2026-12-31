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

extension AppSection {
    /// Its part of the disk bar, along the gradient of the logo. Always next to the name: the color alone says nothing.
    var color: Color {
        switch self {
        case .docker: Color(.sectionPlum)
        case .development: Color(.sectionRose)
        case .apps: Color(.sectionCoral)
        case .files: Color(.sectionPeach)
        case .overview, .history: .accentColor
        }
    }
}
