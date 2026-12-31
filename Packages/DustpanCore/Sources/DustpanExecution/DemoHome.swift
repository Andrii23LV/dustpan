#if DEBUG
    import CoreText
    import DustpanModel
    import DustpanScan
    import DustpanSystem
    import Foundation
    import ImageIO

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
            try files(at: home)
            try apps(at: home)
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

        private static func files(at home: String) throws {
            // Bytes after the end of a picture do no harm.
            let poster = picture() + Data(repeating: 7, count: 24_000_000)
            try write(home + "/Desktop/poster-draft.png", poster, days: 143)
            try write(home + "/Downloads/data/dataset-export.csv", table(), days: 118)
            try archive(home + "/Documents/phone-backup.zip", from: home + "/remotes/phone", days: 201)
            try write(home + "/Downloads/installers/Blender-5.1-arm64.dmg", megabytes: 6, days: 40)
            let export = home + "/Downloads/design-export"
            for number in 1...12 {
                try write(
                    export + "/screen-\(number).png",
                    picture() + Data(repeating: 7, count: number * 900_000),
                    days: 160
                )
            }
            try write(export + "/sources/layout.sketch", megabytes: 21, days: 160)
            try write(export + "/readme.txt", Data("Exported screens".utf8), days: 160)
            // Duplicates
            for (path, days) in [("Downloads/workshop.mp4", 9), ("Desktop/Workshop/workshop.mp4", 9)] {
                try write(home + "/" + path, megabytes: 34, days: days)
            }
            let contract = document("Service agreement")
            for name in ["contract-scan.pdf", "contract-scan (1).pdf", "contract-scan (2).pdf"] {
                try write(home + "/Downloads/" + name, contract, days: 5)
            }
            // Sorting
            for name in [
                "invoice-2026-11.pdf", "invoice-2026-12.pdf", "screenshot 12-18.png", "logo-final.svg",
                "meeting-notes.docx", "budget-2027.xlsx", "icons-export.zip",
            ] { try write(home + "/Downloads/" + name, Data(name.utf8), days: 3) }
            try write(home + "/Downloads/images/logo-final.svg", Data("Another logo".utf8), days: 12)
        }

        /// 7 MB, not compressed.
        private static func archive(_ path: String, from source: String, days: Int) throws {
            for number in 1...6 { try write(source + "/DCIM/photo-\(number).heic", megabytes: 1) }
            try write(source + "/Нотатки/Список покупок.txt", megabytes: 1)
            try write(path, Data())
            _ = try Command("/usr/bin/bsdtar", environment: ["LC_ALL": "en_US.UTF-8"]).run([
                "-c", "--format", "zip", "--options", "zip:compression=store", "-f", path, "-C", source, "DCIM",
                "Нотатки",
            ])
            try age(path, days: days)
        }

        /// 12.5 MB of real rows.
        private static func table() -> Data {
            let rows = (1...100).map { "2026-03-\(10 + $0 % 20),order-\(1000 + $0),\($0 * 37 % 900).50,Kyiv" }
            let block = Data((rows.joined(separator: "\n") + "\n").utf8)
            var data = Data("date,order,amount,city\n".utf8)
            while data.count < 12_500_000 { data += block }
            return data
        }

        private static func picture() -> Data {
            let context = CGContext(
                data: nil,
                width: 1200,
                height: 750,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let colors = [
                CGColor(red: 0.98, green: 0.6, blue: 0.4, alpha: 1),
                CGColor(red: 0.45, green: 0.1, blue: 0.4, alpha: 1),
            ]
            let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1200, y: 750), options: [])
            context.setFillColor(CGColor(gray: 1, alpha: 0.85))
            context.fillEllipse(in: CGRect(x: 420, y: 195, width: 360, height: 360))
            let data = NSMutableData()
            let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(file, context.makeImage()!, nil)
            CGImageDestinationFinalize(file)
            return data as Data
        }

        private static func document(_ title: String) -> Data {
            let data = NSMutableData()
            var page = CGRect(x: 0, y: 0, width: 595, height: 842)
            let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &page, nil)!
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 60, y: 760)
            let font = CTFontCreateWithName("Helvetica" as CFString, 26, nil)
            let text = CFAttributedStringCreate(nil, title as CFString, [kCTFontAttributeName: font] as CFDictionary)!
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.setFillColor(CGColor(gray: 0.6, alpha: 1))
            for line in 0..<24 {
                context.fill(CGRect(x: 60, y: 710 - line * 26, width: line % 6 == 5 ? 280 : 475, height: 7))
            }
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }

        private static func apps(at home: String) throws {
            for (name, id, megabytes, days, leftovers) in [
                ("Unity Hub", "com.example.unityhub", 5, 168, [("Application Support", 54), ("Caches", 7)]),
                ("Blender", "com.example.blender", 13, 214, [("Application Support", 9)]),
                ("Postman", "com.example.postman", 6, 121, [("Caches", 7)]),
                ("Terminal Pro", "com.example.terminalpro", 4, 97, []), ("Notes Plus", "com.example.notes", 3, 2, []),
            ] {
                let app = home + "/Applications/\(name).app"
                let list = [
                    "CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleName": name,
                    "CFBundleShortVersionString": "4.2.1",
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
                try write(app + "/Contents/MacOS/run", megabytes: megabytes, days: days)
                try write(app + "/Contents/Info.plist", data, days: days)
                try age(app, days: days)
                for (folder, megabytes) in leftovers {
                    try write(home + "/Library/\(folder)/\(id)/data", megabytes: megabytes, days: days)
                }
            }
            let agent = ["Label": "com.example.terminalpro.helper", "Program": "/usr/bin/true"]
            let data = try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
            try write(home + "/Library/LaunchAgents/com.example.terminalpro.helper.plist", data)
            let cask = home + "/Caskroom/unity-hub/3.1"
            try FileManager.default.createDirectory(atPath: cask, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                atPath: cask + "/Unity Hub.app",
                withDestinationPath: home + "/Applications/Unity Hub.app"
            )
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

        private static func write(_ path: String, megabytes: Int, days: Int = 64) throws {
            try write(path, Data(), days: days)
            // In parts, so the demo doesn't take hundreds of megabytes of memory.
            let file = try FileHandle(forWritingTo: URL(filePath: path))
            let part = Data(repeating: 7, count: 1_000_000)
            for _ in 0..<megabytes { try file.write(contentsOf: part) }
            try file.close()
            try age(path, days: days)
        }

        private static func age(_ path: String, days: Int) throws {
            let date = Date.now.addingTimeInterval(-Double(days) * 86_400)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }

        private static func write(_ path: String, _ data: Data, days: Int = 64) throws {
            let parent = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            try data.write(to: URL(filePath: path))
            for path in [path, parent] { try age(path, days: days) }
        }
    }
#endif
