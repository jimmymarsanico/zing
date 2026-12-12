import CoreGraphics
import Foundation

/// Input for one grid section.
struct GridSectionSpec {
    /// Section header text; nil for no header.
    var title: String?
    /// Width / height of each item, in order.
    var aspects: [Double]
    /// Show at most this many rows (Recents is capped at two).
    var maxRows: Int?
    /// Leave a trailing partial row out. Used while more pages can still
    /// arrive, so the grid never reflows when they do.
    var hidesIncompleteLastRow = false
    /// Overrides the default row height (Favorites and Recents use shorter
    /// rows so that more of them fit above Trending).
    var rowHeight: CGFloat?
}

struct GridPosition: Hashable {
    var section: Int
    var item: Int
}

/// The computed geometry of the whole grid, plus the keyboard-navigation
/// arithmetic that depends on it.
struct GridGeometry {
    struct Row {
        let section: Int
        let items: Range<Int>
        let minY: CGFloat
        let height: CGFloat
    }

    var itemFrames: [[CGRect]] = []
    var headerFrames: [CGRect?] = []
    var rows: [Row] = []
    var contentHeight: CGFloat = 0

    var isEmpty: Bool { rows.isEmpty }
    var first: GridPosition? { rows.first.map { GridPosition(section: $0.section, item: $0.items.lowerBound) } }
    var last: GridPosition? { rows.last.map { GridPosition(section: $0.section, item: $0.items.upperBound - 1) } }

    func displayedCount(in section: Int) -> Int {
        itemFrames.indices.contains(section) ? itemFrames[section].count : 0
    }

    func contains(_ position: GridPosition) -> Bool {
        position.item >= 0 && position.item < displayedCount(in: position.section)
    }

    func frame(at position: GridPosition) -> CGRect? {
        contains(position) ? itemFrames[position.section][position.item] : nil
    }

    func rowIndex(of position: GridPosition) -> Int? {
        rows.firstIndex { $0.section == position.section && $0.items.contains(position.item) }
    }

    /// The next or previous item in reading order, crossing rows and sections.
    func horizontalNeighbor(of position: GridPosition, forward: Bool) -> GridPosition? {
        guard let rowIndex = rowIndex(of: position) else { return first }
        let row = rows[rowIndex]
        if forward {
            if position.item + 1 < row.items.upperBound {
                return GridPosition(section: position.section, item: position.item + 1)
            }
            guard rowIndex + 1 < rows.count else { return nil }
            let next = rows[rowIndex + 1]
            return GridPosition(section: next.section, item: next.items.lowerBound)
        } else {
            if position.item - 1 >= row.items.lowerBound {
                return GridPosition(section: position.section, item: position.item - 1)
            }
            guard rowIndex > 0 else { return nil }
            let previous = rows[rowIndex - 1]
            return GridPosition(section: previous.section, item: previous.items.upperBound - 1)
        }
    }

    /// The item `rowDelta` rows away that sits under (or nearest to) `x`.
    /// Returns nil when there is no such row.
    func verticalNeighbor(of position: GridPosition, rowDelta: Int, preferredX x: CGFloat) -> GridPosition? {
        guard let rowIndex = rowIndex(of: position) else { return first }
        let target = rowIndex + rowDelta
        guard rows.indices.contains(target) else { return nil }
        let row = rows[target]
        var best = row.items.lowerBound
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for item in row.items {
            let frame = itemFrames[row.section][item]
            let distance = x < frame.minX ? frame.minX - x : (x > frame.maxX ? x - frame.maxX : 0)
            if distance < bestDistance {
                bestDistance = distance
                best = item
            }
        }
        return GridPosition(section: row.section, item: best)
    }

    /// Rows whose vertical extent touches `rect`.
    func rows(intersecting rect: CGRect) -> ArraySlice<Row> {
        guard !rows.isEmpty else { return [] }
        // Rows are sorted by minY: binary-search the first candidate.
        var low = 0
        var high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].minY + rows[mid].height < rect.minY { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end < rows.count, rows[end].minY <= rect.maxY { end += 1 }
        return rows[low..<end]
    }
}

