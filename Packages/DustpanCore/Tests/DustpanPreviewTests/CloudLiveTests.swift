import CoreGraphics
import Foundation
import Testing

@testable import DustpanPreview
@testable import DustpanSystem

/// Works with the real iCloud Drive: makes one small file there, and removes only this file.
/// `DUSTPAN_CLOUD_LIVE=1 swift test --filter CloudLive`
@Test(.enabled(if: ProcessInfo.processInfo.environment["DUSTPAN_CLOUD_LIVE"] == "1"))
func `CloudLive PRV-SAFE-003 a file in iCloud comes back only when asked`() async throws {
    #expect(CloudFiles.disableDownloads())
    let drive = NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs"
    let path = drive + "/dustpan-test-\(UUID().uuidString).pdf"
    let url = URL(filePath: path)
    try #require(!FileManager.default.fileExists(atPath: path))
    var page = CGRect(x: 0, y: 0, width: 300, height: 400)
    let context = try #require(CGContext(url as CFURL, mediaBox: &page, nil))
    defer { try? FileManager.default.removeItem(at: url) }
    context.beginPDFPage(nil)
    context.fill(CGRect(x: 40, y: 40, width: 100, height: 100))
    context.endPDFPage()
    context.closePDF()

    func wait(_ limit: Int, until isDone: () -> Bool) async throws {
        for _ in 0..<(limit * 5) where !isDone() { try await Task.sleep(for: .milliseconds(200)) }
        try #require(isDone())
    }
    try await wait(60) {
        (try? URL(filePath: path).resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]))?.ubiquitousItemIsUploaded
            == true
    }
    let file = FilePreview(path: path, identity: try FileStatus(path: path).identity)
    #expect(await file.preview(isRevealed: false) == .quickLook)
    try FileManager.default.evictUbiquitousItem(at: url)
    try await wait(20) { (try? FileStatus(path: path))?.isCloudOnly == true }

    // Looking at it changes nothing.
    let size = CGSize(width: 238, height: 180)
    #expect(await file.preview(isRevealed: true) == .unavailable(.cloudOnly))
    guard case .none = await Thumbnails.shared.thumbnail(of: file, size: size, scale: 2) else {
        Issue.record("The system was asked about a file in iCloud")
        return
    }
    try await Task.sleep(for: .seconds(2))
    #expect(try FileStatus(path: path).isCloudOnly)

    // The button of the user.
    try CloudFiles.download(path)
    try await wait(60) { (try? FileStatus(path: path))?.isCloudOnly == false }
    #expect(try !FileStatus(path: path).isCloudOnly)
    #expect(await file.preview(isRevealed: false) == .quickLook, "Still the file from the scan")
    guard case .image = await Thumbnails.shared.thumbnail(of: file, size: size, scale: 2) else {
        Issue.record("No picture after the download")
        return
    }
}
