import Foundation
import Testing

@testable import AgentMonUI

@MainActor @Suite struct LicencesTests {
    private let notices = try! String(
        contentsOf: URL(filePath: #filePath).appending(path: "../../../../../THIRD_PARTY_NOTICES.md").standardized,
        encoding: .utf8)

    @Test func allThatIsBorrowedOrBuiltInIsNamed() {
        for name in ["t3code", "paseo", "swift-markdown", "swift-cmark", "SwiftTerm"] {
            #expect(notices.contains("\n## \(name)\n"))
        }
    }

    @Test func thePageShowsAllOfIt() {
        let screen = ListScreen()
        screen.show(LicencesPage(text: notices))
        #expect(screen.allTexts.map(\.text) == [notices])
    }
}
