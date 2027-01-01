import SwiftUI

/// A color of the app. Symbols take the color of their section.
struct TextStyle: ShapeStyle {
    let color: Color
    var isSectionTint = false

    func resolve(in environment: EnvironmentValues) -> Color {
        isSectionTint ? environment.sectionTint ?? color : color
    }
}

/// Written out: `resolve` is not on the main actor, and what `@Entry` makes would be.
private nonisolated struct SectionTint: EnvironmentKey {
    static let defaultValue: Color? = nil
}

nonisolated extension EnvironmentValues {
    /// The color of the symbols in the section on the screen.
    var sectionTint: Color? {
        get { self[SectionTint.self] }
        set { self[SectionTint.self] = newValue }
    }
}

extension ShapeStyle where Self == TextStyle {
    static var symbol: TextStyle { TextStyle(color: Accent.text, isSectionTint: true) }
    /// The system one has a contrast of only 3.8:1 on the light background (A11Y-005).
    static var quiet: TextStyle { TextStyle(color: Color(.secondaryText)) }
}

/// The only three movements of the app.
extension Animation {
    /// Under the pointer, and from section to section.
    static let quick = easeOut(duration: 0.15)
    /// Rows and the highlight of the tabs, with a little spring.
    static let standard = snappy(duration: 0.3)
    /// Bars and the entrance of the overview.
    static let slow = smooth(duration: 0.5)
}

extension View {
    /// The list of what is about to happen, in a sheet.
    func sheetList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(.quinary)
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
    }
}
