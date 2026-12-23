import CoreGraphics
import Testing

@testable import AgentMonUI

@Suite struct KeyboardLiftTests {
    private let phone = CGRect(x: 0, y: 100, width: 400, height: 700)

    @Test func noKeyboard() {
        #expect(keyboardLift(container: phone, keyboard: nil) == 0)
    }

    @Test func coversTheBottom() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 500, width: 400, height: 300)) == 300)
    }

    @Test func aContainerAboveTheScreenEdgeLiftsOnlyByTheOverlap() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 500, width: 400, height: 350)) == 300)
    }

    @Test(arguments: [
        CGRect(x: 0, y: 300, width: 400, height: 300),
        CGRect(x: 50, y: 500, width: 320, height: 300),
        CGRect(x: 1000, y: 500, width: 400, height: 300),
    ])
    func aFloatingKeyboardOrOneOnAnotherScreenDoesNotLift(_ keyboard: CGRect) {
        #expect(keyboardLift(container: phone, keyboard: keyboard) == 0)
    }

    @Test func aLateShowWithAnOffScreenFrameDoesNotLift() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 800, width: 400, height: 300)) == 0)
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 850, width: 400, height: 300)) == 0)
        #expect(keyboardLift(container: phone, keyboard: .zero) == 0)
    }

    @Test func neverLiftsTheContentOffTheTop() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 0, width: 400, height: 800)) == 700)
    }
}
