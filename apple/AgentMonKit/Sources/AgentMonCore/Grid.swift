import CoreGraphics

/// Balanced tiles: fill rows up to `maxColumns`, then even the columns out, so
/// four tiles make a 2 by 2 square rather than three and one.
public func gridShape(count: Int, maxColumns: Int) -> (columns: Int, rows: Int) {
    let count = max(1, count)
    let limit = max(1, maxColumns)
    let rows = (count + limit - 1) / limit
    return ((count + rows - 1) / rows, rows)
}

/// Whether there is room for several sessions at once. A phone on its side has
/// the width but not the height.
public func isWide(_ size: CGSize) -> Bool {
    min(size.width, size.height) >= 600
}

public struct TileLayout: Equatable, Sendable {
    public static let gap: CGFloat = 10

    public let columns: Int
    public let rows: Int
    public let tileSize: CGSize
    /// The tiles need more height than there is.
    public let scrolls: Bool

    /// From the top of the first row.
    public func bottom(ofTile index: Int) -> CGFloat {
        let row = CGFloat(index / columns)
        return (row + 1) * tileSize.height + row * Self.gap
    }
}

public func tileLayout(count: Int, in size: CGSize, maxColumns: Int, minTileHeight: CGFloat) -> TileLayout {
    var limit = maxColumns
    // Side by side, two tiles this narrow would each have too few columns of text.
    if size.width < 700 { limit = min(limit, count <= 2 ? 1 : 2) }
    let (columns, rows) = gridShape(count: count, maxColumns: limit)

    func share(_ length: CGFloat, _ parts: Int) -> CGFloat {
        ((length - TileLayout.gap * CGFloat(parts - 1)) / CGFloat(parts)).rounded(.down)
    }
    let height = share(size.height, rows)
    return TileLayout(
        columns: columns, rows: rows,
        tileSize: CGSize(width: max(0, share(size.width, columns)), height: max(height, minTileHeight)),
        scrolls: height < minTileHeight)
}
