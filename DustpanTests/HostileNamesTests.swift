import AppKit
import DustpanExecution
import DustpanModel
import DustpanSystem
import Foundation
import Testing

@testable import Dustpan

/// Turns "exe.pdf" around on the screen and starts a new line.
private nonisolated let bad = "a\u{202E}fdp.\nexe"
private nonisolated let good = "a\\u{202e}fdp.\\u{a}exe"

@Suite struct HostileNamesTests {
    private func item(_ reason: Reason, kind: ItemKind = .file) -> Item {
        let identity = FileIdentity(volumeID: 0, fileID: 1, size: 1, modifiedAt: .now)
        return Item(
            kind: kind,
            path: "/h/\(bad)/\(bad)",
            size: 1,
            guaranteedSize: 1,
            identity: identity,
            reason: reason
        )
    }

    @Test func `SAFE-023 names and places are shown with their hidden characters`() {
        let path = "/h/\(bad)/\(bad)"
        #expect(path.shortened(home: "/h") == "~/\(good)/\(good)")
        #expect(path.placeText(home: "/h") == "\(good) / \(good)")
        #expect(path.placeText(home: "/other") == "/h/\(good)/\(good)")
        #expect(path.folderText(home: "/h") == good)
        let leftover = Reason.leftover(bundleID: "a", app: path + ".app")
        #expect(Finding(name: bad, items: [item(leftover)]).title == "\(good) / \(good)")
    }

    @Test(arguments: [
        Reason.duplicate(of: "/h/" + bad), .installer(app: bad, isCertain: false), .sorted(rule: bad),
        .leftover(bundleID: "a", app: "/h/\(bad).app"),
    ])
    func `SAFE-023 a reason shows hidden characters`(reason: Reason) {
        #expect(String(localized: reason.text).contains("a\\u{202e}fdp."))
        #expect(String(localized: reason.text).escaped == String(localized: reason.text))
    }

    @Test func `SAFE-023 messages of programs keep their lines but hide nothing`() {
        for problem in [Problem.git("one\n\u{202E}two\u{1B}[2J"), .docker("one\n\u{202E}two\u{1B}[2J")] {
            #expect(String(localized: problem.text).hasSuffix("one\n\\u{202e}two\\u{1b}[2J"))
        }
        #expect(String(localized: Blocker.inUse(by: bad).text).contains(good))
    }

    @Test func `SAFE-023 names from Docker show hidden characters`() {
        let volume = DockerItem(kind: .volume, id: "a", name: bad)
        #expect(volume.title == good)
        var image = DockerItem(kind: .image, id: "a", name: "a")
        image.tags = [bad, "b"]
        #expect(image.details(separator: "\n").hasPrefix(good + "\nb"))
    }

    /// A local value may be escaped already, so only properties count. Every other text goes through the helpers above.
    @Test func `SAFE-023 no view shows a raw name or path`() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Dustpan")
        let view = /\b(Text|tip|help|accessibilityLabel|accessibilityValue|Label|Button|Toggle)\(.*/
        let raw =
            /[a-zA-Z\]]\.(name|path|originalPath|sourcePath|resultPath|folder)\b(?!\.|\()|\bfiles\.formatted/
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if let text = line.firstMatch(of: view), text.output.0.contains(raw) {
                    Issue.record("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }

    @Test func `PRV-SAFE-010 Quick Look gets the checked file and not its place`() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "dustpan-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        let path = folder + "/a.txt"
        try Data("checked".utf8).write(to: URL(filePath: path))
        let identity = try FileStatus(path: path).identity
        let shown = try #require(QuickLookView.file(path, identity))
        #expect(rename(path, folder + "/old.txt") == 0)
        try Data("other".utf8).write(to: URL(filePath: path))
        #expect(try String(contentsOfFile: #require(shown.path), encoding: .utf8) == "checked")
        #expect(QuickLookView.file(path, identity) == nil, "Another file is there now")
        #expect(QuickLookView.file(folder + "/none.txt", identity) == nil)
    }

    /// Only its name says how the file may be shown (PRV-SAFE-007).
    @Test func `PRV-SAFE-007 PRV-SAFE-010 a file renamed into a web page is not shown`() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "dustpan-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        try Data("<p>".utf8).write(to: URL(filePath: folder + "/a.png"))
        let identity = try FileStatus(path: folder + "/a.png").identity
        #expect(QuickLookView.file(folder + "/a.png", identity) != nil)
        let file = QuickLookView.file(folder + "/a.png", identity) {
            #expect(rename(folder + "/a.png", folder + "/a.html") == 0)
        }
        #expect(file == nil)
    }
}
