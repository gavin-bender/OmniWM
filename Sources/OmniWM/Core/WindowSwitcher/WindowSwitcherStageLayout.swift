// SPDX-License-Identifier: GPL-2.0-only

import Foundation

/// The complete page fits inside the shield. No partially scrolled original
/// can escape a cutout. Use a consistent column count on the final page.
struct WindowSwitcherStageLayout {
    static let pageSize = 12
    let columns: Int
    let page: Range<Int>
    let frames: [CGRect]
    let margin: CGFloat
    let headerY: CGFloat
    let footerY: CGFloat
    let caption: CGFloat

    init(size: CGSize, count: Int, selected: Int, footer: Bool) {
        let width = size.width
        let height = size.height
        let start = max(0, min(selected, count - 1)) / Self.pageSize * Self.pageSize
        let end = min(start + Self.pageSize, count)
        page = start ..< end
        let capacity = min(Self.pageSize, count)
        let cols = switch capacity {
        case 0, 1: 1
        case 2: width >= height ? 2 : 1
        case 3, 4: 2
        case 5, 6: width >= height ? 3 : 2
        case 7 ... 9: 3
        default: width >= height ? 4 : 3
        }
        columns = cols
        let rows = max(1, (end - start + cols - 1) / cols)
        let side = width * (capacity <= 4 ? 0.123 : 0.064)
        let gap = min(66, width * (capacity <= 4 ? 0.034 : 0.024))
        let top = max(54, height * 0.102)
        let bottom = footer ? max(46, height * 0.082) : top * 0.6
        let line = min(48, max(30, height * 0.046))
        let rowGap = min(30, height * 0.024)
        margin = side
        headerY = height - top * 0.51
        footerY = bottom * 0.51
        caption = line
        let cellWidth = (width - 2 * side - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let rowHeight = (height - top - bottom + rowGap) / CGFloat(rows) - rowGap
        let faceHeight = max(1, min(rowHeight - line, cellWidth * 0.68))
        let cellHeight = faceHeight + line
        let w = min(cellWidth, faceHeight * 2.12)
        frames = (0 ..< end - start).map { index in
            let row = index / cols
            let n = min(cols, end - start - row * cols)
            let x = (width + gap - CGFloat(n) * (w + gap)) / 2 + CGFloat(index % cols) * (w + gap)
            let y = height - top - CGFloat(row) * (rowHeight + rowGap) - (rowHeight + cellHeight) / 2
            return CGRect(x: x.rounded(), y: y.rounded(), width: floor(w), height: floor(cellHeight))
        }
    }
}
