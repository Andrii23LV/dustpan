import SwiftUI

/// The main tabs in the toolbar. A segmented Picker drops the icons and a TabView does not fit
/// into the toolbar with sizes, so these are plain buttons on the system glass of the toolbar.
struct SectionTabs: View {
    @Binding var selection: AppSection
    let sizes: [AppSection: Int64]
    /// Sizes go first when the window is narrow.
    let showsSizes: Bool
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppSection.allCases) { section in
                Button {
                    selection = section
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: section.symbol)
                            .foregroundStyle(
                                section == selection ? TextStyle.symbol : .quiet
                            )
                        Text(section.title)
                        if showsSizes, let size = sizes[section], size > 0 {
                            Text(size.sizeText).font(.callout).monospacedDigit().foregroundStyle(.quiet)
                        }
                    }
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .matchedGeometryEffect(id: section, in: tabs)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityAddTraits(section == selection ? .isSelected : [])
            }
        }
        // One highlight for all, so it slides from tab to tab.
        .background {
            Capsule().fill(.quaternary).matchedGeometryEffect(id: selection, in: tabs, isSource: false)
        }
        .animation(reducesMotion ? nil : .snappy(duration: 0.3), value: selection)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Sections"))
    }
}

/// The name of the section with its own controls on the right.
struct SectionHeader<Controls: View>: View {
    let section: AppSection
    /// What the list below is.
    var note: LocalizedStringResource?
    @ViewBuilder let controls: Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text(section.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                controls
            }
            // Under the controls, or the date of the scan would have no room.
            if let note { Text(note).font(.callout).foregroundStyle(.quiet).lineLimit(1) }
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

extension EnvironmentValues {
    /// The other sections are transparent but still there.
    @Entry var isSectionShown = true
}

extension View {
    /// `help` for the content of a section: a transparent view would still show it over the section in front.
    func tip(_ text: String) -> some View { modifier(Tip(text: text)) }
}

private struct Tip: ViewModifier {
    let text: String
    @Environment(\.isSectionShown) private var isSectionShown

    func body(content: Content) -> some View {
        // Not an empty text: the system would still keep a place for it.
        if isSectionShown { content.help(text).transition(.identity) } else { content.transition(.identity) }
    }
}
