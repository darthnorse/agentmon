@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

extension WorkspaceTests {
    @MainActor @Suite struct DraftTests {
        private func ref(_ number: Int, server: String = "s1") -> PaneRef {
            PaneRef(serverID: server, target: "default", paneID: "%\(number)")
        }

        private let file = IncomingFile(data: Data("x".utf8), name: "a.txt")

        private func ready(_ presentation: Presentation = .wide) throws -> WorkspaceTests.Fixture {
            let it = try WorkspaceTests.Fixture(presentation)
            it.hub.set("me", .json(me))
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"path":"/up/a.txt","size":1}"#, status: 201))
            it.settings.conversationPanes = [ref(3)]
            it.open(3, 1, 2)
            for number in 1...2 { it.connections[ref(number)]?.onEvent?(.open) }
            return it
        }

        private func typed(_ it: WorkspaceTests.Fixture, _ number: Int) -> String {
            String(decoding: it.connections[ref(number)]!.sent, as: UTF8.self)
        }

        @Test func sendWaitsForItsFiles() async throws {
            let it = try ready()
            #expect(Draft().message == nil)
            #expect(Draft(text: "look").message == "look")
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"error":"the upload timed out"}"#, status: 504))
            it.workspace.drafts[ref(3)] = Draft(text: "look")
            it.workspace.attach([file], to: ref(3))
            #expect(it.workspace.drafts[ref(3)]?.message == nil)
            let attachment = try #require(it.workspace.drafts[ref(3)]?.attachments.first)
            try await eventually { attachment.state == .failed("the upload timed out") }
            #expect(!it.workspace.canSend(ref(3)))
            #expect(it.workspace.drafts[ref(3)]?.text == "look")
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"path":"/up/a.txt","size":1}"#, status: 201))
            attachment.retry()
            try await eventually { it.workspace.drafts[ref(3)]?.message == "look /up/a.txt" }
        }

        @Test func filesGoToTheSessionsOwnServer() async throws {
            let it = try ready()
            it.hub.set("servers/s2/uploads?name=a.txt", .json(#"{"path":"/other","size":1}"#, status: 201))
            let elsewhere = ref(1, server: "s2")
            it.workspace.openSession(elsewhere)
            it.connections[elsewhere]?.onEvent?(.open)
            it.workspace.attach([file], to: elsewhere)
            try await eventually { it.connections[elsewhere]?.sent == Array("/other ".utf8) }
            #expect(typed(it, 1) == "")
        }

        @Test func aFileForTheTerminalHasItsPathTyped() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(2))
            #expect(it.workspace.typedFiles[ref(2)]?.count == 1)
            try await eventually { it.workspace.typedFiles[ref(2)] == nil }
            #expect(typed(it, 2) == "/up/a.txt ")
            #expect(it.workspace.drafts.isEmpty)
        }

        @Test func aPathGoesToItsOwnSessionOnceAnotherIsOnScreen() async throws {
            let it = try ready(.narrowSession)
            it.workspace.activate(ref(1))
            it.workspace.attach([file], to: ref(1))
            it.workspace.activate(ref(2))
            #expect(it.workspace.session(for: ref(1)).base.role == .warm)
            let attachment = try #require(it.workspace.typedFiles[ref(1)]?.first)
            try await eventually { attachment.path != nil || attachment.state == .failed("Not connected") }
            try await eventually { it.workspace.typedFiles[ref(1)] == nil }
            #expect(typed(it, 1) == "/up/a.txt ")
            #expect(typed(it, 2) == "")
        }

        /// Leaving a session that sent a size starts its connection anew.
        @Test func aPathIsNotLostWhileItsSessionReconnects() async throws {
            let it = try ready(.narrowSession)
            it.workspace.activate(ref(1))
            let session = try #require(it.workspace.terminal(for: ref(1)))
            session.reported(row(pane: GridSize(cols: 80, rows: 24)), requestedAt: Date())
            session.setWanted(GridSize(cols: 50, rows: 30))
            try await eventually { it.connections[ref(1)]?.log.last == "resize 50x30" }
            it.workspace.activate(ref(2))
            #expect(it.connections[ref(1)]?.log.last == "reconnect")
            it.workspace.attach([file], to: ref(1))
            let attachment = try #require(it.workspace.typedFiles[ref(1)]?.first)
            try await eventually { attachment.state == .failed("Not connected") || it.workspace.typedFiles[ref(1)] == nil }
            #expect(typed(it, 1) == "")
            it.connections[ref(1)]?.onEvent?(.open)
            attachment.retry()
            try await eventually { it.workspace.typedFiles[ref(1)] == nil }
            #expect(typed(it, 1) == "/up/a.txt ")
        }

        @Test func aRemovedFileIsNeitherTypedNorSent() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(2))
            let attachment = try #require(it.workspace.typedFiles[ref(2)]?.first)
            it.workspace.remove(attachment, from: ref(2))
            #expect(it.workspace.typedFiles[ref(2)] == nil)
            try await Task.sleep(for: .milliseconds(150))
            #expect(typed(it, 2) == "")
        }

        @Test func aFileIsNotTypedIntoANewSessionWithAnOldId() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(1))
            it.workspace.session(for: ref(1)).base.end()
            it.workspace.openSession(ref(1))
            #expect(it.workspace.typedFiles[ref(1)] == nil)
            it.connections[ref(1)]?.onEvent?(.open)
            try await Task.sleep(for: .milliseconds(150))
            #expect(typed(it, 1) == "")
        }

        @Test func closingASessionDropsWhatWasToBeTyped() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(1))
            it.workspace.close(ref(1))
            #expect(it.workspace.typedFiles[ref(1)] == nil)
        }

        @Test func aPathIsNotLostInTheBackground() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(1))
            let attachment = try #require(it.workspace.typedFiles[ref(1)]?.first)
            it.workspace.suspend()
            try await eventually { attachment.state == .failed("Not connected") }
            #expect(typed(it, 1) == "")
            it.workspace.resume()
            it.connections[ref(1)]?.onEvent?(.open)
            attachment.retry()
            try await eventually { it.workspace.typedFiles[ref(1)] == nil }
            #expect(typed(it, 1) == "/up/a.txt ")
        }

        @Test func theDraftOfAnEndedSessionGoesWithIt() throws {
            let it = try ready()
            it.workspace.drafts[ref(1)] = Draft(text: "for the old one")
            it.workspace.drafts[ref(2)] = Draft(text: "still here")
            it.workspace.session(for: ref(1)).base.end()
            it.workspace.close(ref(1))
            it.workspace.close(ref(2))
            #expect(it.workspace.drafts[ref(1)] == nil)
            #expect(it.workspace.drafts[ref(2)]?.text == "still here")
        }

        @Test func closingEverythingStopsUploads() async throws {
            let it = try ready()
            it.hub.set("servers/s1/uploads?name=a.txt", .init(status: 201, body: #"{"path":"/up/a.txt","size":1}"#, delay: 0.2))
            it.workspace.attach([file], to: ref(3))
            let attachment = try #require(it.workspace.drafts[ref(3)]?.attachments.first)
            try await eventually { attachment.state != .preparing }
            it.workspace.closeAll()
            try await Task.sleep(for: .milliseconds(400))
            #expect(attachment.path == nil)
            #expect(it.workspace.drafts.isEmpty)
        }

        @Test func pathsAreTypedInTheOrderGiven() async throws {
            let it = try ready()
            it.hub.set("servers/s1/uploads?name=slow.txt", .init(status: 201, body: #"{"path":"/up/slow.txt","size":1}"#, delay: 0.3))
            let slow = IncomingFile(data: Data("x".utf8), name: "slow.txt")
            let unreadable = IncomingFile(name: "b.txt") { throw AttachmentError.unreadable }
            it.workspace.attach([slow, unreadable, file], to: ref(1))
            try await eventually { it.workspace.typedFiles[ref(1)]?.map(\.name) == ["b.txt"] }
            #expect(typed(it, 1) == "/up/slow.txt /up/a.txt ")
        }
    }
}
