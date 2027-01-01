import AppKit
import Testing

@testable import Dustpan

@MainActor @Test func `FR-609 closing the last window quits, but not while files are moving`() {
    let delegate = AppDelegate()
    #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
    delegate.isChanging = { true }
    #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
}
