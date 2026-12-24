@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

extension AppModelTests {
    @MainActor @Suite struct ManageSessionsTests {
        private func ready() async throws -> AppModelTests.Fixture {
            let it = AppModelTests.Fixture()
            await it.app.launch()
            try await eventually { it.app.fleet?.rows.count == 1 }
            return it
        }

        private let created = #"{"name":"new","server":"s1","target":"default","cwd":"/","command":"bash","windows":[]}"#

        @Test func aCreatedSessionCanBeOpened() async throws {
            let it = try await ready()
            it.hub.set("servers/s1/sessions", listing([("api", "%1"), ("new", "%7")]))
            it.hub.set("POST servers/s1/sessions", .json(created))
            let key = try await it.app.createSession(serverID: "s1", name: "new", folder: " /srv/new ", command: "")
            #expect(it.app.workspace?.open == [])
            await it.app.open(key)
            #expect(it.app.workspace?.active == PaneRef(serverID: "s1", target: "default", paneID: "%7"))
            let post = try #require(it.hub.received.first { $0.method == "POST" && $0.url.hasSuffix("/sessions") })
            let body = try JSONDecoder().decode([String: String].self, from: Data(post.body.utf8))
            #expect(body == ["name": "new", "cwd": "/srv/new"])
        }

        @Test func theHubsReasonIsPassedOn() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(#"{"error":"no such directory: /srv/x"}"#, status: 400))
            await #expect(throws: HubError.rejected(status: 400, message: "no such directory: /srv/x")) {
                try await it.app.createSession(serverID: "s1", name: "new", folder: "/srv/x", command: "")
            }
            #expect(it.app.workspace?.open == [])
        }

        @Test func renamingShowsAtOnce() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions/rename?target=default", .json(created))
            it.hub.set("servers/s1/sessions", listing([("web", "%1")]))
            try await it.app.rename(row.key, to: "web")
            #expect(it.app.fleet?.row(for: testRef)?.session.name == "web")
            #expect(it.app.workspace?.open == [testRef])
        }

        @Test func killingClosesTheTab() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 500))
            await #expect(throws: HubError.self) { try await it.app.kill(row) }
            #expect(it.app.workspace?.open == [testRef])
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 404))
            it.hub.set("servers/s1/sessions", listing([]))
            try await it.app.kill(row)
            #expect(it.app.workspace?.open == [])
            #expect(it.app.fleet?.rows.isEmpty == true)
        }

        @Test(arguments: [true, false]) func killingDropsTheDraft(whileOpen: Bool) async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            it.app.workspace?.drafts[testRef] = Draft(text: "for the old one")
            if !whileOpen { it.app.workspace?.close(testRef) }
            it.hub.set("servers/s1/sessions/kill?target=default", .json("", status: 204))
            try await it.app.kill(try #require(it.app.fleet?.row(for: testRef)))
            #expect(it.app.workspace?.drafts.isEmpty == true)
        }

        @Test func anExpiredSignInWhileManagingAsksAgain() async throws {
            let it = try await ready()
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 401))
            await #expect(throws: HubError.unauthorized) {
                try await it.app.kill(try #require(it.app.fleet?.row(for: testRef)))
            }
            #expect(it.app.phase == .signedOut)
        }

        @Test func aNameUsedAgainOpensTheNewSession() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(#"{"name":"api","server":"s1","target":"default","cwd":"/","command":"bash","windows":[]}"#, status: 201))
            it.hub.set("servers/s1/sessions", listing([("api", "%8")]))
            await it.app.open(try await it.app.createSession(serverID: "s1", name: "api", folder: "", command: ""))
            #expect(it.app.workspace?.active?.paneID == "%8")
        }

        @Test func aSessionGoneBeforeTheAnswerStillLosesItsTab() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions", listing([]))
            await it.app.fleet?.refresh()
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 404))
            try await it.app.kill(row)
            #expect(it.app.workspace?.open == [])
        }
    }
}
