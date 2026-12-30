import SwiftUI

/// The main tabs in the toolbar. A segmented Picker drops the icons and a TabView does not fit
/// into the toolbar with sizes, so these are plain buttons on the system glass of the toolbar.
struct SectionTabs: View {
    @Binding var selection: AppSection
    let sizes: [AppSection: Int64]
    /// Sizes go first when the window is narrow.
    let showsSizes: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppSection.allCases) { section in
                Button {
                    selection = section
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: section.symbol)
                            .foregroundStyle(
                                section == selection ? AnyShapeStyle(Color(.symbolTint)) : AnyShapeStyle(.secondary)
                            )
                        Text(section.title)
                        if showsSizes, let size = sizes[section], size > 0 {
                            Text(size.sizeText).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background {
                        if section == selection { RoundedRectangle(cornerRadius: 8).fill(.quaternary) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityAddTraits(section == selection ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Sections"))
    }
}

/// The name of the section with its own controls on the right.
struct SectionHeader<Controls: View>: View {
    let section: AppSection
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 10) {
            Text(section.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            controls
        }
        .buttonBorderShape(.roundedRectangle(radius: 7))
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}
