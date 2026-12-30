import Foundation
import Testing

/// Calls that change the disk. They may appear only in DustpanExecution.
private let destructive = [
    "trashItem", "moveItem", "copyItem", "removeItem", "replaceItem", "recycle(", "unlink", "rmdir", "rename(",
    "renamex_np", "renameat", "removefile", "truncate(", "Process()", "posix_spawn", "execv",
    // git and docker
    "\"remove\"", "\"rm\"", "\"prune\"", "\"add\"", "\"checkout\"", "\"reset\"", "\"clean\"", "--force",
]

@Test
func `SAFE-001 only DustpanExecution changes the disk`() throws {
    // <root>/Packages/DustpanCore/Tests/ArchitectureTests/<this file>
    let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    var checked = 0
    for folder in ["Dustpan", "Packages/DustpanCore/Sources"] {
        let files = try #require(
            FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
        )
        for case let file as URL in files
        where file.pathExtension == "swift" && !file.path.contains("/DustpanExecution/") {
            checked += 1
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            where destructive.contains(where: line.contains)
                // The one place that starts programs. What it may start is checked by the words above.
                && !(file.lastPathComponent == "Command.swift" && line.contains("= Process()"))
            {
                Issue.record("\(file.lastPathComponent): \(line)")
            }
        }
    }
    #expect(checked >= 5, "The sources were not found")
}
