import AgentMonCore
import Testing

@Suite struct GridTests {
    @Test(arguments: [
        (1, 3, 1, 1), (2, 3, 2, 1), (3, 3, 3, 1), (4, 3, 2, 2), (5, 3, 3, 2), (6, 3, 3, 2),
        (3, 2, 2, 2), (4, 2, 2, 2), (5, 2, 2, 3), (6, 2, 2, 3),
        (1, 1, 1, 1), (3, 1, 1, 3), (4, 4, 4, 1), (6, 4, 3, 2), (0, 3, 1, 1), (3, 0, 1, 3),
    ])
    func shape(count: Int, maxColumns: Int, columns: Int, rows: Int) {
        let shape = gridShape(count: count, maxColumns: maxColumns)
        #expect(shape.columns == columns)
        #expect(shape.rows == rows)
    }
}
