import Foundation
import Testing

@testable import AgentMonUI

struct TabBarTests {
    @Test func theActiveTabIsAlwaysInView() {
        let widths: [CGFloat] = [90, 60, 270, 90, 120, 200, 40]
        for active in widths.indices {
            let left = widths[..<active].reduce(0, +) - hiddenTabs(widths, active: active, in: 270)
            #expect(left >= 0 && left + widths[active] <= 270, "\(active)")
        }
        #expect(hiddenTabs(widths, active: 0, in: 270) == 0)
        #expect(hiddenTabs(widths, active: 3, in: 270) == 330, "in the middle")
        #expect(hiddenTabs(widths, active: 6, in: 270) == 600, "no gap after the last")
    }

    @Test func tabsThatFitStartAtTheLeft() {
        #expect(hiddenTabs([90, 90], active: 1, in: 270) == 0)
        #expect(hiddenTabs([], active: nil, in: 270) == 0)
    }
}
