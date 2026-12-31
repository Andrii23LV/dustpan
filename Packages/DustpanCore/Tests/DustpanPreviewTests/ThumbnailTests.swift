import CoreGraphics
import DustpanModel
import Foundation
import ImageIO
import Synchronization
import Testing

@testable import DustpanPreview
@testable import DustpanSystem

private let size = CGSize(width: 238, height: 180)

private func image(_ side: Int = 10) -> CGImage {
    CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!.makeImage()!
}

/// Stands in for the system and counts what it is asked for.
private final class FakeSystem: Sendable {
    struct Log {
        var asked: [String] = []
        var working = 0
        var mostAtOnce = 0
        var stopped = 0
    }
    let log = Mutex(Log())
    /// `nil` never answers.
    let delay: Duration?
    let answer: CGImage?

    init(delay: Duration? = .zero, answer: CGImage? = image()) {
        self.delay = delay
        self.answer = answer
    }

    func thumbnails(timeout: Duration = .seconds(3), memory: Int = 50 << 20) -> Thumbnails {
        Thumbnails(
            source: { file, _, _, done in
                self.log.withLock {
                    $0.asked.append(file.lastPathComponent)
                    $0.working += 1
                    $0.mostAtOnce = max($0.mostAtOnce, $0.working)
                }
                let work = Task {
                    guard let delay = self.delay else { return }
                    try await Task.sleep(for: delay)
                    self.log.withLock { $0.working -= 1 }
                    done(self.answer)
                }
                return {
                    work.cancel()
                    self.log.withLock {
                        $0.working -= 1
                        $0.stopped += 1
                    }
                }
            },
            timeout: timeout,
            memory: memory
        )
    }
}

extension Thumbnails.Result {
    fileprivate var name: String {
        switch self {
        case .image: "image"
        case .failed: "failed"
        case .none: "none"
        }
    }
}

@Test func `PRV-SAFE-003 PRV-SAFE-004 PRV-SAFE-007 the system is not asked about other files`() async throws {
    let folder = try Folder()
    let system = FakeSystem()
    let thumbnails = system.thumbnails()
    var files = try [
        "a.html", "a.svg", "a.webloc", "a.txt", "a.zip", "a.dmg", "a.ics", ".env", "credentials.pdf", "a.pem", "a",
    ].map { try folder.file($0) }
    var cloud = try folder.file("cloud.pdf")
    cloud.isCloudOnly = { _ in true }
    files.append(cloud)
    let changed = try folder.file("changed.pdf")
    _ = try folder.file("changed.pdf", "other text")
    files.append(changed)
    for file in files {
        #expect(await thumbnails.thumbnail(of: file, size: size, scale: 2).name == "none", "\(file.path)")
    }
    #expect(system.log.withLock(\.asked).isEmpty)
    #expect(await thumbnails.thumbnail(of: try folder.file("b.pdf"), size: size, scale: 2).name == "image")
    #expect(system.log.withLock(\.asked) == ["b.pdf"])
}

@Test func `PRV-SAFE-010 a picture of the old content is not shown`() async throws {
    let folder = try Folder()
    let thumbnails = FakeSystem().thumbnails()
    let file = try folder.file("a.pdf")
    #expect(await thumbnails.thumbnail(of: file, size: size, scale: 2).name == "image")
    _ = try folder.file("a.pdf", "other text")
    #expect(await thumbnails.thumbnail(of: file, size: size, scale: 2).name == "none")
}

@Test func `PRV-SAFE-010 a picture of a file that came while the system was working is not shown`() async throws {
    let folder = try Folder()
    let file = try folder.file("a.pdf")
    let thumbnails = Thumbnails(source: { url, _, _, done in
        #expect(rename(url.path, url.path + ".old") == 0)
        try? Data("secret".utf8).write(to: url)
        done(image())
        return {}
    })
    #expect(await thumbnails.thumbnail(of: file, size: size, scale: 2).name == "none")
    #expect(await thumbnails.usedMemory == 0)
}

@Test func `PRV-PERF-002 a slow answer is not awaited`() async throws {
    let folder = try Folder()
    let system = FakeSystem(delay: nil)
    let thumbnails = system.thumbnails(timeout: .milliseconds(50))
    let start = ContinuousClock.now
    #expect(await thumbnails.thumbnail(of: try folder.file("a.pdf"), size: size, scale: 2).name == "none")
    #expect(start.duration(to: .now) < .seconds(2))
    #expect(system.log.withLock(\.stopped) == 1)
    let broken = FakeSystem(answer: nil).thumbnails()
    #expect(await broken.thumbnail(of: try folder.file("b.pdf"), size: size, scale: 2).name == "failed")
}

@Test func `PRV-SAFE-009 sound without a cover does not look damaged`() async throws {
    let folder = try Folder()
    let thumbnails = FakeSystem(answer: nil).thumbnails()
    for name in ["a.mp3", "a.m4a", "a.wav", "a.mp4", "a.MOV"] {
        #expect(await thumbnails.thumbnail(of: try folder.file(name), size: size, scale: 2).name == "none", "\(name)")
    }
}

