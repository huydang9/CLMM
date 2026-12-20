import CoreGraphics
import Foundation

/// Treemap geometry for the Space Map: the squarified layout from "Squarified Treemaps" (Bruls, Huijing and van Wijk,
/// 2000) over one level of weights. Rectangles carry the caller's IDs; there is no UI here.
enum SpaceLayout {
    /// Tiles `rect` with one rectangle per item, each with an area in proportion to its weight.
    ///
    /// - Items whose weight is not a finite number above zero get no rectangle.
    /// - Items are placed heaviest first, equal weights by ascending `id`, so the result never depends on input order.
    /// - The rectangles tile `rect` exactly: the last one of each row, and the last row, take up rounding leftovers.
    static func layout(items: [(id: Int64, weight: Double)], in rect: CGRect) -> [(id: Int64, rect: CGRect)] {
        let bounds = rect.standardized
        guard bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return [] }
        let ordered = items.filter { $0.weight.isFinite && $0.weight > 0 }
            .sorted { $0.weight == $1.weight ? $0.id < $1.id : $0.weight > $1.weight }
        guard let heaviest = ordered.first?.weight else { return [] }

        // Relative to the heaviest item, so adding up huge weights can't overflow.
        let relative = ordered.map { $0.weight / heaviest }
        let scale = Double(bounds.width) * Double(bounds.height) / relative.reduce(0, +)
        let areas = relative.map { $0 * scale }
        let ids = ordered.map(\.id)

        var free = Free(x: Double(bounds.minX), y: Double(bounds.minY), width: Double(bounds.width), height: Double(bounds.height))
        var placed: [(id: Int64, rect: CGRect)] = []
        placed.reserveCapacity(ordered.count)
        var row: Range<Int> = 0 ..< 0

        for index in areas.indices {
            let side = free.shortSide
            // Add the next item to the row while that keeps the row's most elongated rectangle at least as square.
            if row.isEmpty || worstRatio(of: areas[row.lowerBound ... index], side: side) <= worstRatio(of: areas[row], side: side) {
                row = row.lowerBound ..< index + 1
                continue
            }
            placed += free.place(row, areas: areas, ids: ids, isLast: false)
            row = index ..< index + 1
        }
        if !row.isEmpty { placed += free.place(row, areas: areas, ids: ids, isLast: true) }
        return placed
    }

    /// How far the most elongated rectangle of a row laid along `side` is from a square: 1 is square, larger is
    /// thinner. Infinite for an empty row or a degenerate side.
    static func worstRatio(of row: ArraySlice<Double>, side: Double) -> Double {
        guard side > 0, let smallest = row.min(), let largest = row.max(), smallest > 0 else { return .infinity }
        let total = row.reduce(0, +)
        let sideSquared = side * side, totalSquared = total * total
        let ratio = max(sideSquared * largest / totalSquared, totalSquared / (sideSquared * smallest))
        return ratio.isFinite ? ratio : .infinity
    }

    /// The part of the rectangle not yet covered. Rows go along its shorter side, so it shrinks along its longer one.
    private struct Free {
        var x, y, width, height: Double

        var shortSide: Double { min(width, height) }

        /// Lays `row` along the short side and removes the strip it fills. The last row fills what is left exactly.
        mutating func place(_ row: Range<Int>, areas: [Double], ids: [Int64], isLast: Bool) -> [(id: Int64, rect: CGRect)] {
            let alongWidth = width < height // a strip across the top; otherwise a column on the left
            let side = alongWidth ? width : height
            let length = alongWidth ? height : width
            let rowArea = areas[row].reduce(0, +)
            var thickness = side > 0 ? rowArea / side : 0
            if isLast || !thickness.isFinite || thickness > length { thickness = length }
            thickness = max(0, thickness)

            var result: [(id: Int64, rect: CGRect)] = []
            var offset = 0.0
            for index in row {
                var extent = thickness > 0 ? areas[index] / thickness : 0
                if index == row.upperBound - 1 || !extent.isFinite || offset + extent > side { extent = side - offset }
                extent = max(0, extent)
                let rect = alongWidth
                    ? CGRect(x: x + offset, y: y, width: extent, height: thickness)
                    : CGRect(x: x, y: y + offset, width: thickness, height: extent)
                result.append((id: ids[index], rect: rect))
                offset += extent
            }
            if alongWidth {
                y += thickness
                height = max(0, height - thickness)
            } else {
                x += thickness
                width = max(0, width - thickness)
            }
            return result
        }
    }
}
