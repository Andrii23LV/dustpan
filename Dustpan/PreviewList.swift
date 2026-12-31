import SwiftUI

/// A list whose focused row the preview window shows (PRV-010).
protocol PreviewList: AnyObject {
    associatedtype Row: Identifiable
    /// Exactly what is on the screen, from top to bottom.
    var shownRows: [Row] { get }
    var focused: Row.ID? { get set }
    var focusedRow: Row? { get }
    var isPreviewing: Bool { get set }
    /// Grows with every request, so that a window behind others comes to the front.
    var previewRequests: Int { get set }
    /// Nothing may show what is about to go.
    var isRemoving: Bool { get }
    func toggle(_ row: Row)
}

extension PreviewList {
    var focusedRow: Row? { shownRows.first { $0.id == focused } }
    var previewed: Row? { isPreviewing ? focusedRow : nil }
    var hasPreview: Bool { previewed != nil }

    /// Opens the preview, or closes it when it already shows this one.
    func preview(_ row: Row) {
        guard !isRemoving else { return }
        isPreviewing = previewed?.id != row.id
        focused = row.id
        if isPreviewing { previewRequests += 1 }
    }

    func closePreview() { isPreviewing = false }

    /// The arrows of the preview window (PRV-011).
    func moveFocus(by step: Int) {
        if let row = row(by: step) { focused = row.id }
    }

    func canMoveFocus(by step: Int) -> Bool { row(by: step) != nil }

    private func row(by step: Int) -> Row? {
        let rows = shownRows
        guard let index = rows.firstIndex(where: { $0.id == focused }), rows.indices.contains(index + step) else {
            return nil
        }
        return rows[index + step]
    }
}

/// The keys of every list that has a preview.
private struct PreviewListKeys<List: PreviewList>: ViewModifier {
    let list: List

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onKeyPress(.space, phases: .down) { _ in
                    guard let row = list.focusedRow else { return .ignored }
                    list.preview(row)
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { _ in
                    guard let row = list.focusedRow else { return .ignored }
                    list.toggle(row)
                    return .handled
                }
                // The arrows of the preview window move the focus without the list.
                .onChange(of: list.focused) {
                    if list.isPreviewing, let focused = list.focused { proxy.scrollTo(focused) }
                }
        }
    }
}

extension View {
    func previewKeys(_ list: some PreviewList) -> some View { modifier(PreviewListKeys(list: list)) }
}

struct PreviewButton<List: PreviewList>: View {
    let row: List.Row?
    let list: List
    var isWide = false

    var body: some View {
        Button {
            if let row { list.preview(row) }
        } label: {
            Label("Quick Look", systemImage: "eye").frame(maxWidth: isWide ? .infinity : nil)
        }
        .disabled(list.isRemoving)
        .pointerStyle(.link)
    }
}

/// A list with checkboxes (FR-010).
protocol CheckList: AnyObject {
    var canSelectAll: Bool { get }
    var canDeselectAll: Bool { get }
    func selectAll()
    func deselectAll()
}

struct SelectionButtons: View {
    let list: any CheckList

    var body: some View {
        HStack(spacing: 6) {
            Button("Select All", systemImage: "checkmark.square") { list.selectAll() }
                .disabled(!list.canSelectAll)
                .tip(String(localized: "Select All"))
            Button("Deselect All", systemImage: "square") { list.deselectAll() }
                .disabled(!list.canDeselectAll)
                .tip(String(localized: "Deselect All"))
        }
        .fixedSize()
        .controlSize(.regular)
        .pointerStyle(.link)
    }
}