@Test func `PRV-PERF-003 fifty rows in a row ask for two at a time and show only the last`() async throws {
    let folder = try Folder()
    let system = FakeSystem(delay: .milliseconds(100))
    let thumbnails = system.thumbnails()
    var tasks: [Task<String, Never>] = []
    for number in 1...50 {
        let file = try folder.file("\(number).pdf")
        tasks.last?.cancel()
        tasks.append(Task { await thumbnails.thumbnail(of: file, size: size, scale: 2).name })
        try await Task.sleep(for: .milliseconds(2))
    }
    var results: [String] = []
    for task in tasks { results.append(await task.value) }
    #expect(results.dropLast().allSatisfy { $0 == "none" } && results.last == "image")
    #expect(system.log.withLock(\.mostAtOnce) <= 2)
    #expect(system.log.withLock(\.working) == 0)
}

@Test func `PRV-PERF-003 requests that nobody cancels wait for their turn`() async throws {
    let folder = try Folder()
    let system = FakeSystem(delay: .milliseconds(20))
    let thumbnails = system.thumbnails()
    let files = try (1...9).map { try folder.file("\($0).pdf") }
    let names = await withTaskGroup(of: String.self) { group in
        for file in files { group.addTask { await thumbnails.thumbnail(of: file, size: size, scale: 2).name } }
        return await group.reduce(into: [String]()) { $0.append($1) }
    }
    #expect(names == Array(repeating: "image", count: 9))
    #expect(system.log.withLock(\.mostAtOnce) == 2)
}

@Test func `PRV-PERF-004 the cache has a limit and can be cleared`() async throws {
    let folder = try Folder()
    // Each takes 40 000 bytes, so there is a place for three.
    let system = FakeSystem(answer: image(100))
    let thumbnails = system.thumbnails(memory: 130_000)
    let files = try (1...4).map { try folder.file("\($0).pdf") }
    for file in files { _ = await thumbnails.thumbnail(of: file, size: size, scale: 2) }
    #expect(await thumbnails.usedMemory == 120_000)
    _ = await thumbnails.thumbnail(of: files[3], size: size, scale: 2)
    #expect(system.log.withLock(\.asked).count == 4, "Taken from the cache")
    _ = await thumbnails.thumbnail(of: files[0], size: size, scale: 2)
    #expect(system.log.withLock(\.asked).count == 5, "The oldest one had to go")
    await thumbnails.clear()
    #expect(await thumbnails.usedMemory == 0)
}

/// The real system on real pictures and documents.
@Test func `PRV-SAFE-001 PRV-SAFE-002 PRV-SAFE-009 a hundred thumbnails change no file`() async throws {
    let folder = try Folder()
    let png = NSMutableData()
    let picture = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(picture, image(400), nil)
    #expect(CGImageDestinationFinalize(picture))
    let pdf = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 300, height: 400)
    let consumer = try #require(CGDataConsumer(data: pdf))
    let context = try #require(CGContext(consumer: consumer, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    context.fill(CGRect(x: 40, y: 40, width: 100, height: 100))
    context.endPDFPage()
    context.closePDF()
    let rtf = Data(#"{\rtf1\ansi Hello}"#.utf8)
    var files: [(file: FilePreview, isGood: Bool)] = []
    for number in 1...10 {
        for (name, data) in [("a.png", png as Data), ("b.pdf", pdf as Data), ("c.rtf", rtf)] {
            files.append((try folder.file("\(number)-\(name)", data), true))
        }
        // Damaged, empty, not what the name says, and those that must not reach the system.
        for name in ["d.jpg", "e.pdf", "f.docx", "g.mov", "h.html", "i.svg", ".env"] {
            files.append(
                (
                    try folder.file(
                        name == ".env" ? "\(name).\(number)" : "\(number)-\(name)",
                        name == "e.pdf" ? "" : "<b>x</b>"
                    ), false
                )
            )
        }
    }
    for (file, _) in files {
        for name in [lastUse, "com.example.mark"] {
            try #require(setxattr(file.path, name, "0123456789abcdef", 16, 0, XATTR_NOFOLLOW) == 0)
        }
    }
    #expect(files.count == 100)
    let before = try files.map { try Snapshot($0.file.path) }
    let thumbnails = Thumbnails()
    let start = ContinuousClock.now
    await withTaskGroup(of: Void.self) { group in
        for (file, isGood) in files {
            group.addTask {
                let result = await thumbnails.thumbnail(of: file, size: size, scale: 2).name
                if isGood { #expect(result == "image", "\(file.path)") }
            }
        }
    }
    #expect(start.duration(to: .now) < .seconds(60))
    #expect(try files.map { try Snapshot($0.file.path) } == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 100)
}
