/// Balanced tiles: fill rows up to `maxColumns`, then even the columns out, so
/// four tiles make a 2 by 2 square rather than three and one.
public func gridShape(count: Int, maxColumns: Int) -> (columns: Int, rows: Int) {
    let count = max(1, count)
    let limit = max(1, maxColumns)
    let rows = (count + limit - 1) / limit
    return ((count + rows - 1) / rows, rows)
}
