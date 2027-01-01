import SwiftUI

/// The color of the app, or the one chosen for all apps in System Settings.
enum Accent {
    /// The key is missing while the setting is "Multicolor": then every app has its own color.
    private static var isChosenByUser: Bool { UserDefaults.standard.object(forKey: "AppleAccentColor") != nil }

    /// For links and the symbol of the selected tab. The accent itself is too light for thin lines.
    static var text: Color {
        isChosenByUser ? .accentColor.mix(with: .primary, by: 0.5) : Color(.accentText)
    }

    static var selection: Color { isChosenByUser ? .accentColor.opacity(0.18) : Color(.selectionTint) }

    /// White on the orange would have a contrast of 2.4:1.
    nonisolated static func isLight(_ color: Color.Resolved) -> Bool {
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        // Here black and white are equally readable.
        return luminance > 0.19
    }
}

/// Text and symbols on the accent color.
struct OnAccent: ShapeStyle {
    let dark: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        Accent.isLight(Color.accentColor.resolve(in: environment)) ? dark : .white
    }
}

extension ShapeStyle where Self == OnAccent {
    static var onAccent: OnAccent { OnAccent(dark: Color(.onAccent)) }
}

/// The system button for the one main action. The system itself would write on it in white.
struct MainButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) { Title(label: configuration.label) }
            .buttonStyle(.borderedProminent)
    }

    private struct Title: View {
        let label: Configuration.Label
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.appearsActive) private var appearsActive

        var body: some View {
            // The button is gray when it is off or the window is in the back.
            if isEnabled, appearsActive { label.foregroundStyle(.onAccent) } else { label }
        }
    }
}

extension View {
    func mainButton() -> some View { buttonStyle(MainButtonStyle()) }

    /// What can't be undone.
    func destructiveButton() -> some View { buttonStyle(.borderedProminent).tint(Color(.destructive)) }

    /// The selected part is gray, not in the accent color: it is not an action.
    func neutralSegments() -> some View { pickerStyle(.segmented).tint(Color(.neutralFill)) }
}

/// The state is always also said in the text next to it.
struct StatusIcon: View {
    enum Status { case warning, success }
    let status: Status

    var body: some View {
        switch status {
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.palette).foregroundStyle(Color(.onAccent), .yellow)
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette).foregroundStyle(.onAccent, Color.accentColor)
        }
    }
}

extension Label where Title == Text, Icon == StatusIcon {
    /// Why something is blocked or has failed.
    init(warning text: Text) {
        self.init {
            text
        } icon: {
            StatusIcon(status: .warning)
        }
    }
}

/// The system checkbox with a mark that is readable on a light accent color.
struct CheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.checkbox).overlay(alignment: .topLeading) {
            if configuration.isOn { Mark() }
        }
    }

    private struct Mark: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.appearsActive) private var appearsActive

        var body: some View {
            if isEnabled, appearsActive {
                RoundedRectangle(cornerRadius: 4.5).fill(Color.accentColor).frame(width: 16, height: 16)
                    .overlay {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.onAccent)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension ToggleStyle where Self == CheckboxStyle {
    static var check: CheckboxStyle { CheckboxStyle() }
}

/// Behind the selected row instead of the highlight of the system, which is the full accent color with white text.
struct SelectedRow: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8).fill(Accent.selection).padding(.horizontal, 10).background(NoHighlight())
    }

    /// SwiftUI has no way to turn the highlight off.
    private struct NoHighlight: NSViewRepresentable {
        final class Probe: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                var view = superview
                while let current = view, !(current is NSTableView) { view = current.superview }
                (view as? NSTableView)?.selectionHighlightStyle = .none
            }
        }

        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) { view.viewDidMoveToWindow() }
    }
}
