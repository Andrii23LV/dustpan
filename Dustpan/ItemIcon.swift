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
}

/// Finder icon for what Finder shows, a symbol for the rest. Decorative: the text next to it says the same.
struct ItemIcon: View {
    let kind: ItemKind
    let name: String

    var body: some View {
        Group {
            switch kind {
            case .file: Image(nsImage: finderIcon(or: .data)).resizable()
            case .app: Image(nsImage: finderIcon(or: .application)).resizable()
            case .folder: Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable()
            case .nodeModules, .cache, .worktree, .dockerImage, .dockerContainer, .dockerVolume, .dockerCache:
                SymbolIcon(name: kind.symbol)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private func finderIcon(or standard: UTType) -> NSImage {
        NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? standard)
    }
}

struct SymbolIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(Color(.symbolTint))
            .frame(width: 24, height: 24)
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
        } else {
            SymbolIcon(name: "tray.full")
        }
    }
}
