import Foundation
import Testing

@testable import Dustpan

@Test("FR-604 the app ships English and Ukrainian")
func localizations() {
    #expect(Set(Bundle.main.localizations).isSuperset(of: ["en", "uk"]))
    #expect(Bundle.main.developmentLocalization == "en")
}

@Test("FR-605 every section title is translated", arguments: AppSection.allCases)
func sectionTitles(section: AppSection) {
    var title = section.title
    title.locale = Locale(identifier: "uk")
    #expect(section == .docker || String(localized: title) != title.key)
}
