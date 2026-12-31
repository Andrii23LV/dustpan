import DustpanExecution
import DustpanModel
import Foundation
import Testing

@testable import Dustpan

@Suite(.serialized) struct ConsentTests {
    @Test func `TERMS-001 nothing is scanned before the consent`() async throws {
        var workspace = try DemoData.start(pause: .zero)
        defer { try? FileManager.default.removeItem(at: workspace.folder) }
        var preferences = workspace.preferences.current
        preferences.acceptedTerms = 0
        workspace.preferences = PreferencesStore(preferences)
        let models = [CleaningModel.Section.development, .files, .apps].map { CleaningModel(workspace, section: $0) }
        let docker = DockerModel(workspace)
        let sorting = SortingModel(workspace)

        for model in models { model.scan() }
        docker.scan()
        sorting.plan()
        #expect(models.allSatisfy { $0.needsConsent && $0.needsSetup && !$0.isScanning })
        #expect(!docker.isScanning && !sorting.isPlanning)

        // One consent is enough for every section.
        models[0].acceptTerms()
        #expect(models.allSatisfy { !$0.needsConsent && !$0.needsSetup })
        #expect(try #require(workspace.preferences.current.acceptedTermsAt).timeIntervalSinceNow > -60)
        for model in models { model.scan() }
        docker.scan()
        sorting.plan()
        #expect(models.allSatisfy(\.isScanning) && docker.isScanning && sorting.isPlanning)
        while models.contains(where: \.isScanning) || docker.isScanning || sorting.isPlanning {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(models.allSatisfy { $0.scannedAt != nil })

        // Someone who used the app before these terms: the saved results wait for the consent too.
        preferences.projectFolders = [workspace.home + "/Work"]
        workspace.preferences = PreferencesStore(preferences)
        let later = [CleaningModel.Section.development, .files, .apps].map { CleaningModel(workspace, section: $0) }
        let laterDocker = DockerModel(workspace)
        #expect(later.allSatisfy { $0.findings.isEmpty && $0.scannedAt == nil })
        #expect(laterDocker.content == nil && laterDocker.scannedAt == nil)
        later[0].acceptTerms()
        #expect(later.allSatisfy { !$0.findings.isEmpty && $0.scannedAt != nil })
        #expect(laterDocker.content != nil && laterDocker.scannedAt != nil)
    }

    /// What git deletes together with a worktree has to be named: it is not in the Trash (FR-106).
    @Test(arguments: ["en", "uk"])
    func `TERMS-007 the terms name what a worktree takes with it`(language: String) {
        let folders = ["node_modules", ".next", ".turbo", ".cache", "__pycache__", ".venv", "venv", "coverage"]
        let isNamed = TermsDocument.terms.blocks(language: language).contains { block in
            guard case .bullet(let text) = block else { return false }
            return folders.allSatisfy { text.contains("`\($0)`") }
        }
        #expect(isNamed)
    }

    @Test func `TERMS-003 TERMS-004 consent survives a restart until the terms change`() throws {
        let name = "dustpan-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // The settings of someone who used the app before there were terms.
        defaults.set(["/a"], forKey: "projectFolders")
        var preferences = PreferencesStore.load(from: defaults)
        #expect(!preferences.hasAcceptedTerms && preferences.projectFolders == ["/a"])
        preferences.acceptedTerms = TermsDocument.version
        preferences.acceptedTermsAt = Date(timeIntervalSince1970: 1_800_000_000)
        PreferencesStore.save(preferences, to: defaults)
        #expect(PreferencesStore.load(from: defaults) == preferences)
        #expect(PreferencesStore.load(from: defaults).hasAcceptedTerms)
        preferences.acceptedTerms = TermsDocument.version - 1
        #expect(!preferences.hasAcceptedTerms)
    }

    @Test(arguments: TermsDocument.allCases)
    func `TERMS-005 TERMS-006 both languages say the same`(document: TermsDocument) throws {
        func shape(_ blocks: [TermsDocument.Block]) -> [String] {
            blocks.map { block in
                switch block {
                case .heading: "heading"
                case .bullet: "bullet"
                case .paragraph: "paragraph"
                }
            }
        }
        let english = document.blocks(language: "en")
        let ukrainian = document.blocks(language: "uk")
        #expect(english.count > 15)
        #expect(shape(english) == shape(ukrainian))
        #expect(english != ukrainian)
        #expect(!document.blocks().isEmpty)
        if document == .terms {
            #expect(english[1] == .paragraph("Version \(TermsDocument.version)"))
            #expect(ukrainian[1] == .paragraph("Версія \(TermsDocument.version)"))
        }
    }
}
