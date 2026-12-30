import Darwin
import DustpanModel
import DustpanSystem
import Foundation
import Testing

@testable import DustpanExecution

/// A temporary home folder with its own Trash. The real home folder and Trash are never touched.
final class Fixture: Sendable {
    let root: String
    var home: String { root + "/home" }
    var trash: String { home + "/.Trash" }
    var database: String { root + "/history.sqlite" }

    init() throws {
        let url = URL.temporaryDirectory.appending(path: "dustpan-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        root = try #require(ResolvedPath.resolve(url.path))
        try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    func item(_ path: String, text: String = "text") throws -> Item {
        let file = home + "/" + path
        let parent = (file as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: false, encoding: .utf8)
        return try Self.describe(file)
    }

    static func describe(_ path: String, kind: ItemKind = .file) throws -> Item {
        Item(
            kind: kind,
            path: path,
            size: 10,
            guaranteedSize: 8,
            identity: try FileStatus(path: path).identity,
            reason: .notOpened(days: 100)
        )
    }

    func executor(
        _ mutator: any Mutator,
        exclusions: [String] = [],
        isStillValid: @escaping @Sendable (Item) async -> Bool = { _ in true }
    ) throws -> Executor {
        try Self.executor(root: root, mutator, exclusions: exclusions, isStillValid: isStillValid)
    }

    func executor() throws -> Executor { try executor(FolderTrash(trash)) }

    static func executor(
        root: String,
        _ mutator: any Mutator,
        exclusions: [String] = [],
        isStillValid: @escaping @Sendable (Item) async -> Bool = { _ in true }
    ) throws -> Executor {
        let home = root + "/home"
        let configuration = Executor.Configuration(
            home: home,
            trashFolders: [home + "/.Trash"],
            database: root + "/history.sqlite",
            isDryRun: mutator is DryRunMutator,
            places: { .current(home: home, exclusions: exclusions) },
            isStillValid: isStillValid
        )
        return try Executor(configuration, mutator: mutator)
    }

    func text(_ path: String) -> String? { try? String(contentsOfFile: home + "/" + path, encoding: .utf8) }
    var trashed: [String] { (try? FileManager.default.contentsOfDirectory(atPath: trash).sorted()) ?? [] }
}

/// Moves into a folder of the fixture instead of the real Trash. `before` and `after` stand for trouble in between.
struct FolderTrash: Mutator {
    var trashFolder: String
    var before: @Sendable (String) throws -> Void = { _ in }
    var after: @Sendable (String) throws -> Void = { _ in }

    init(
        _ trashFolder: String,
        before: @escaping @Sendable (String) throws -> Void = { _ in },
        after: @escaping @Sendable (String) throws -> Void = { _ in }
    ) {
        self.trashFolder = trashFolder
        self.before = before
        self.after = after
    }

    func trash(_ path: String) throws -> String? {
        let target = trashFolder + "/" + UUID().uuidString.prefix(4) + "-" + (path as NSString).lastPathComponent
        try move(path, to: target)
        return target
    }

    func move(_ source: String, to destination: String) throws {
        try before(source)
        try LiveMutator().move(source, to: destination)
        try after(destination)
    }

    func createFolder(_ path: String) throws { try LiveMutator().createFolder(path) }
}
