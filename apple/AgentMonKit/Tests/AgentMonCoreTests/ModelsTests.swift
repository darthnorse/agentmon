@testable import AgentMonCore
import Foundation
import Testing

private func decode<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

@Suite struct ModelsTests {
    @Test(arguments: SessionState.allCases)
    func decodesKnownStates(_ state: SessionState) throws {
        #expect(try decode("[\"\(state.rawValue)\"]") == [state])
    }

    @Test(arguments: ["\"\"", "\"garbage\"", "null", "7"])
    func anyOtherStateIsUnknown(_ json: String) throws {
        let frame: StateEventFrame = try decode(#"{"server":"s","target":"t","session":"x","state":\#(json)}"#)
        #expect(frame.state == .unknown)
    }

    @Test func missingStateIsUnknown() throws {
        let frame: StateEventFrame = try decode(#"{"server":"s","target":"t","session":"x"}"#)
        #expect(frame.state == .unknown)
        #expect(frame.key == SessionKey(serverID: "s", target: "t", session: "x"))
    }

    @Test func decodesASession() throws {
        let session: Session = try decode("""
        {"name":"api","server":"s1","target":"default","cwd":"/api","command":"claude","state":"blocked","sizedBy":2,
         "windows":[{"id":"@1","index":"0","name":"main","panes":[{"id":"%1","command":"claude","cwd":"/api","width":120,"height":40}]}]}
        """)
        #expect(session.state == .blocked)
        #expect(session.sizedBy == 2)
        #expect(session.windows[0].panes[0].size == GridSize(cols: 120, rows: 40))
    }

    @Test func decodesASessionFromAnOldAgent() throws {
        let session: Session = try decode("""
        {"name":"api","server":"s1","target":"default","cwd":"","command":"",
         "windows":[{"id":"@1","index":"0","name":"main","panes":[{"id":"%1","command":"bash","cwd":"/"}]}]}
        """)
        #expect(session.state == .unknown)
        #expect(session.sizedBy == nil)
        #expect(session.windows[0].panes[0].size == nil)
    }

    @Test func decodesWhatCanBeAConversation() throws {
        let session: Session = try decode("""
        {"name":"api","server":"s1","target":"default","cwd":"/","command":"claude","canConverse":true,"mode":"acceptEdits",
         "windows":[{"id":"@1","index":"0","name":"main","panes":[
          {"id":"%1","command":"agentmon-agent","cwd":"/","conversation":"claude"},
          {"id":"%2","command":"agentmon-agent","cwd":"/","conversation":"other"},
          {"id":"%3","command":"claude","cwd":"/"}]}]}
        """)
        #expect(session.canConverse == true)
        #expect(session.whyNot == nil)
        #expect(session.mode == "acceptEdits")
        #expect(session.windows[0].panes.map(\.conversation) == [.claude, nil, nil])
    }

    @Test func decodesWhyATerminalCannotBeAConversation() throws {
        let session: Session = try decode(#"{"name":"a","server":"s","target":"t","cwd":"","command":"","whyNot":"Send a message first"}"#)
        #expect(session.canConverse == nil)
        #expect(session.whyNot == "Send a message first")
    }

    @Test(arguments: [
        ("", nil), (#","conversations":[]"#, []), (#","conversations":["other"]"#, []),
        (#","conversations":["claude","other","codex"]"#, [.claude, .codex]),
    ] as [(String, [Provider]?)])
    func anAgentTooOldForConversationsIsNotOneWithoutPrograms(field: String, expected: [Provider]?) throws {
        let server: ServerSummary = try decode(#"{"id":"s1","name":"one","labels":[],"enabled":true\#(field)}"#)
        #expect(server.conversations == expected)
    }

    @Test func nullListsAreEmpty() throws {
        let session: Session = try decode(#"{"name":"a","server":"s","target":"t","cwd":"","command":"","windows":null}"#)
        #expect(session.windows.isEmpty)
    }

    @Test func decodesSignInAndUpload() throws {
        let info: SessionInfo = try decode(#"{"principalId":"p","username":"dev","displayName":"Dev","csrfToken":"c"}"#)
        #expect(info.csrfToken == "c")
        #expect(info.mustChangePassword == nil)
        #expect(try decode(#"{"path":"/tmp/a","size":3}"#) == UploadResponse(path: "/tmp/a"))
    }

    @Test func anImpossiblePaneSizeIsIgnored() {
        #expect(Pane(id: "%1", command: "a", cwd: "/", width: 1_000_000_000, height: 50).size == nil)
        #expect(Pane(id: "%1", command: "a", cwd: "/", width: 500, height: 50).size == GridSize(cols: 500, rows: 50))
    }
}
