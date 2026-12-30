import Foundation
import Testing

/// Calls that change the disk. They may appear only in DustpanExecution.
private let destructive = [
    "trashItem", "moveItem", "copyItem", "removeItem", "replaceItem", "recycle(", "unlink", "rmdir", "rename(",
    "renamex_np", "renameat", "removefile", "truncate(", "Process()", "posix_spawn", "execv",
]

@Test("SAFE-001 only DustpanExecution changes the disk")
func destructiveCallsStayInExecution() throws {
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
            where destructive.contains(where: line.contains) {
                Issue.record("\(file.lastPathComponent): \(line)")
            }
        }
    }
    #expect(checked >= 5, "The sources were not found")
}