/// Justified rows: every row spans the full width, every GIF keeps its own
/// aspect ratio, and row heights stay close to the target.
enum JustifiedLayout {
    struct Metrics {
        var rowHeight: CGFloat = 124
        var spacing: CGFloat = 8
        var insets = CGSize(width: 14, height: 10)
        var headerHeight: CGFloat = 26
        var sectionGap: CGFloat = 6
        /// A row may shrink or grow this much to fill the width.
        var minScale: CGFloat = 0.78
        var maxScale: CGFloat = 1.3
    }

    static func compute(sections: [GridSectionSpec], width: CGFloat, metrics: Metrics = Metrics()) -> GridGeometry {
        var geometry = GridGeometry()
        let available = max(width - metrics.insets.width * 2, 50)
        var y = metrics.insets.height

        let defaults = metrics
        for (sectionIndex, section) in sections.enumerated() {
            var metrics = defaults
            if let rowHeight = section.rowHeight { metrics.rowHeight = rowHeight }
            var frames: [CGRect] = []
            if section.aspects.isEmpty {
                geometry.itemFrames.append([])
                geometry.headerFrames.append(nil)
                continue
            }
            if section.title != nil {
                geometry.headerFrames.append(CGRect(x: metrics.insets.width, y: y,
                                                    width: available, height: metrics.headerHeight))
                y += metrics.headerHeight
            } else {
                geometry.headerFrames.append(nil)
            }

            var rowStart = 0
            var rowCount = 0
            let count = section.aspects.count
            while rowStart < count {
                if let maxRows = section.maxRows, rowCount >= maxRows { break }

                // Take items until the row is full at the target height.
                var end = rowStart
                var aspectSum = 0.0
                var isFull = false
                while end < count {
                    aspectSum += section.aspects[end]
                    end += 1
                    let natural = CGFloat(aspectSum) * metrics.rowHeight + metrics.spacing * CGFloat(end - rowStart - 1)
                    if natural >= available {
                        isFull = true
                        break
                    }
                }

                var height = metrics.rowHeight
                if isFull {
                    func fitted(_ end: Int, _ sum: Double) -> CGFloat {
                        (available - metrics.spacing * CGFloat(end - rowStart - 1)) / CGFloat(sum)
                    }
                    height = fitted(end, aspectSum)
                    // If squeezing the last item in makes the row too short,
                    // see whether leaving it for the next row is closer.
                    if end - rowStart > 1 {
                        let withoutSum = aspectSum - section.aspects[end - 1]
                        let without = fitted(end - 1, withoutSum)
                        let deviation = abs(height - metrics.rowHeight)
                        if abs(without - metrics.rowHeight) < deviation,
                           without <= metrics.rowHeight * metrics.maxScale {
                            end -= 1
                            aspectSum = withoutSum
                            height = without
                        }
                    }
                    height = min(max(height, metrics.rowHeight * metrics.minScale),
                                 metrics.rowHeight * metrics.maxScale)
                } else if section.hidesIncompleteLastRow, rowCount > 0 {
                    break
                }

                // Place the row. A full row is stretched to end exactly at the
                // right edge; a partial one stays left-aligned at target height.
                var x = metrics.insets.width
                let rowRight = metrics.insets.width + available
                for index in rowStart..<end {
                    var itemWidth = (CGFloat(section.aspects[index]) * height).rounded()
                    if isFull && index == end - 1 { itemWidth = rowRight - x }
                    itemWidth = max(min(itemWidth, rowRight - x), 1)
                    frames.append(CGRect(x: x, y: y, width: itemWidth, height: height.rounded()))
                    x += itemWidth + metrics.spacing
                }
                geometry.rows.append(GridGeometry.Row(section: sectionIndex, items: rowStart..<end,
                                                      minY: y, height: height.rounded()))
                y += height.rounded() + metrics.spacing
                rowStart = end
                rowCount += 1
            }
            if rowCount > 0 { y += metrics.sectionGap }
            geometry.itemFrames.append(frames)
        }
        geometry.contentHeight = geometry.rows.isEmpty ? 0 : y - metrics.spacing + metrics.insets.height
        return geometry
    }
}
