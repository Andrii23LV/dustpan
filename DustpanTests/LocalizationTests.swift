import Foundation
import Testing

@testable import Dustpan

@Test
func `FR-604 the app ships English and Ukrainian`() {
    #expect(Set(Bundle.main.localizations).isSuperset(of: ["en", "uk"]))
    #expect(Bundle.main.developmentLocalization == "en")
}

@Test(arguments: AppSection.allCases)
func `FR-605 every section title is translated`(section: AppSection) {
    var title = section.title
    title.locale = Locale(identifier: "uk")
    #expect(section == .docker || String(localized: title) != title.key)
}
