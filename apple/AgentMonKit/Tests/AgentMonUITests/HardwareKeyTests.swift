import SwiftUI
import Testing

@testable import AgentMonUI

@Suite struct HardwareKeyTests {
    private func command(_ characters: String, digit: Int? = nil, _ modifiers: EventModifiers = []) -> AppCommand? {
        appCommand(digit: digit, characters: characters, modifiers: modifiers)
    }

    @Test func returnKeys() {
        #expect(command("\r", .shift) == .newline)
        #expect(command("\r", [.shift, .capsLock]) == .newline)
        #expect(command("\r") == nil)
        #expect(command("\r", .control) == nil)
        #expect(command("\r", .option) == nil)
        #expect(command("\r", [.shift, .command]) == nil)
    }

    @Test func optionDigitsPickTilesOnAnyLayout() {
        #expect(command("1", digit: 1, .option) == .selectTile(1))
        #expect(command("&", digit: 1, .option) == .selectTile(1))
        #expect(command("9", digit: 9, .option) == .selectTile(9))
        #expect(command("1", digit: 1, [.option, .shift]) == nil)
        #expect(command("1", digit: 1) == nil)
        #expect(command("1", digit: 1, .command) == nil)
    }

    @Test func commandKeys() {
        #expect(command(".", .command) == .esc)
        #expect(command("c", .command) == .copy)
        #expect(command("v", .command) == .paste)
        #expect(command("c", .control) == nil)
        #expect(command("c") == nil)
        #expect(command("v", [.command, .shift]) == nil)
    }

    @Test func textFieldsKeepKeysWithoutCommand() {
        #expect(AppCommand.selectTile(2).belongsToTextFields)
        #expect(AppCommand.newline.belongsToTextFields)
        #expect(!AppCommand.esc.belongsToTextFields)
    }

    @Test func macKeyCodesForTheDigitRow() {
        #expect([18, 19, 20, 21, 23, 22, 26, 28, 25].map(digit(macKeyCode:)) == Array(1...9))
        #expect(digit(macKeyCode: 29) == nil)
        #expect(digit(macKeyCode: 0) == nil)
    }
}
