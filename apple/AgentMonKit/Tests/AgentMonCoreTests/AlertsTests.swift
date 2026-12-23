@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

extension AppModelTests {
    @MainActor @Suite struct AlertsTests {
        private func frame(_ state: SessionState) -> HubEvent {
            .change(StateEventFrame(server: "s1", target: "default", session: "api", state: state))
        }

        private func ready() async throws -> (AppModelTests.Fixture, () -> [String]) {
            let it = AppModelTests.Fixture()
            var posted: [String] = []
            it.app.onNotification = { posted.append("\($0.title) / \($0.host)") }
            await it.app.launch()
            try await eventually { it.app.fleet?.rows.count == 1 }
            return (it, { posted })
        }

        @Test func aBannerShowsWhileTheAppIsInFront() async throws {
            let (it, posted) = try await ready()
            it.app.receive(frame(.blocked))
            #expect(it.app.banner?.title == "api needs input")
            #expect(it.app.banner?.host == "one")
            #expect(posted() == [])
            let first = it.app.banner?.id
            it.app.receive(frame(.working))
            it.app.receive(frame(.blocked))
            #expect(it.app.banner?.id != first)
            it.app.dismissBanner()
            #expect(it.app.banner == nil)
        }

        @Test func aNotificationIsPostedBehindOtherApps() async throws {
            let (it, posted) = try await ready()
            it.app.isInFront(false)
            it.app.receive(frame(.blocked))
            #expect(it.app.banner == nil)
            #expect(posted() == ["api needs input / one"])
        }

        @Test func theActiveSessionAlertsOnlyWhenNobodyIsLooking() async throws {
            let (it, posted) = try await ready()
            it.app.workspace?.openSession(testRef)
            it.app.receive(frame(.blocked))
            #expect(it.app.banner == nil)
            it.app.receive(frame(.working))
            it.app.isInFront(false)
            it.app.receive(frame(.blocked))
            #expect(posted() == ["api needs input / one"])
        }

        @Test func finishingAlertsOnlyWhenAsked() async throws {
            let (it, _) = try await ready()
            it.app.receive(frame(.done))
            #expect(it.app.banner == nil)
            it.app.settings.alertOnDone = true
            it.app.receive(frame(.working))
            it.app.receive(frame(.done))
            #expect(it.app.banner?.title == "api finished")
        }

        @Test func openingAnAlertShowsItsSession() async throws {
            let (it, _) = try await ready()
            it.app.receive(frame(.blocked))
            let key = try #require(it.app.banner?.key)
            await it.app.open(key)
            #expect(it.app.workspace?.active == testRef)
            #expect(it.app.banner == nil)
        }

        @Test func aSessionCanBeOpenedBeforeAnythingIsListed() async throws {
            let it = AppModelTests.Fixture()
            await it.app.launch()
            #expect(it.app.fleet?.rows.isEmpty == true)
            await it.app.open(SessionKey(serverID: "s1", target: "default", session: "api"))
            #expect(it.app.workspace?.active == testRef)
        }

        @Test func signingOutTakesTheBannerAway() async throws {
            let (it, _) = try await ready()
            it.app.receive(frame(.blocked))
            await it.app.signOut()
            #expect(it.app.banner == nil)
        }
    }
}
