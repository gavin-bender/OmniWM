// SPDX-License-Identifier: GPL-2.0-only

import AppKit

extension OverviewLayout {
    /// All clipping and occlusion checks use content coordinates. Only the
    /// final tiles move into the viewport, matching windowHit(at:).
    func realWindowTiles(in bounds: CGRect) -> [(WindowHandle, CGRect)] {
        let viewport = bounds.offsetBy(dx: 0, dy: scrollOffset)
        let search = searchBarFrame.offsetBy(dx: 0, dy: scrollOffset)
        var tiles: [(WindowHandle, CGRect)] = []
        for section in workspaceSections where section.ribbonFrame.isEmpty || section.ribbonFrame.intersects(viewport) {
            var obstacles = overflowPills(for: section).map(\.frame) + tabControls(for: section).map(\.frame)
            if !search.isEmpty { obstacles.append(search) }

            // Cards are drawn back to front. A cutout in the entire panel
            // would also punch through a floating card drawn above this one.
            for item in section.windows.reversed() where item.isDisplayed {
                let card = item.overviewFrame
                let clip = section.clipFrame(for: item)
                let visible = card.intersection(clip.isEmpty ? viewport : clip.intersection(viewport))
                guard !visible.isEmpty else { continue }
                defer { obstacles.append(visible) }
                guard item.matchesSearch, !item.isNativeFullscreen else { continue }

                // Leave room for the expanded hover caption and close control.
                let bottom = max(visible.minY, card.minY + 40)
                let top = min(visible.maxY, item.closeButtonFrame.minY)
                guard top - bottom >= 32, visible.width >= 32 else { continue }
                var tile = CGRect(x: visible.minX, y: bottom, width: visible.width, height: top - bottom)
                for obstacle in obstacles where tile.intersects(obstacle) {
                    tile = Self.largestRemainder(of: tile, around: obstacle)
                }
                guard tile.width >= 32, tile.height >= 32 else { continue }
                tiles.append((item.handle, tile.insetBy(dx: 4, dy: 4).offsetBy(dx: 0, dy: -scrollOffset)))
            }
        }
        return tiles
    }

    private static func largestRemainder(of tile: CGRect, around obstacle: CGRect) -> CGRect {
        let cut = tile.intersection(obstacle)
        let candidates = [
            tile.divided(atDistance: cut.minX - tile.minX, from: .minXEdge).slice,
            tile.divided(atDistance: tile.maxX - cut.maxX, from: .maxXEdge).slice,
            tile.divided(atDistance: cut.minY - tile.minY, from: .minYEdge).slice,
            tile.divided(atDistance: tile.maxY - cut.maxY, from: .maxYEdge).slice
        ]
        return candidates.filter { $0.width >= 32 && $0.height >= 32 }
            .max { $0.width * $0.height < $1.width * $1.height } ?? .null
    }
}
