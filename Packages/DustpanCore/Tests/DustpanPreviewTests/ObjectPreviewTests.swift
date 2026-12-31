import DustpanModel
import Foundation
import Testing

@testable import DustpanPreview
@testable import DustpanSystem

// MARK: Archives

/// - Parameter arguments: of `bsdtar`, after the name of the new archive.
private func archive(_ name: String, in folder: Folder, _ arguments: String...) throws -> FilePreview {
    let path = folder.path + "/" + name
    _ = try Command("/usr/bin/bsdtar", environment: ["LC_ALL": "en_US.UTF-8"])
        .run(["-c", "-f", path, "-C", folder.path + "/source"] + arguments)
    return FilePreview(path: path, identity: try FileStatus(path: path).identity)
}

private func source(in folder: Folder, _ files: [String: Int]) throws {
    for (name, size) in files {
        let url = URL(filePath: folder.path + "/source/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: url)
    }
}

/// Every name in the folder with its date, to see that nothing was added.
private func listing(_ path: String) throws -> [String: Date] {
    var result: [String: Date] = [:]
    for case let name as String in try #require(FileManager.default.enumerator(atPath: path)) {
        result[name] = try FileStatus(path: path + "/" + name).identity.modifiedAt
    }
    return result
}

@Test(arguments: ["a.zip", "a.tar", "a.tgz", "a.tar.gz", "a.tar.bz2", "a.tar.xz", "a.7z"])
func `PRV-032 archive shows the names and sizes`(name: String) async throws {
    let folder = try Folder()
    try source(in: folder, ["Звіт за рік.txt": 3, "папка/new\nline.bin": 70_000, "@list": 1])
    let file = try archive(name, in: folder, "-a", "Звіт за рік.txt", "папка", "./@list")
    #expect(await file.preview(isRevealed: false) == .archive, "The details do not wait for the list")
    let before = try listing(folder.path)
    guard case .entries(let contents) = await file.entries() else {
        Issue.record("No list")
        return
    }
    #expect(contents.isComplete && !contents.isCut)
    let files = contents.entries.filter { !$0.isFolder }.map { "\($0.path) \($0.size ?? -1)" }
    #expect(Set(files) == ["Звіт за рік.txt 3", "папка/new\\nline.bin 70000", "./@list 1"])
    #expect(contents.entries.filter(\.isFolder).map(\.path) == ["папка/"])
    #expect(try listing(folder.path) == before, "PRV-SAFE-008: nothing was unpacked")
}

@Test func `PRV-032 archive with a password still has its names`() async throws {
    let folder = try Folder()
    try source(in: folder, ["a.txt": 5])
    let file = try archive(
        "a.zip",
        in: folder,
        "--format",
        "zip",
        "--options",
        "zip:encryption=aes256",
        "--passphrase",
        "x",
        "a.txt"
    )
    #expect(
        await file.entries() == .entries(ArchiveContents(entries: [.init(path: "a.txt", isFolder: false, size: 5)]))
    )
}

@Test func `PRV-SAFE-009 long list is cut and the program does not go on`() async throws {
    let folder = try Folder()
    let name = "folder/" + String(repeating: "n", count: 60)
    try source(in: folder, [name: 0])
    let one = try archive("one.tar", in: folder, "--format", "ustar", name)
    // An empty file is one block of the archive. Here 60 000 of them: the list is several megabytes long.
    let block = try Data(contentsOf: URL(filePath: one.path)).prefix(512)
    var blocks = Data(capacity: 60_000 * 512)
    for _ in 0..<60_000 { blocks += block }
    let file = try folder.file("a.tar", blocks)
    let start = ContinuousClock.now
    guard case .entries(let contents) = await file.entries() else {
        Issue.record("No list")
        return
    }
    #expect(contents.entries.count == 1000 && contents.isCut && contents.isComplete)
    #expect(start.duration(to: .now) < .seconds(5))
}

