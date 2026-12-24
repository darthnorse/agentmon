@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

@MainActor @Suite struct SettingsTests {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!

    @Test func startsWithTheDefaults() {
        let settings = Settings(defaults)
        #expect(settings.fontSize == 13)
        #expect(settings.conversationFontSize == 15)
        #expect(settings.usesLightTerminal == false)
        #expect(settings.maxColumns == 3)
        #expect(settings.alertOnDone == false)
        #expect(settings.blockedFirst == false)
        #expect(settings.codeBlockButtons == true)
        #expect(settings.sidebarVisible == nil)
        #expect(settings.openPanes == [])
        #expect(settings.conversationPanes == [])
        #expect(settings.hubAddress == "")
        #expect(settings.lastKind == nil)
        #expect(settings.usesHostPermissions == [])
    }

    @Test func remembersEverything() {
        let settings = Settings(defaults)
        settings.fontSize = 16
        settings.conversationFontSize = 18
        settings.usesLightTerminal = true
        settings.maxColumns = 2
        settings.alertOnDone = true
        settings.blockedFirst = true
        settings.codeBlockButtons = false
        settings.sidebarVisible = false
        settings.openPanes = [testRef]
        settings.conversationPanes = [testRef]
        settings.hubAddress = "https://hub.example"
        settings.lastKind = "codex"
        settings.usesHostPermissions = ["claude"]

        let later = Settings(defaults)
        #expect(later.fontSize == 16)
        #expect(later.conversationFontSize == 18)
        #expect(later.usesLightTerminal == true)
        #expect(later.maxColumns == 2)
        #expect(later.alertOnDone == true)
        #expect(later.blockedFirst == true)
        #expect(later.codeBlockButtons == false)
        #expect(later.sidebarVisible == false)
        #expect(later.openPanes == [testRef])
        #expect(later.conversationPanes == [testRef])
        #expect(later.hubAddress == "https://hub.example")
        #expect(later.lastKind == "codex")
        #expect(later.usesHostPermissions == ["claude"])
    }

    @Test func changesAreObserved() async {
        let settings = Settings(defaults)
        await confirmation { changed in
            withObservationTracking { _ = settings.maxColumns } onChange: { changed() }
            settings.maxColumns = 2
        }
    }
}
