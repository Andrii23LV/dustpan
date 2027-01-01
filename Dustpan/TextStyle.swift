import SwiftUI

/// A color of the app that turns white in a row selected with the keyboard: its background is the accent color.
struct TextStyle: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.backgroundProminence == .increased ? .white : color
    }
}

extension ShapeStyle where Self == TextStyle {
    static var blocked: TextStyle { TextStyle(color: Color(.blockedReason)) }
    static var symbol: TextStyle { TextStyle(color: Color(.symbolTint)) }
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
