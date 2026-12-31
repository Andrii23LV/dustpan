import AppKit
import DustpanModel
import DustpanPreview
import DustpanSystem
import Foundation
import Testing

@testable import Dustpan

@Suite struct PreviewStateTests {
    private func item(_ name: String, _ content: String) throws -> Item {
        let folder = FileManager.default.temporaryDirectory.appending(path: "dustpan-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let path = folder.path + "/" + name
        try Data(content.utf8).write(to: URL(filePath: path))
        return Item(
            kind: .file,
            path: path,
            size: 1,
            guaranteedSize: 1,
            identity: try FileStatus(path: path).identity,
            reason: .notOpened(days: 100)
        )
    }

    private func remove(_ item: Item) {
        try? FileManager.default.removeItem(atPath: (item.path as NSString).deletingLastPathComponent)
    }

    @Test func `PRV-SAFE-004 PRV-SAFE-005 a secret is shown only after the user agrees`() async throws {
        let item = try item(".env", "API_KEY=hidden-value")
        defer { remove(item) }
        let state = PreviewState(item)
        await state.load(scale: 2)
        #expect(state.content == .secret(variables: ["API_KEY"]) && state.picture == nil)
        await state.load(scale: 2, isRevealed: true)
        #expect(state.content == .text("API_KEY=hidden-value", isCut: false, isWeb: false))
        // Another look at the same file asks again.
        let next = PreviewState(item)
        await next.load(scale: 2)
        #expect(next.content == .secret(variables: ["API_KEY"]))
    }

    @Test func `PRV-SAFE-009 a broken picture is called damaged, and a missing file missing`() async throws {
        let item = try item("a.png", "not a picture")
        defer { remove(item) }
        let state = PreviewState(item)
        await state.load(scale: 2)
        #expect(state.content == .unavailable(.damaged))
        try FileManager.default.removeItem(atPath: item.path)
        await state.load(scale: 2)
        #expect(state.content == .unavailable(.missing))
    }

    @Test func `PRV-010 keys of the preview window`() {
        // Arrows always come with these two flags.
        let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
        #expect(PreviewKey(code: 49, modifiers: []) == .close)
        #expect(PreviewKey(code: 53, modifiers: []) == .close)
        #expect(PreviewKey(code: 126, modifiers: arrow) == .up)
        #expect(PreviewKey(code: 125, modifiers: arrow) == .down)
        #expect(PreviewKey(code: 125, modifiers: arrow.union(.command)) == nil)
        #expect(PreviewKey(code: 8, modifiers: []) == nil)
    }

    @Test func `PRV-SAFE-009 a name cannot hide its characters`() {
        #expect("report\u{202E}fdp.exe".escaped == "report\\u{202e}fdp.exe")
        #expect("a\nb".escaped == "a\\u{a}b")
        #expect("Звіт 2026 👩‍💻.pdf".escaped == "Звіт 2026 👩‍💻.pdf")
    }
}
