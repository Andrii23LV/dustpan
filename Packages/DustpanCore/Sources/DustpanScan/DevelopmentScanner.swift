import DustpanModel
import DustpanSystem
import Foundation

public struct ScanSettings: Sendable {
    /// Resolved path.
    public var home: String
    public var projectFolders: [String]
    public var thresholds: Thresholds
    public var places: ProtectedPlaces

    public init(home: String, projectFolders: [String], thresholds: Thresholds, places: ProtectedPlaces) {
        self.home = home
        self.projectFolders = projectFolders
        self.thresholds = thresholds
        self.places = places
    }
}

public enum ScanEvent: Sendable {
    case checking(String)
    case finding(Finding)
    /// The app could not look inside, so the result is not complete (FR-601).
    case unreadable(String)
}

/// Worktrees, node_modules, build output and caches. Only reads.
public struct DevelopmentScanner: Sendable {
    let settings: ScanSettings
    let git: Git?
    let now: Date

    public init(_ settings: ScanSettings) { self.init(settings, git: .installed) }

    package init(_ settings: ScanSettings, git: Git?, now: Date = .now) {
        self.settings = settings
        self.git = git
        self.now = now
    }

    /// Findings come as soon as they are known. Ending the loop early stops the scan (FR-004).
    public func scan() -> AsyncStream<ScanEvent> {
        AsyncStream { continuation in
            let task = Task {
                await run { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ send: @escaping @Sendable (ScanEvent) -> Void) async {
        let processes = RunningProcesses()
        var jobs: [@Sendable () async throws -> Void] = Cache.allCases.map { cache in
            {
                if let finding = try await self.finding(for: cache, processes: processes) { send(.finding(finding)) }
            }
        }
        await run(jobs)
        jobs = []

        var repositories: Set<String> = []
        var seen: Set<String> = []
        var projects: [Project: [String]] = [:]
        for folder in settings.projectFolders {
            guard !Task.isCancelled else { break }
            guard let folder = ResolvedPath.follow(folder) else {
                send(.unreadable(folder))
                continue
            }
            send(.checking(folder))
            guard let found = try? ProjectFinder(in: folder, places: settings.places) else {
                if !Task.isCancelled { send(.unreadable(folder)) }
                continue
            }
            for path in found.unreadable { send(.unreadable(path)) }
            for path in found.nodeModules where seen.insert(path).inserted {
                projects[Project(owning: path), default: []].append(path)
            }
            for path in found.buildOutput where seen.insert(path).inserted {
                jobs.append {
                    send(.checking(path))
                    let project = Project(owning: path)
                    if let finding = try await self.finding(for: project, [path], .cache, processes) {
                        send(.finding(finding))
                    }
                }
            }
            for path in found.repositories {
                if let common = try? git?.commonFolder(of: path) { repositories.insert(common) }
            }
        }
        for (project, folders) in projects {
            jobs.append {
                send(.checking(project.folder))
                if let finding = try await self.finding(for: project, folders.sorted(), .nodeModules, processes) {
                    send(.finding(finding))
                }
            }
        }
        if let git {
            let rules = WorktreeRules(
                git: git,
                threshold: settings.thresholds.worktrees,
                now: now,
                processes: processes
            )
            for repository in repositories {
                guard let all = try? git.worktrees(of: repository) else { continue }
                for record in all.dropFirst() where !settings.places.contains(record.path) {
                    jobs.append {
                        send(.checking(record.path))
                        send(.finding(try await rules.finding(for: record, all: all)))
                    }
                }
            }
        }
        await run(jobs)
    }

    /// Four at a time: more only makes the disk busier (decision 0009).
    private func run(_ jobs: [@Sendable () async throws -> Void]) async {
        await withTaskGroup(of: Void.self) { group in
            var rest = jobs[...]
            for _ in 0..<4 { if let job = rest.popFirst() { group.addTask { try? await job() } } }
            while await group.next() != nil {
                if !Task.isCancelled, let job = rest.popFirst() { group.addTask { try? await job() } }
            }
        }
    }

    // MARK: One item

    private func finding(for cache: Cache, processes: RunningProcesses) async throws -> Finding? {
        let path = settings.home + "/" + cache.path
        guard !settings.places.contains(path), let status = try? FileStatus(path: path), status.isFolder else {
            return nil
        }
        let usage = try await DiskUsage.measure(path)
        guard usage.size > 0 else { return nil }
        var blockers: [Blocker] = []
        if let user = processes.user(of: path) { blockers.append(.inUse(by: user)) }
        if usage.unreadable > 0 { blockers.append(.unreadable) }
        let item = Item(
            kind: .cache,
            path: path,
            size: usage.size,
            guaranteedSize: usage.guaranteedSize,
            identity: status.identity,
            reason: .cache(cache)
        )
        return Finding(name: "", items: [item], blockers: blockers)
    }

    /// - Returns: `nil` when there is nothing to say: the project is in use, or git keeps the build output.
    private func finding(
        for project: Project,
        _ folders: [String],
        _ kind: ItemKind,
        _ processes: RunningProcesses,
        measuring: Bool = true
    ) async throws -> Finding? {
        var blockers: [Blocker] = []
        if kind == .nodeModules {
            if let git, try git.topFolder(of: project.folder) != nil,
                try folders.contains(where: { try git.isTracked($0, in: project.folder) })
            {
                blockers.append(.trackedByGit)
            }
        } else {
            guard let git, try git.topFolder(of: project.folder) != nil,
                try folders.allSatisfy({ try git.isIgnored($0, in: project.folder) })
            else { return nil }
        }
        if !project.hasLockfile { blockers.append(.noLockfile) }
        if let user = processes.user(of: project.folder) { blockers.append(.inUse(by: user)) }

        let activity = try Activity(ofProject: project.folder, git: git)
        let age = activity.check(threshold: settings.thresholds.projects, now: now)
        if case .active = age.blocker { return nil }
        if let blocker = age.blocker { blockers.append(blocker) }

        var items: [Item] = []
        for folder in folders {
            let usage = measuring ? try await DiskUsage.measure(folder) : nil
            if let usage, usage.cloudOnly > 0, !blockers.contains(.cloudOnly) { blockers.append(.cloudOnly) }
            if let usage, usage.unreadable > 0, !blockers.contains(.unreadable) { blockers.append(.unreadable) }
            items.append(
                Item(
                    kind: kind,
                    path: folder,
                    size: usage?.size ?? 0,
                    guaranteedSize: usage?.guaranteedSize ?? 0,
                    identity: try FileStatus(path: folder).identity,
                    reason: .projectInactive(days: age.days)
                )
            )
        }
        let name = (project.folder as NSString).lastPathComponent
        let folderName = kind == .nodeModules ? "node_modules" : (folders[0] as NSString).lastPathComponent
        return Finding(
            name: "\(name) / \(folderName)",
            items: items,
            blockers: blockers,
            lastActivity: activity.source,
            hasLocalDeploy: kind == .cache && (try? FileStatus(path: folders[0] + "/standalone")) != nil
        )
    }

    // MARK: Right before the action

    /// The same rules again (SAFE-004). Anything unclear means no.
    public func isStillValid(_ item: Item) async -> Bool {
        let processes = RunningProcesses()
        do {
            switch (item.kind, item.reason) {
            case (.worktree, _):
                guard let git else { return false }
                let all = try git.worktrees(of: item.path)
                guard let record = all.dropFirst().first(where: { $0.path == item.path }) else { return false }
                let rules = WorktreeRules(
                    git: git,
                    threshold: settings.thresholds.worktrees,
                    now: now,
                    processes: processes
                )
                return try await rules.finding(for: record, all: all, measuring: false).canBeRemoved
            case (.cache, .cache(let cache)):
                return item.path == settings.home + "/" + cache.path && processes.user(of: item.path) == nil
            case (.nodeModules, _), (.cache, _):
                let project = Project(owning: item.path)
                let finding = try await finding(for: project, [item.path], item.kind, processes, measuring: false)
                return finding?.canBeRemoved == true
            case (.file, _), (.folder, _), (.app, _):
                return false
            }
        } catch {
            return false
        }
    }
}