@Test func `PRV-SAFE-009 damaged, empty and endless archives`() async throws {
    let folder = try Folder()
    for name in ["a.zip", "a.7z", "a.tgz", "a.tar"] {
        #expect(await (try folder.file(name, "junk")).entries() == .unavailable(.damaged), "\(name)")
    }
    // Most often one compressed file, which has no list.
    #expect(await (try folder.file("a.gz", "junk")).entries() == .unavailable(.noPreview))
    #expect(await (try folder.file("empty.zip", "")).entries() == .entries(ArchiveContents(entries: [])))
    // What was read before the damage is shown, and said to be a part.
    try source(in: folder, ["a.bin": 9000, "b.bin": 9000])
    let whole = try archive("whole.tar", in: folder, "a.bin", "b.bin")
    let half = try folder.file("half.tar", Data(contentsOf: URL(filePath: whole.path)).prefix(12_000))
    guard case .entries(let part) = await half.entries() else {
        Issue.record("No list")
        return
    }
    #expect(part.entries.first?.path == "a.bin" && !part.isComplete && !part.isCut)
    // Time is over before the first line.
    let slow = folder.path + "/slow"
    try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: URL(filePath: slow))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow)
    #expect(throws: PreviewContent.Obstacle.tooLarge) {
        try ArchiveContents(of: OpenFile(whole.path), name: "a.tar", command: Command(slow), timeout: 0.3)
    }
}

@Test(arguments: ["anna@example.com\nbob@example.com\n", "id,name\n1,a\n2,b\n", "one line"])
func `PRV-032 one compressed text is not an archive of its lines`(text: String) async throws {
    let folder = try Folder()
    let plain = try folder.file("text", text)
    let gzip = try Command("/usr/bin/gzip").run(["-c", plain.path]).output
    #expect(await (try folder.file("a.csv.gz", gzip)).entries() == .unavailable(.noPreview))
    #expect(await (try folder.file("a.zip", text)).entries() == .unavailable(.damaged))
}

@Test func `PRV-032 no name is lost`() async throws {
    let folder = try Folder()
    let names = ["\u{301}accent.txt", "\u{FE0F}variant.txt", "a\u{2028}b.txt", " space", "-dash"]
    try source(in: folder, Dictionary(uniqueKeysWithValues: names.map { ($0, 1) }))
    let file = try archive("a.tar", in: folder, ".")
    guard case .entries(let contents) = await file.entries() else {
        Issue.record("No list")
        return
    }
    #expect(contents.entries.count == names.count + 1 && contents.isComplete)
}

@Test func `PRV-032 a line that cannot be read is not hidden`() async throws {
    let folder = try Folder()
    let program = folder.path + "/list"
    let line = "-rw-r--r--  0 0      0           3 Jan  1  1970 a.txt"
    try Data("#!/bin/sh\necho '\(line)'\necho 'something else'\n".utf8).write(to: URL(filePath: program))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program)
    let file = try OpenFile(folder.file("a.tar").path)
    let contents = try ArchiveContents(of: file, name: "a.tar", command: Command(program))
    #expect(contents.entries.map(\.path) == ["a.txt"] && !contents.isComplete)
}

@Test func `PRV-SAFE-009 owner in an archive cannot pretend to be a name`() async throws {
    let folder = try Folder()
    try source(in: folder, ["real.txt": 5])
    let file = try archive(
        "a.tar",
        in: folder,
        "--uname",
        "a  0 0 0 99 Jan  1  2020 fake",
        "--gname",
        "x 7",
        "real.txt"
    )
    #expect(
        await file.entries() == .entries(ArchiveContents(entries: [.init(path: "real.txt", isFolder: false, size: 5)]))
    )
}

@Test func `PRV-SAFE-003 PRV-SAFE-010 the list is read only from the file that was checked`() async throws {
    let folder = try Folder()
    try source(in: folder, ["a.txt": 5])
    var file = try archive("a.zip", in: folder, "-a", "a.txt")
    file.isCloudOnly = { _ in true }
    #expect(await file.entries() == .unavailable(.cloudOnly))
    let old = try folder.file("b.zip", "one")
    _ = try folder.file("b.zip", "another")
    #expect(await old.entries() == .unavailable(.changed))
}

// MARK: Worktrees

private struct Repository {
    let folder: Folder
    let git: Git
    /// The worktree, with spaces in its path.
    var path: String { folder.path + "/a worktree" }

    init() throws {
        folder = try Folder()
        git = Git(
            executable: try #require(Git.installed).command.executable,
            environment: [
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
                "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com",
                "GIT_AUTHOR_DATE": "1700000000 +0000", "GIT_COMMITTER_DATE": "1700000000 +0000",
            ]
        )
        _ = try folder.file(".gitignore", "*.log\n.env\nbuild\n")
        try run(folder.path, "init", "-q", "-b", "main")
        try run(folder.path, "add", ".gitignore")
        try run(folder.path, "commit", "-qm", "Перший коміт")
        try run(folder.path, "worktree", "add", "-q", "-b", "feat/one", path)
    }

