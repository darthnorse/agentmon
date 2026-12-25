import Testing

@testable import AgentMonUI

@MainActor @Suite struct WindowClicksTests {
    /// A search that doubles its work at each level would freeze the app at the depth of a
    /// real window.
    @Test func aViewDeepInsideIsFoundInOneVisitEach() {
        let views = (0...20).map { _ in PlatformView() }
        for (outer, inner) in zip(views, views.dropFirst()) { outer.addSubview(inner) }
        var visits = 0
        let found = views[0].firstView {
            visits += 1
            return $0 === views.last
        }
        #expect(found === views.last)
        #expect(visits == views.count)
    }
}
