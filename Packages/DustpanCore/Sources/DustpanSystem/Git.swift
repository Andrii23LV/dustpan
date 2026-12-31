import DustpanModel
import Foundation

/// Questions to git. Nothing here changes a repository: the commands that do live in DustpanExecution.
package struct Git: Sendable {
    package struct WorktreeRecord: Hashable, Sendable {
        package var path = ""
        package var commit = ""
        package var branch: String?
        package var isLocked = false
        package var isBare = false
    }

    /// The settings of the repository name programs that git would start (SAFE-019).
    package struct OwnPrograms: Error {
        package var settings: [String]
    }

    package var command: Command

    /// For the executor.
    package var uncancellable: Git {
        var git = self
        git.command.isCancellable = false
        return git
    }

    /// `/usr/bin/git` is left out: without developer tools it opens an installation dialog.
    package static let installed: Git? = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git", "/usr/local/bin/git",
    ].first { access($0, X_OK) == 0 }.map { Git(executable: $0) }

    package init(executable: String, environment: [String: String] = [:]) {
        command = Command(
            executable,
            environment: [
                "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
                // Filters such as git-lfs live there. Without them a checkout fails.
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            ].merging(environment) { $1 }
        )
    }

    /// Hooks, fsmonitor and the program that checks signatures belong to the repository, so they are other people's.
    package static func arguments(in folder: String, _ arguments: [String]) -> [String] {
        ["-C", folder, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false"]
            + arguments
    }

    /// Git must not reach the network, not even through a program that `.git/config` names (PERF-008, SAFE-019).
    private static let offline = [
        // In a partial clone git would download what a question needs.
        "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none",
        // Git LFS would ask these before it connects.
        "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_ASKPASS": "/usr/bin/false",
    ]

    /// What `git lfs install --local` writes, now and in older versions.
    private static let standard: Set = [
        "git-lfs clean -- %f", "git-lfs clean %f", "git-lfs smudge -- %f", "git-lfs smudge %f",
        "git-lfs smudge --skip -- %f", "git-lfs smudge --skip %f", "git-lfs filter-process",
        "git-lfs filter-process --skip",
    ]

    /// Hooks can be turned off by name. Without a filter the files would have another content, so there it is all or nothing.
    /// A condition of `includeIf` may be false here and true in a new worktree, so it is not asked what is behind it.
    /// - Parameter isCheckout: git writes files, and a filter that fails must not leave raw content behind.
    /// - Returns: what else has to be in the environment of a command that works in `folder`.
    private func withoutPrograms(_ folder: String, isCheckout: Bool = false) throws -> [String: String] {
        let names =
            #"^(filter\..*\.(clean|smudge|process)|includeif\..*\.path|hook\..*\.command"#
            + #"|lfs\.(standalonetransferagent|extension\..*\.(clean|smudge)|customtransfer\..*\.(path|args)))$"#
        let text = try ask(folder, "config", "--null", "--show-scope", "--get-regexp", names, accepting: [0, 1]).text
        let fields = text.split(separator: "\0", omittingEmptySubsequences: false).dropLast()
        guard fields.count.isMultiple(of: 2) else { throw Command.Failure(status: 0, message: "Unclear git config") }
        var own: [String] = []
        // The value comes last, so an empty one clears the list of helpers.
        var values = [("credential.helper", "")]
        if isCheckout { values.append(("lfs.skipdownloaderrors", "false")) }
        for index in stride(from: 0, to: fields.count, by: 2) {
            let setting = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(setting[0])
            if name.unicodeScalars.contains("\u{FFFD}") {
                // Not text, so the setting that turns the hook off would have another name.
                own.append(name)
            } else if name.hasPrefix("hook.") {
                values.append((String(name.dropLast("command".count)) + "enabled", "false"))
            } else if !["system", "global"].contains(fields[index]),
                setting.count == 1 || !Self.standard.contains(String(setting[1])) || !name.hasPrefix("filter.lfs.")
            {
                own.append(name)
            } else if isCheckout, name.hasSuffix(".smudge") || name == "filter.lfs.process" {
                values.append((name[..<name.lastIndex(of: ".")!] + ".required", "true"))
            }
        }
        guard own.isEmpty else { throw OwnPrograms(settings: own) }
        // Not "-c": a name may contain "=".
        var environment = Self.offline.merging(["GIT_CONFIG_COUNT": String(values.count)]) { $1 }
        for (index, value) in values.enumerated() {
            environment["GIT_CONFIG_KEY_\(index)"] = value.0
            environment["GIT_CONFIG_VALUE_\(index)"] = value.1
        }
        return environment
    }

    /// Whether `run` would refuse to work in the repository.
    package func checkPrograms(of repository: String) throws { _ = try withoutPrograms(repository) }

    /// Programs of this Mac may be asked, for example the agent that keeps the key of a filter.
    /// The last rule is for names of servers: the system looks them up through a socket too.
    private static let sandbox = """
        (version 1)(allow default)(deny network*)(allow network* (local unix-socket) (remote unix-socket))\
        (deny network* (remote unix-socket (path-literal "/private/var/run/mDNSResponder")))
        """

    /// For the commands of the executor, which may start filters. The system keeps them and everything they start offline.
    /// - Parameter worktree: the one the command removes; `nil` when it makes a new one.
    package func run(
        in repository: String,
        worktree: String? = nil,
        _ arguments: [String],
        timeout: TimeInterval
    ) throws {
        var command = command
        if let worktree { _ = try withoutPrograms(worktree) }
        command.environment.merge(try withoutPrograms(repository, isCheckout: worktree == nil)) { $1 }
        let git = command.executable
        command.executable = "/usr/bin/sandbox-exec"
        _ = try command.run(
            ["-p", Self.sandbox, git] + Self.arguments(in: repository, arguments),
            timeout: timeout
        )
    }

    private func ask(_ folder: String, _ arguments: String..., accepting: Set<Int32> = [0]) throws -> (
        text: String, status: Int32
    ) {
        try ask(folder, arguments, accepting: accepting)
    }

    private func ask(_ folder: String, _ arguments: [String], accepting: Set<Int32>) throws -> (
        text: String, status: Int32
    ) {
        try ask(folder, arguments, environment: Self.offline, accepting: accepting)
    }

    private func ask(
        _ folder: String,
        _ arguments: [String],
        environment: [String: String],
        accepting: Set<Int32> = [0]
    ) throws -> (text: String, status: Int32) {
        var command = command
        command.environment.merge(environment) { $1 }
        let result = try command.run(Self.arguments(in: folder, arguments), accepting: accepting)
        return (String(decoding: result.output, as: UTF8.self), result.status)
    }

    private func line(_ text: String) -> String { text.trimmingCharacters(in: .newlines) }
    private func parts(_ text: String) -> [String] { text.split(separator: "\0").map(String.init) }

    /// The first record is the main worktree.
    package func worktrees(of repository: String) throws -> [WorktreeRecord] {
        var records: [WorktreeRecord] = []
        let text = try ask(repository, "worktree", "list", "--porcelain", "-z").text
        for field in text.split(separator: "\0", omittingEmptySubsequences: true) {
            let pair = field.split(separator: " ", maxSplits: 1).map(String.init)
            let value = pair.count > 1 ? pair[1] : ""
            if pair[0] == "worktree", value.hasPrefix("/") {
                records.append(WorktreeRecord(path: value))
                continue
            }
            guard !records.isEmpty, pair[0] != "HEAD" || Self.isCommit(value) else {
                throw Command.Failure(status: 0, message: "Unclear list of worktrees")
            }
            let last = records.count - 1
            switch pair[0] {
            case "HEAD": records[last].commit = value
            case "branch": records[last].branch = value.replacing("refs/heads/", with: "", maxReplacements: 1)
            case "locked": records[last].isLocked = true
            case "bare": records[last].isBare = true
            default: break
            }
        }
        return records
    }

    private static func isCommit(_ text: String) -> Bool { text.wholeMatch(of: /[0-9a-f]{40}([0-9a-f]{24})?/) != nil }

    /// Changed and untracked files, and the ignored ones. A folder ends with a slash.
    /// Git reads the files through the filters of the repository, so this question comes with a check (SAFE-019).
    package func status(of worktree: String) throws -> (changed: Int, ignored: [String]) {
        let text = try ask(
            worktree,
            [
                "status", "--porcelain", "-z", "--untracked-files=normal", "--ignored=traditional", "--no-renames",
                // Otherwise a second git would run inside, with the settings of the submodule.
                "--ignore-submodules=dirty",
            ],
            environment: withoutPrograms(worktree)
        ).text
        var changed = 0
        var ignored: [String] = []
        for entry in parts(text) {
            if entry.hasPrefix("!! ") { ignored.append(String(entry.dropFirst(3))) } else { changed += 1 }
        }
        return (changed, ignored)
    }

    /// Existing files whose changes git was told not to look at. Git would delete them without a word.
    package func hiddenFiles(of worktree: String) throws -> Int {
        try parts(ask(worktree, "ls-files", "-v", "-z").text).count { entry in
            guard let mark = entry.first, mark == "S" || mark.isLowercase else { return false }
            return (try? FileStatus(path: worktree + "/" + entry.dropFirst(2))) != nil
        }
    }

    /// `nil` without a remote.
    package func unpushedCommits(of worktree: String) throws -> Int? {
        guard try !line(ask(worktree, "remote").text).isEmpty else { return nil }
        let count = Int(line(try ask(worktree, "rev-list", "--count", "HEAD", "--not", "--remotes").text))
        guard let count else { throw Command.Failure(status: 0, message: "Unclear number of commits") }
        return count
    }

    /// The private folder of this worktree inside the repository.
    package func gitFolder(of worktree: String) throws -> String {
        line(try ask(worktree, "rev-parse", "--absolute-git-dir").text)
    }

    /// The folder every worktree of the repository shares.
    package func commonFolder(of worktree: String) throws -> String {
        line(try ask(worktree, "rev-parse", "--path-format=absolute", "--git-common-dir").text)
    }

    /// Whether any folder from here up has `.git`, readable for git or not.
    package static func isInRepository(_ folder: String) -> Bool {
        var folder = folder
        while folder.count > 1 {
            if (try? FileStatus(path: folder + "/.git")) != nil { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    /// The top folder of the repository or worktree that contains `folder`, `nil` outside of git.
    /// Throws when there is a repository that git cannot open: then nothing is known about its files.
    package func topFolder(of folder: String) throws -> String? {
        let answer = try ask(folder, "rev-parse", "--show-toplevel", accepting: [0, 128])
        if answer.status == 0 { return line(answer.text) }
        guard !Self.isInRepository(folder) else {
            throw Command.Failure(status: answer.status, message: "git can't open the repository of \(folder)")
        }
        return nil
    }

    /// - Parameter path: relative to `folder`; `nil` for the whole history.
    package func lastCommit(in folder: String, touching path: String? = nil) throws -> (date: Date, subject: String)? {
        var arguments = ["log", "-1", "--format=%ct%x00%s"]
        if let path { arguments += ["--", path] }
        // Fails without commits too, so only then it is not an error.
        let hasCommits =
            try ask(folder, "rev-parse", "--quiet", "--verify", "HEAD", accepting: [0, 1, 128]).status == 0
        guard hasCommits else { return nil }
        let fields = line(try ask(folder, arguments, accepting: [0]).text).split(separator: "\0", maxSplits: 1)
        guard let seconds = fields.first.flatMap({ Double($0) }) else { return nil }
        return (Date(timeIntervalSince1970: seconds), fields.count > 1 ? String(fields[1]) : "")
    }

    /// The newest first.
    package func commits(of worktree: String, limit: Int) throws -> [(id: String, date: Date, subject: String)] {
        let text = try ask(worktree, "log", "-\(limit)", "--format=%H%x00%ct%x00%s").text
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, let seconds = Double(fields[1]) else { return nil }
            return (fields[0], Date(timeIntervalSince1970: seconds), fields[2])
        }
    }

    /// `nil` for a detached HEAD.
    package func branch(of worktree: String) throws -> String? {
        let answer = try ask(worktree, "symbolic-ref", "--quiet", "HEAD", accepting: [0, 1])
        return answer.status == 0 ? line(answer.text).replacing("refs/heads/", with: "", maxReplacements: 1) : nil
    }

    /// The last time HEAD of this worktree moved: a checkout, commit, reset or rebase.
    package func lastHeadMove(of worktree: String) throws -> Date? {
        let text = line(try ask(worktree, "reflog", "-1", "--date=unix", "--format=%gd", accepting: [0, 128]).text)
        guard let start = text.lastIndex(of: "{"), text.last == "}" else { return nil }
        return Double(text[text.index(after: start)...].dropLast()).map(Date.init(timeIntervalSince1970:))
    }

    /// Tracked files and new files that are not ignored, relative to `folder`.
    package func files(in folder: String) throws -> [String] {
        parts(try ask(folder, "ls-files", "-z", "--cached", "--others", "--exclude-standard").text)
    }

    package func isTracked(_ path: String, in folder: String) throws -> Bool {
        try !ask(folder, "ls-files", "-z", "--", path).text.isEmpty
    }

    package func isIgnored(_ path: String, in folder: String) throws -> Bool {
        try ask(folder, "check-ignore", "-q", "--", path, accepting: [0, 1]).status == 0
    }

    /// `origin/main`, when it already contains HEAD. `nil` proves nothing: a squash merge is not visible (FR-104).
    package func mainBranchWithHead(of worktree: String) throws -> String? {
        let main = try ask(
            worktree,
            "symbolic-ref",
            "--quiet",
            "refs/remotes/origin/HEAD",
            accepting: [0, 1, 128]
        )
        guard main.status == 0 else { return nil }
        // The full name: a short one may look like an option.
        let name = line(main.text)
        guard name.hasPrefix("refs/remotes/") else { return nil }
        let answer = try ask(worktree, "merge-base", "--is-ancestor", "HEAD", name, accepting: [0, 1, 128])
        return answer.status == 0 ? String(name.dropFirst("refs/remotes/".count)) : nil
    }

    package func hasCommit(_ commit: String, in repository: String) throws -> Bool {
        try Self.isCommit(commit)
            && ask(repository, "cat-file", "-e", commit + "^{commit}", accepting: [0, 1, 128]).status == 0
    }

    /// The commit a local branch points at.
    package func commit(ofBranch branch: String, in repository: String) throws -> String? {
        let answer = try ask(
            repository,
            "rev-parse",
            "--verify",
            "--quiet",
            "refs/heads/" + branch,
            accepting: [0, 1, 128]
        )
        return answer.status == 0 ? line(answer.text) : nil
    }
}