    func run(_ folder: String, _ arguments: String...) throws {
        _ = try git.command.run(["-C", folder, "-c", "maintenance.auto=false"] + arguments)
    }

    func preview(branch: String? = "feat/one", limit: Int = 100) throws -> WorktreePreview {
        let commit = try #require(try git.commits(of: path, limit: 1).first).id
        var preview = WorktreePreview(
            path: path,
            identity: try FileStatus(path: path).identity,
            worktree: .init(repository: folder.path, branch: branch, commit: commit)
        )
        preview.git = git
        preview.limit = limit
        return preview
    }
}

@Test func `PRV-031 worktree shows its last commits and ignored files`() async throws {
    let repository = try Repository()
    guard case .worktree(let first) = await (try repository.preview()).preview(isRevealed: false) else {
        Issue.record("No contents")
        return
    }
    #expect(first.commits.map(\.subject) == ["Перший коміт"] && first.ignored.isEmpty)
    #expect(first.commits.first?.date == Date(timeIntervalSince1970: 1_700_000_000))
    for number in 1...6 {
        try repository.run(repository.path, "commit", "-q", "--allow-empty", "-m", "Step \(number)\n\nMore")
    }
    for name in ["a b.log", ".env", "журнал.log"] { _ = try repository.folder.file("a worktree/" + name) }
    try FileManager.default.createDirectory(atPath: repository.path + "/build", withIntermediateDirectories: false)
    _ = try repository.folder.file("a worktree/build/x")
    guard case .worktree(let contents) = await (try repository.preview(limit: 3)).preview(isRevealed: false) else {
        Issue.record("No contents")
        return
    }
    #expect(contents.commits.map(\.subject) == (2...6).reversed().map { "Step \($0)" })
    #expect(contents.ignored.map(\.path) == [".env", "a b.log", "build"] && contents.more == 1)
    #expect(contents.ignored.map(\.isFolder) == [false, false, true])
}

@Test func `PRV-031 FR-106 what goes to the Trash is known now, not from the scan, and comes first`() async throws {
    let repository = try Repository()
    let preview = try repository.preview(limit: 1)
    #expect(preview.worktree.ignoredFiles.isEmpty)
    _ = try repository.folder.file(".git/info/exclude", "__pycache__\n")
    try FileManager.default.createDirectory(
        atPath: repository.path + "/__pycache__",
        withIntermediateDirectories: false
    )
    for name in ["__pycache__/data", "z.log"] { _ = try repository.folder.file("a worktree/" + name) }
    guard case .worktree(let contents) = await preview.preview(isRevealed: false) else {
        Issue.record("No contents")
        return
    }
    #expect(contents.ignored == [.init(path: "z.log", isFolder: false, goesToTrash: true)] && contents.more == 1)
}

@Test func `PRV-031 detached worktree, and one that moved since the scan`() async throws {
    let repository = try Repository()
    let old = try repository.preview()
    try repository.run(repository.path, "checkout", "-q", "--detach")
    #expect(await old.preview(isRevealed: false) == .unavailable(.changed), "Another branch, the same commit")
    guard case .worktree = await (try repository.preview(branch: nil)).preview(isRevealed: false) else {
        Issue.record("No contents")
        return
    }
    try repository.run(repository.path, "checkout", "-q", "feat/one")
    try repository.run(repository.path, "commit", "-q", "--allow-empty", "-m", "Next")
    #expect(await old.preview(isRevealed: false) == .unavailable(.changed), "Another commit")
    try FileManager.default.removeItem(atPath: repository.path)
    #expect(await old.preview(isRevealed: false) == .unavailable(.missing))
}

