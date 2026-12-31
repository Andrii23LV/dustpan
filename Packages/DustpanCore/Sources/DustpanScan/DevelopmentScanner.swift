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
    /// From 0 to 1, never back. Only the scan of projects takes long enough to need it.
    case progress(Double)
    case finding(Finding)
    /// The app could not look inside, so the result is not complete (FR-601).
    case unreadable(String)
}

extension AsyncStream<ScanEvent> {
    /// Below everything the user does, so that the Mac stays quick (PERF-009). Ending the loop stops the work.
    static func scan(
        _ run: @escaping @Sendable (_ send: @escaping @Sendable (ScanEvent) -> Void) async -> Void
    ) -> AsyncStream {
        AsyncStream { continuation in
            let task = Task(priority: .utility) {
                await run { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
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
        .scan { await run($0) }
    }

    /// What part of the time caches and the search for projects take (decision 0014).
    private static let (cachesEnd, searchEnd) = (0.15, 0.35)

    private func run(_ send: @escaping @Sendable (ScanEvent) -> Void) async {
        let processes = RunningProcesses()
        var jobs = Cache.allCases.map { cache in
            Job(path: settings.home + "/" + cache.path) {
                if let finding = try await self.finding(for: cache, processes: processes) { send(.finding(finding)) }
            }
        }
        await run(jobs, send, progress: 0...Self.cachesEnd)
        jobs = []
        func add(_ path: String, _ work: @escaping @Sendable () async throws -> Void) {
            jobs.append(
                Job(path: path) {
                    send(.checking(path))
                    try await work()
                }
            )
        }

        var repositories: Set<String> = []
        var seen: Set<String> = []
        var projects: [Project: [String]] = [:]
        let part = (Self.searchEnd - Self.cachesEnd) / Double(max(1, settings.projectFolders.count))
        for (index, folder) in settings.projectFolders.enumerated() {
            guard !Task.isCancelled else { break }
            guard let folder = ResolvedPath.follow(folder) else {
                send(.unreadable(folder))
                continue
            }
            send(.checking(folder))
            let start = Self.cachesEnd + part * Double(index)
            let search = try? ProjectFinder(in: folder, places: settings.places) { path, done in
                send(.checking(path))
                send(.progress(start + part * done))
            }
            guard let found = search else {
                if !Task.isCancelled { send(.unreadable(folder)) }
                continue
            }
            for path in found.unreadable { send(.unreadable(path)) }
            for path in found.nodeModules where seen.insert(path).inserted {
                projects[Project(owning: path), default: []].append(path)
            }
            for path in found.buildOutput where seen.insert(path).inserted {
                add(path) {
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
            add(project.folder) {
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
                guard let all = try? git.worktrees(of: repository) else {
                    if !Task.isCancelled { send(.unreadable(repository)) }
                    continue
                }
                for record in all.dropFirst() where !settings.places.contains(record.path) {
                    add(record.path) {
                        send(.finding(try await rules.finding(for: record, all: all)))
                    }
                }
            }
        }
        await run(jobs, send, progress: Self.searchEnd...1)
    }

    private struct Job: Sendable {
        var path: String
        var work: @Sendable () async throws -> Void
    }

    /// Two at a time: four were 15% faster but took almost three times the processor (decision 0014).
    /// What fails is reported, so that a missing row is never taken for "nothing there" (FR-601).
    private func run(
        _ jobs: [Job],
        _ send: @escaping @Sendable (ScanEvent) -> Void,
        progress: ClosedRange<Double>
    ) async {
        @Sendable func perform(_ job: Job) async {
            do { try await job.work() } catch { if !Task.isCancelled { send(.unreadable(job.path)) } }
        }
        await withTaskGroup(of: Void.self) { group in
            var rest = jobs[...]
            var completed = 0
            for _ in 0..<2 { if let job = rest.popFirst() { group.addTask { await perform(job) } } }
            while await group.next() != nil {
                completed += 1
                let done = Double(completed) / Double(jobs.count)
                send(.progress(progress.lowerBound + (progress.upperBound - progress.lowerBound) * done))
                if !Task.isCancelled, let job = rest.popFirst() { group.addTask { await perform(job) } }
            }
        }
    }

    // MARK: One item

    /// Without symlinks in the parent folders: the executor compares real paths.
    private func path(of cache: Cache) -> String? { ResolvedPath.resolve(settings.home + "/" + cache.path) }

    private func finding(for cache: Cache, processes: RunningProcesses) async throws -> Finding? {
        guard let path = path(of: cache), !settings.places.contains(path), let status = try? FileStatus(path: path),
            status.isFolder
        else {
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
        guard git != nil || !Git.isInRepository(project.folder) else { throw POSIXError(.ENOENT) }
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
            if let usage, usage.hasRepository, kind == .nodeModules, !blockers.contains(.nestedRepository) {
                blockers.append(.nestedRepository)
            }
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
                return item.path == path(of: cache) && processes.user(of: item.path) == nil
            case (.nodeModules, _), (.cache, _):
                let project = Project(owning: item.path)
                let finding = try await finding(for: project, [item.path], item.kind, processes, measuring: false)
                return finding?.canBeRemoved == true
            case (.file, _), (.folder, _), (.app, _), (.dockerImage, _), (.dockerContainer, _), (.dockerVolume, _),
                (.dockerCache, _):
                return false
            }
        } catch {
            return false
        }
    }
}
