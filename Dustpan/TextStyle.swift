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
