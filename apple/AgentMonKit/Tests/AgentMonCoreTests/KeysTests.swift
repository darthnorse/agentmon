import AgentMonCore
import Testing

@Suite struct KeysTests {
    @Test(arguments: [
        (.esc, [0x1b]), (.tab, [0x09]), (.shiftTab, [0x1b, 0x5b, 0x5a]), (.enter, [0x0d]), (.newline, [0x0a]),
    ] as [(TerminalKey, [UInt8])])
    func fixedKeys(_ key: TerminalKey, _ expected: [UInt8]) {
        #expect(bytes(for: key, applicationCursor: false) == expected)
        #expect(bytes(for: key, applicationCursor: true) == expected)
    }

    @Test(arguments: [(.up, 0x41), (.down, 0x42), (.right, 0x43), (.left, 0x44)] as [(TerminalKey, UInt8)])
    func arrowsFollowApplicationCursorMode(_ key: TerminalKey, _ letter: UInt8) {
        #expect(bytes(for: key, applicationCursor: false) == [0x1b, 0x5b, letter])
        #expect(bytes(for: key, applicationCursor: true) == [0x1b, 0x4f, letter])
    }

    @Test func controlKeys() {
        #expect(controlBytes(for: "c") == [0x03])
        #expect(controlBytes(for: "C") == [0x03])
        #expect(controlBytes(for: "d") == [0x04])
        #expect(controlBytes(for: "l") == [0x0c])
        #expect(controlBytes(for: "[") == [0x1b])
        #expect(controlBytes(for: "cX") == [0x03, 0x58])
        #expect(controlBytes(for: "") == [])
    }

    @Test func textWithNoControlFormIsSentAsIs() {
        #expect(controlBytes(for: "é") == [0xc3, 0xa9])
    }
}
