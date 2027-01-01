import SwiftUI

/// A list with a search field (FR-013).
protocol Searchable: AnyObject, Observable {
    var search: String { get set }
    /// Grows with every Edit › Find.
    var findRequests: Int { get set }
}

struct SearchField<Model: Searchable>: View {
    @Bindable var model: Model
    var prompt: LocalizedStringKey = "Name or path"
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.quiet).accessibilityHidden(true)
            TextField(prompt, text: $model.search)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onExitCommand { model.search = "" }
            if !model.search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { model.search = "" }
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.quiet)
                    .pointerStyle(.link)
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 140, maxWidth: 180, minHeight: 26, maxHeight: 26)
        .background(.quinary, in: .rect(cornerRadius: 7))
        .onChange(of: model.findRequests) { isFocused = true }
    }
}

extension View {
    /// Instead of the rows when the search left none of them.
    func searchResult(_ search: String, isEmpty: Bool) -> some View {
        overlay {
            if !search.isEmpty, isEmpty { ContentUnavailableView.search(text: search) }
        }
    }
}

/// The action takes these too, so the bar says that they are there.
struct HiddenCount: View {
    let count: Int

    var body: some View {
        if count > 0 { Text("\(count) of them hidden").font(.callout).foregroundStyle(.quiet).monospacedDigit() }
    }
}
