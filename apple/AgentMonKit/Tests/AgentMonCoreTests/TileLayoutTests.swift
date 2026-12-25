@testable import AgentMonCore
import CoreGraphics
import Testing

@Suite struct TileLayoutTests {
    private func layout(_ count: Int, _ width: CGFloat, _ height: CGFloat, columns: Int = 3) -> TileLayout {
        tileLayout(count: count, in: CGSize(width: width, height: height), maxColumns: columns, minTileHeight: 230)
    }

    @Test(arguments: [(1194, 834), (669, 951), (1440, 900), (600, 600)])
    func roomForSeveral(_ width: Int, _ height: Int) {
        #expect(isWide(CGSize(width: width, height: height)))
    }

    @Test(arguments: [(466, 678), (956, 440), (402, 874)])
    func roomForOne(_ width: Int, _ height: Int) {
        #expect(!isWide(CGSize(width: width, height: height)))
    }

    @Test func fourMakeASquare() {
        let it = layout(4, 1194, 834)
        #expect(it.columns == 2 && it.rows == 2 && !it.scrolls)
        #expect(it.tileSize == CGSize(width: 592, height: 412))
    }

    @Test func aNarrowerSpaceStacksTwo() {
        #expect(layout(1, 669, 951).columns == 1)
        #expect(layout(2, 669, 951).columns == 1)
        #expect(layout(2, 669, 951).rows == 2)
        #expect(layout(3, 669, 951).columns == 2)
        #expect(layout(5, 669, 951).rows == 3)
        #expect(layout(4, 669, 951, columns: 1).columns == 1)
    }

    @Test func tilesNeverGetTooShort() {
        let it = layout(10, 1194, 600)
        #expect(it.rows == 4 && it.scrolls)
        #expect(it.tileSize.height == 230)
        #expect(!layout(6, 1194, 834).scrolls)
    }

    @Test func theBottomOfATile() {
        let layout = tileLayout(count: 5, in: CGSize(width: 950, height: 708), maxColumns: 3, minTileHeight: 100)
        #expect(layout.tileSize.height == 349)
        #expect((0..<5).map(layout.bottom) == [349, 349, 349, 708, 708])
    }
}
