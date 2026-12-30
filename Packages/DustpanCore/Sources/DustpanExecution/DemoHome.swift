#if DEBUG
    import DustpanModel
    import DustpanScan
    import DustpanSystem
    import Foundation

    /// A home folder with sample projects for `--demo` and the tests of the app: real git repositories and caches.
    public enum DemoHome {
        private static let old = Date.now.addingTimeInterval(-64 * 86_400)

        /// Its Trash is a folder next to the samples, so nothing ends up in the user's own Trash.
        /// - Parameter docker: the script of `DemoDocker`.
        public static func executor(_ configuration: Executor.Configuration, docker: String) throws -> Executor {
            let trash = configuration.trashFolders[0]
            try FileManager.default.createDirectory(atPath: trash, withIntermediateDirectories: true)
            return try Executor(
                configuration,
                mutator: FolderMutator(trash: trash),
                docker: Docker(executable: docker)
            )
        }

        private struct FolderMutator: Mutator {
            let trash: String

            func trash(_ path: String) throws -> String? {
                let target = FileName.available(trash + "/" + (path as NSString).lastPathComponent)
                try move(path, to: target)
                return target
            }

            func move(_ source: String, to destination: String) throws {
                try LiveMutator().move(source, to: destination)
            }

            func createFolder(_ path: String) throws { try LiveMutator().createFolder(path) }
        }

        /// - Parameter home: a new folder that nobody else uses.
        public static func make(at home: String) throws {
            for (name, megabytes) in [("admin-panel", 26), ("landing-2025", 19), ("design-tokens", 8)] {
                try write(home + "/Work/\(name)/package.json", Data("{}".utf8))
                try write(home + "/Work/\(name)/package-lock.json", Data("{}".utf8))
                try write(home + "/Work/\(name)/node_modules/library/index.js", megabytes: megabytes)
            }
            try write(home + "/Library/Developer/Xcode/DerivedData/App/Build/app.o", megabytes: 113)
            try write(home + "/.npm/_cacache/content-v2/package", megabytes: 34)
            try write(home + "/Library/Caches/Homebrew/downloads/tool.tar.gz", megabytes: 23)
            guard let git = Git.installed else { return }
            try worktree(home, git, "api-gateway", "feat-billing", megabytes: 42) { path in
                try write(path + "/.env.local", Data("API_KEY=sample\n".utf8))
            }
            try worktree(home, git, "web-client", "fix-login", megabytes: 31) { _ in }
            try worktree(home, git, "mobile-app", "new-onboarding", megabytes: 28) { path in
                for number in 1...3 {
                    try run(git, path, "commit", "-q", "--allow-empty", "-m", "Step \(number)")
                }
            }
        }

        private static func worktree(
            _ home: String,
            _ git: Git,
            _ name: String,
            _ branch: String,
            megabytes: Int,
            change: (String) throws -> Void
        ) throws {
            let repository = home + "/Work/" + name
            let path = home + "/Work/worktrees/\(name)-\(branch)"
            let remote = home + "/remotes/\(name).git"
            try write(repository + "/.gitignore", Data(".env*\nnode_modules\n".utf8))
            try write(repository + "/README.md", Data("Sample project\n".utf8))
            try FileManager.default.createDirectory(atPath: remote, withIntermediateDirectories: true)
            try run(git, remote, "init", "-q", "--bare")
            try run(git, repository, "init", "-q", "-b", "main")
            try run(git, repository, "add", ".")
            try run(git, repository, "commit", "-q", "-m", "First")
            try run(git, repository, "remote", "add", "origin", remote)
            try run(git, repository, "push", "-q", "origin", "main")
            try run(git, repository, "worktree", "add", "-q", "-b", branch, path)
            try run(git, path, "push", "-q", "origin", branch)
            try run(git, repository, "fetch", "-q", "origin")
            try write(path + "/node_modules/library/index.js", megabytes: megabytes)
            try change(path)
        }

        /// Without the user's git settings, and with old dates.
        private static func run(_ git: Git, _ folder: String, _ arguments: String...) throws {
            var git = git
            let date = "\(Int(old.timeIntervalSince1970)) +0000"
            git.command.environment.merge(
                [
                    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Demo",
                    "GIT_AUTHOR_EMAIL": "demo@example.com", "GIT_COMMITTER_NAME": "Demo",
                    "GIT_COMMITTER_EMAIL": "demo@example.com", "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date,
                ],
                uniquingKeysWith: { $1 }
            )
            // Or a commit leaves a git in the background, and the worktree looks like it is in use.
            _ = try git.command.run(["-c", "maintenance.auto=false", "-C", folder] + arguments)
        }

        private static func write(_ path: String, megabytes: Int) throws {
            try write(path, Data(repeating: 7, count: megabytes * 1_000_000))
        }

        private static func write(_ path: String, _ data: Data) throws {
            let parent = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            try data.write(to: URL(filePath: path))
            for path in [path, parent] {
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: path)
            }
        }
    }
#endif
