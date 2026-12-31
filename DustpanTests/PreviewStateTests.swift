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

    @Test func `PRV-SAFE-004 PRV-040 a secret stays hidden under the name the Trash gave it`() async throws {
        let item = try item("7 14.20.33", "API_KEY=hidden-value")
        defer { remove(item) }
        let state = PreviewState(Finding(name: ".env", items: [item]), names: [".env"])
        await state.load(scale: 2)
        #expect(state.content == .secret(variables: ["API_KEY"]))
    }

    @Test func `PRV-032 only the large view lists an archive`() async throws {
        let item = try item("a.zip", "")
        defer { remove(item) }
        let small = PreviewState(item)
        await small.load(scale: 2)
        #expect(small.content == .archive)
        let large = PreviewState(item, isLarge: true)
        await large.load(scale: 2)
        #expect(large.content == .entries(ArchiveContents(entries: [])))
    }

    /// The button that started the download is gone as soon as the content says "archive", and the work with it.
    @Test func `PRV-032 PRV-SAFE-003 an archive that came back keeps its view until the list is ready`() async throws {
        let item = try item("a.zip", "")
        defer { remove(item) }
        let state = PreviewState(item, isLarge: true)
        try FileManager.default.moveItem(atPath: item.path, toPath: item.path + ".away")
        await state.load(scale: 2)
        #expect(state.content == .unavailable(.missing))
        try FileManager.default.moveItem(atPath: item.path + ".away", toPath: item.path)
        var seen: [PreviewContent?] = []
        let loading = Task { await state.load(scale: 2) }
        while state.content != .entries(ArchiveContents(entries: [])), seen.count < 5_000 {
            seen.append(state.content)
            try await Task.sleep(for: .milliseconds(1))
        }
        await loading.value
        #expect(seen.allSatisfy { $0 == .unavailable(.missing) })
        #expect(state.content == .entries(ArchiveContents(entries: [])))
    }

    @Test func `PRV-SAFE-009 a broken picture is called damaged`() async throws {
        let item = try item("a.png", "not a picture")
        defer { remove(item) }
        let state = PreviewState(item)
        await state.load(scale: 2)
        // The system may still show it, for example after a password.
        #expect(state.isBroken && state.content == .quickLook)
    }

    @Test func `PRV-SAFE-010 a file that goes away while it is shown is called missing`() async throws {
        let item = try item("a.txt", "text")
        defer { remove(item) }
        let state = PreviewState(item)
        await state.load(scale: 2)
        #expect(state.content == .text("text", isCut: false, isWeb: false))
        let watch = Task { await state.watch(scale: 2) }
        defer { watch.cancel() }
        try FileManager.default.removeItem(atPath: item.path)
        for _ in 0..<50 where state.content != .unavailable(.missing) { try await Task.sleep(for: .milliseconds(100)) }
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
        #expect("a\u{2028}b\u{2029}".escaped == "a\\u{2028}b\\u{2029}")
        #expect("Звіт 2026 👩‍💻.pdf".escaped == "Звіт 2026 👩‍💻.pdf")
    }
}