@Test func `PRV-SAFE-001 PRV-SAFE-008 looking at a worktree changes nothing and starts nothing of the repository`()
    async throws
{
    let repository = try Repository()
    let mark = repository.folder.path + "/started"
    let program = try repository.folder.file("program", "#!/bin/sh\ntouch '\(mark)'\nexit 1\n").path
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program)
    // A commit that looks signed: git would ask the program from the settings of the repository about it.
    let commit = """
        tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904
        author t <t@example.com> 1700000000 +0000
        committer t <t@example.com> 1700000000 +0000
        gpgsig -----BEGIN PGP SIGNATURE-----
         x
         -----END PGP SIGNATURE-----

        Signed

        """
    let object = try repository.folder.file("commit", commit).path
    let id = try repository.git.command.run(["-C", repository.path, "hash-object", "-t", "commit", "-w", object]).output
    try repository.run(repository.path, "read-tree", "--empty")
    try repository.run(
        repository.path,
        "update-ref",
        "HEAD",
        String(decoding: id, as: UTF8.self).trimmingCharacters(in: .newlines)
    )
    for (key, value) in [("log.showSignature", "true"), ("gpg.program", program), ("core.fsmonitor", program)] {
        try repository.run(repository.path, "config", key, value)
    }
    let preview = try repository.preview()
    let before = try listing(repository.folder.path)
    guard case .worktree(let contents) = await preview.preview(isRevealed: false) else {
        Issue.record("No contents")
        return
    }
    #expect(contents.commits.map(\.subject) == ["Signed"])
    #expect(try repository.git.lastCommit(in: repository.path)?.subject == "Signed")
    #expect(!FileManager.default.fileExists(atPath: mark))
    #expect(try listing(repository.folder.path) == before)
}

// MARK: Apps

private func app(_ name: String, in folder: Folder, sign arguments: [String]? = nil) throws -> AppPreview {
    let path = folder.path + "/\(name).app"
    try FileManager.default.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
    let info = [
        "CFBundleExecutable": "run", "CFBundleIdentifier": "com.example." + name, "CFBundleShortVersionString": "2.1",
        "CFBundlePackageType": "APPL",
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: URL(filePath: path + "/Contents/Info.plist"))
    try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: path + "/Contents/MacOS/run")
    let codesign = Command("/usr/bin/codesign")
    _ = try codesign.run(["--remove-signature", path + "/Contents/MacOS/run"])
    if let arguments { _ = try codesign.run(arguments + [path]) }
    return AppPreview(path: path, identity: try FileStatus(path: path).identity)
}

@Test func `PRV-033 app shows its version, and no developer without a signature that Apple vouches for`() async throws {
    let folder = try Folder()
    for (name, sign) in [("unsigned", nil), ("adhoc", ["-s", "-"])] {
        guard case .app(let facts) = await (try app(name, in: folder, sign: sign)).preview(isRevealed: false) else {
            Issue.record("No facts")
            return
        }
        #expect(facts.version == "2.1" && facts.developer == .unknown, "\(name)")
        #expect(facts.installedAt.map { abs($0.timeIntervalSinceNow) < 60 } == true)
    }
}

@Test func `PRV-033 a program changed after it was signed has no developer`() async throws {
    let folder = try Folder()
    let path = folder.path + "/Calculator.app"
    // An app that every Mac has, signed by Apple. Only the copy is changed.
    try FileManager.default.copyItem(atPath: "/System/Applications/Calculator.app", toPath: path)
    let preview = AppPreview(path: path, identity: try FileStatus(path: path).identity)
    guard case .app(let facts) = await preview.preview(isRevealed: false) else {
        Issue.record("No facts")
        return
    }
    #expect(facts.developer == .apple && facts.version != nil)
    let program = path + "/Contents/MacOS/Calculator"
    var data = try Data(contentsOf: URL(filePath: program))
    // Somewhere in the code of every architecture.
    for part in 1..<40 { data[data.count / 40 * part] ^= 0xFF }
    try data.write(to: URL(filePath: program))
    guard case .app(let broken) = await preview.preview(isRevealed: false) else {
        Issue.record("No facts")
        return
    }
    #expect(broken.developer == .unknown && broken.version == facts.version)
}

@Test(arguments: [
    ("Developer ID Application: Example Inc. (AB12CD34EF)", AppFacts.Developer.named("Example Inc.")),
    ("Developer ID Application: A: B (Kyiv) (AB12CD34EF)", .named("A: B (Kyiv)")),
    ("Apple Mac OS Application Signing", .appStore), ("Software Signing", .apple), ("Something", .unknown),
])
func `PRV-033 developer is the name from the certificate`(certificate: String, developer: AppFacts.Developer) {
    #expect(AppFacts.Developer(certificate: certificate) == developer)
}

@Test func `PRV-SAFE-010 another app at the same place is not described`() async throws {
    let folder = try Folder()
    let old = try app("a", in: folder)
    try FileManager.default.moveItem(atPath: old.path, toPath: folder.path + "/b.app")
    #expect(await old.preview(isRevealed: false) == .unavailable(.missing))
    _ = try app("a", in: folder)
    #expect(await old.preview(isRevealed: false) == .unavailable(.changed))
}
