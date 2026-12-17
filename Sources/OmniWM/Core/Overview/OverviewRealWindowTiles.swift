// SPDX-License-Identifier: GPL-2.0-only

import AppKit

struct OverviewRealWindowTile {
    let handle: WindowHandle
    let frame: CGRect
    let clip: CGRect
}

extension OverviewLayout {
    /// Size the window in the workspace, before applying any scrolling.
    /// Only the aperture is clipped by the fixed search bar and display.
    func realWindowTiles(in bounds: CGRect) -> [OverviewRealWindowTile] {
        var viewport = bounds
        if !searchBarFrame.isEmpty {
            viewport.size.height = max(0, min(bounds.maxY, searchBarFrame.minY) - bounds.minY)
        }
        viewport = viewport.offsetBy(dx: 0, dy: scrollOffset)
        var tiles: [OverviewRealWindowTile] = []
        for section in workspaceSections where section.ribbonFrame.isEmpty || section.ribbonFrame.intersects(viewport) {
            var obstacles = overflowPills(for: section).map(\.frame) + tabControls(for: section).map(\.frame)

            // Cards are drawn back to front. A cutout in the entire panel
            // would also punch through a floating card drawn above this one.
            for item in section.windows.reversed() where item.isDisplayed {
                let card = item.overviewFrame
                let clip = section.clipFrame(for: item)
                let visible = clip.isEmpty ? card : card.intersection(clip)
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
                let frame = tile.insetBy(dx: 4, dy: 4)
                let aperture = frame.intersection(viewport)
                guard aperture.width >= 8, aperture.height >= 8 else { continue }
                tiles.append(OverviewRealWindowTile(handle: item.handle,
                                                    frame: frame.offsetBy(dx: 0, dy: -scrollOffset),
                                                    clip: aperture.offsetBy(dx: 0, dy: -scrollOffset)))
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
