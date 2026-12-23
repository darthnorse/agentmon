import AgentMonCore
import Testing

@Suite struct HubAddressTests {
    @Test(arguments: [
        ("agentmon.example", "https://agentmon.example"),
        ("  agentmon.example \n", "https://agentmon.example"),
        ("https://agentmon.example/", "https://agentmon.example"),
        ("https://agentmon.example/login?x=1#y", "https://agentmon.example"),
        ("HTTPS://AgentMon.example", "https://agentmon.example"),
        ("agentmon.example:8443", "https://agentmon.example:8443"),
        ("https://user:secret@agentmon.example", "https://agentmon.example"),
        ("https://[fd00::1]:8443", "https://[fd00::1]:8443"),
    ])
    func accepts(_ input: String, _ expected: String) throws {
        #expect(try HubAddress(userInput: input, allowLocalHTTP: false).url.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "https://", "ftp://agentmon.example", "not a host"])
    func rejects(_ input: String) {
        #expect(throws: HubAddress.Problem.invalid) {
            try HubAddress(userInput: input, allowLocalHTTP: true)
        }
    }

    @Test func plainHTTPIsOnlyForLocalTesting() throws {
        #expect(throws: HubAddress.Problem.insecure) {
            try HubAddress(userInput: "http://agentmon.example", allowLocalHTTP: true)
        }
        #expect(throws: HubAddress.Problem.insecure) {
            try HubAddress(userInput: "http://localhost:18378", allowLocalHTTP: false)
        }
        for input in ["http://localhost:18378", "http://127.0.0.1:18378"] {
            #expect(try HubAddress(userInput: input, allowLocalHTTP: true).url.absoluteString == input)
        }
    }
}
