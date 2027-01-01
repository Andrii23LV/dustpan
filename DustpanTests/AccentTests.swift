import AppKit
import SwiftUI
import Testing

@testable import Dustpan

/// The contrast of WCAG, from 1 to 21.
func contrast(_ first: NSColor, _ second: NSColor) throws -> Double {
    func luminance(_ color: NSColor) throws -> Double {
        let rgb = try #require(color.usingColorSpace(.sRGB))
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
    let pair = try [luminance(first), luminance(second)].sorted()
    return (pair[1] + 0.05) / (pair[0] + 0.05)
}

@MainActor struct AccentTests {
    @Test(arguments: [
        NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]) func `A11Y-005 text in every color of the app is readable`(_ name: NSAppearance.Name) throws {
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            do {
                let window = try #require(NSColor.windowBackgroundColor.usingColorSpace(.sRGB))
                let tint = try #require(NSColor(resource: .selectionTint).usingColorSpace(.sRGB))
                let selected = try #require(
                    window.blended(withFraction: tint.alphaComponent, of: tint.withAlphaComponent(1))
                )
                let pairs: [(String, NSColor, NSColor)] = [
                    ("text on the main button", NSColor(resource: .onAccent), NSColor(resource: .accent)),
                    ("link", NSColor(resource: .accentText), window),
                    ("quiet text", NSColor(resource: .secondaryText), window),
                    ("quiet text in the selected row", NSColor(resource: .secondaryText), selected),
                    ("text on the red button", .white, NSColor(resource: .destructive)),
                    ("red text", NSColor(resource: .destructiveText), window),
                    ("selected segment", .white, NSColor(resource: .neutralFill)),
                    ("mark of the yellow triangle", NSColor(resource: .onAccent), .systemYellow),
                ]
                for (what, text, background) in pairs {
                    #expect(try contrast(text, background) >= 4.5, "\(what)")
                }
            } catch { Issue.record(error) }
        }
    }

    /// The accent colors of System Settings.
    @Test(arguments: [
        NSColor.systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange, .systemYellow, .systemGreen,
        .systemGray,
    ]) func `text on the accent color of the user is black or white, whichever is readable`(_ accent: NSColor) throws {
        let isLight = Accent.isLight(Color(nsColor: accent).resolve(in: EnvironmentValues()))
        #expect(try contrast(isLight ? NSColor(resource: .onAccent) : .white, accent) >= 3.5)
    }

    @Test func `Return still presses the main button`() async throws {
        var presses = 0
        let view = NSHostingView(
            rootView: Button("Save") { presses += 1 }.mainButton().keyboardShortcut(.defaultAction)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
        #expect(window.performKeyEquivalent(with: event))
        #expect(presses == 1)
    }

    /// The mark is drawn over the system checkbox, so it has to be where that one is.
    @Test(arguments: ["Short", "com.company.product.helper.with.a.long.name.savedState"])
    func `the mark covers the system checkbox also when the label takes two lines`(_ name: String) throws {
        func box(isActive: Bool, _ isPart: (NSColor) -> Bool) throws -> CGRect {
            let view = NSHostingView(
                rootView: Toggle(isOn: .constant(true)) { Text(name).foregroundStyle(.clear) }
                    .toggleStyle(.check).environment(\.appearsActive, isActive)
                    .frame(width: 200, alignment: .leading).padding(10).background(.white)
            )
            view.appearance = NSAppearance(named: .aqua)
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / view.bounds.width
            var found = CGRect.null
            for x in 0..<image.pixelsWide {
                for y in 0..<image.pixelsHigh {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), isPart(color) else { continue }
                    found = found.union(
                        CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale, width: 1 / scale, height: 1 / scale)
                    )
                }
            }
            return found
        }
        let system = try box(isActive: false) { $0.brightnessComponent < 0.97 }
        let mark = try box(isActive: true) { $0.saturationComponent > 0.5 }
        #expect(abs(system.midX - mark.midX) <= 1 && abs(system.midY - mark.midY) <= 1, "\(system) \(mark)")
        #expect(abs(system.width - mark.width) <= 1.5 && abs(system.height - mark.height) <= 1.5, "\(system) \(mark)")
    }
}
