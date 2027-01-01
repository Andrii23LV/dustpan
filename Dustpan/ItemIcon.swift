import DustpanExecution
import DustpanModel
import SwiftUI
import UniformTypeIdentifiers

extension ItemKind {
    var symbol: String {
        switch self {
        case .file: "doc"
        case .folder: "folder"
        case .app: "app.dashed"
        case .nodeModules: "square.stack.3d.up"
        case .cache: "archivebox"
        case .worktree: "arrow.triangle.branch"
        case .dockerImage: "square.3.layers.3d"
        case .dockerContainer: "rectangle.split.3x1"
        case .dockerVolume: "cylinder"
        case .dockerCache: "archivebox"
        }
    }

    /// Where it is found. Gives the color in the history and in the overview.
    var section: AppSection {
        switch self {
        case .file, .folder: .files
        case .app: .apps
        case .nodeModules, .cache, .worktree: .development
        case .dockerImage, .dockerContainer, .dockerVolume, .dockerCache: .docker
        }
    }
}

/// Finder icon for what Finder shows, a symbol for the rest. Decorative: the text next to it says the same.
struct ItemIcon: View {
    let kind: ItemKind
    let name: String
    var size: CGFloat = 24

    var body: some View {
        Group {
            switch kind {
            case .file: Image(nsImage: finderIcon(or: .data)).resizable()
            case .app: Image(nsImage: finderIcon(or: .application)).resizable()
            case .folder: Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable()
            case .nodeModules, .cache, .worktree, .dockerImage, .dockerContainer, .dockerVolume, .dockerCache:
                SymbolIcon(name: kind.symbol, size: size).environment(\.sectionTint, kind.section.tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func finderIcon(or standard: UTType) -> NSImage {
        NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? standard)
    }
}

struct SymbolIcon: View {
    let name: String
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size * 2 / 3))
            .foregroundStyle(.symbol)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct OperationIcon: View {
    let operation: HistoryOperation

    var body: some View {
        let subjects = operation.subjects
        if operation.kind == .restore {
            SymbolIcon(name: "arrow.uturn.backward")
        } else if subjects.count == 1 {
            ItemIcon(kind: subjects[0].kind, name: subjects[0].name)
        } else if subjects.allSatisfy({ $0.kind == subjects[0].kind }) {
            SymbolIcon(name: subjects[0].kind == .file ? "doc.on.doc" : subjects[0].kind.symbol)
                .environment(\.sectionTint, subjects[0].kind.section.tint)
        } else {
            SymbolIcon(name: "tray.full")
        }
    }
}

/// The icon of the app on the same left line as the text below it: the image has an empty edge for the shadow.
struct AppLogo: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: size, height: size)
            .padding(.leading, -size / 10)
            .accessibilityHidden(true)
    }
}
