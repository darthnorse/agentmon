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

        private func ready() throws -> WorkspaceTests.Fixture {
            let it = try WorkspaceTests.Fixture()
            it.hub.set("me", .json(#"{"principalId":"p","username":"dev","displayName":"Dev","csrfToken":"c"}"#))
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"path":"/up/a.txt","size":1}"#, status: 201))
            it.open(1, 2)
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
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.attach([file], to: ref(1), typed: false)
            #expect(it.workspace.drafts[ref(1)]?.message == nil)
            let attachment = try #require(it.workspace.drafts[ref(1)]?.attachments.first)
            try await eventually { attachment.state == .failed("the upload timed out") }
            it.workspace.sendDraft(ref(1))
            #expect(typed(it, 1) == "")
            #expect(it.workspace.drafts[ref(1)]?.text == "look")
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"path":"/up/a.txt","size":1}"#, status: 201))
            attachment.retry()
            try await eventually { it.workspace.drafts[ref(1)]?.message == "look /up/a.txt" }
        }

        @Test func aDraftIsClearedOnlyOnceSent() async throws {
            let it = try ready()
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.attach([file], to: ref(1), typed: false)
            try await eventually { it.workspace.drafts[ref(1)]?.message != nil }
            #expect(it.workspace.drafts[ref(2)] == nil)
            it.connections[ref(1)]?.onEvent?(.dropped)
            it.workspace.sendDraft(ref(1))
            #expect(it.workspace.drafts[ref(1)]?.message == "look /up/a.txt")
            #expect(typed(it, 1) == "")
            it.connections[ref(1)]?.onEvent?(.open)
            it.workspace.sendDraft(ref(1))
            #expect(it.workspace.drafts[ref(1)] == nil)
            #expect(typed(it, 1) == "look /up/a.txt\r")
        }

        @Test func filesGoToTheSessionsOwnServer() async throws {
            let it = try ready()
            it.hub.set("servers/s2/uploads?name=a.txt", .json(#"{"path":"/other","size":1}"#, status: 201))
            it.workspace.attach([file], to: ref(1, server: "s2"), typed: false)
            try await eventually { it.workspace.drafts[ref(1, server: "s2")]?.message == "/other" }
        }

        @Test func aFileForTheTerminalHasItsPathTyped() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(2), typed: true)
            #expect(it.workspace.typedFiles[ref(2)]?.count == 1)
            try await eventually { it.workspace.typedFiles[ref(2)] == nil }
            #expect(typed(it, 2) == "/up/a.txt ")
            #expect(it.workspace.drafts.isEmpty)
        }

        @Test func aRemovedFileIsNeitherTypedNorSent() async throws {
            let it = try ready()
            it.workspace.attach([file], to: ref(2), typed: true)
            let attachment = try #require(it.workspace.typedFiles[ref(2)]?.first)
            it.workspace.remove(attachment, from: ref(2))
            #expect(it.workspace.typedFiles[ref(2)] == nil)
            try await Task.sleep(for: .milliseconds(150))
            #expect(typed(it, 2) == "")
        }
    }
}
