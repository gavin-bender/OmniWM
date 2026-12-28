// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

/// Requested content size before temporary compression. Hidden branches take no space.
struct AdaptiveMeasure {
    var size: CGSize
    // The minimum preserves app constraints. The reservation also protects manual requests.
    var minimum = CGSize.zero
    var reserved = CGSize.zero
    var dividerRatio: CGFloat?

    func joined(_ other: Self, along axis: DwindleOrientation, gap: CGFloat) -> Self {
        if size == .zero { return other }
        if other.size == .zero { return self }
        let horizontal = axis == .horizontal
        func combine(_ a: CGSize, _ b: CGSize) -> CGSize {
            CGSize(
                width: horizontal ? a.width + b.width + gap : max(a.width, b.width),
                height: horizontal ? max(a.height, b.height) : a.height + b.height + gap
            )
        }
        return Self(
            size: combine(size, other.size),
            minimum: combine(minimum, other.minimum),
            reserved: combine(reserved, other.reserved)
        )
    }
}

extension DwindleLayoutEngine {
    func measureAdaptive(
        _ node: DwindleNode, excluding hidden: Set<WindowToken>, settings: DwindleSettings
    ) -> AdaptiveMeasure {
        let measure: AdaptiveMeasure
        if let tile = node.tile, let member = visibleMember(in: tile, excluding: hidden) {
            let limits = constraints(for: member.token)
            let minimum = minimumSize(for: tile, excluding: hidden)
            let width = limits.clampWidth(member.requestedWidth ?? settings.adaptiveWindowSize.width)
            let height = limits.clampHeight(member.requestedHeight ?? settings.adaptiveWindowSize.height)
            let rail = tile.members.count(where: { !hidden.contains($0.token) }) > 1 ? tabRailWidth : 0
            let size = CGSize(width: max(minimum.width, width + rail), height: max(minimum.height, height))
            measure = AdaptiveMeasure(
                size: size,
                minimum: minimum,
                reserved: CGSize(
                    width: member.requestedWidth == nil ? minimum.width : size.width,
                    height: member.requestedHeight == nil ? minimum.height : size.height
                )
            )
        } else if let axis = node.splitOrientation, let first = node.firstChild(), let second = node.secondChild() {
            let a = measureAdaptive(first, excluding: hidden, settings: settings)
            let b = measureAdaptive(second, excluding: hidden, settings: settings)
            measure = a.joined(b, along: axis, gap: settings.innerGap)
        } else {
            measure = AdaptiveMeasure(size: .zero)
        }
        node.adaptiveMeasure = measure
        return measure
    }

    /// Evaluate candidates without modifying the tree. This runs on admission only.
    func adaptiveInsertion(
        in state: DwindleWorkspaceState, near selected: DwindleNode, token: WindowToken
    ) -> (DwindleNode, Direction)? {
        guard let bounds = state.adaptiveBounds, state.tabbedMembers == nil else { return nil }
        let limits = constraints(for: token)
        let added = AdaptiveMeasure(size: CGSize(
            width: limits.clampWidth(settings.adaptiveWindowSize.width),
            height: limits.clampHeight(settings.adaptiveWindowSize.height)
        ))
        let gap = settings.innerGap
        let current = measureAdaptive(state.root, excluding: state.excludedTokens, settings: settings)
        // Permit the small reduction needed for gaps and system UI.
        let widthLimit = max(current.size.width, bounds.width / AdaptiveSizing.minimumFitFraction)
        let heightLimit = max(current.size.height, bounds.height / AdaptiveSizing.minimumFitFraction)
        let origin = selected.cachedFrame ?? bounds
        var best: (node: DwindleNode, direction: Direction, distance: CGFloat)?
        for leaf in state.root.collectAllLeaves() {
            guard let existing = leaf.adaptiveMeasure, existing.size != .zero else { continue }
            let frame = leaf.cachedFrame ?? origin
            let distance = leaf === selected ? 0 : max(1, hypot(frame.midX - origin.midX, frame.midY - origin.midY))
            if let best, best.distance <= distance { continue }
            for direction in [Direction.right, .down] {
                var candidate = existing.joined(added, along: direction.dwindleOrientation, gap: gap)
                var child = leaf
                while let parent = child.parent, let axis = parent.splitOrientation {
                    let sibling = child.isFirstChild(of: parent) ? parent.secondChild() : parent.firstChild()
                    if let other = sibling?.adaptiveMeasure {
                        candidate = candidate.joined(other, along: axis, gap: gap)
                    }
                    child = parent
                }
                if candidate.size.width <= widthLimit, candidate.size.height <= heightLimit {
                    if leaf === selected { return (leaf, direction) }
                    best = (leaf, direction, distance)
                    break
                }
            }
        }
        return best.map { ($0.node, $0.direction) }
    }

    /// The cross axis can be shorter than its sibling. Place each branch independently.
    func adaptiveRects(
        node: DwindleNode, first: DwindleNode, second: DwindleNode,
        rect: CGRect, orientation: DwindleOrientation, settings: DwindleSettings
    ) -> (CGRect, CGRect) {
        let horizontal = orientation == .horizontal
        let a = first.adaptiveMeasure ?? AdaptiveMeasure(size: rect.size)
        let b = second.adaptiveMeasure ?? AdaptiveMeasure(size: rect.size)
        let length = horizontal ? rect.width : rect.height
        let gap = min(settings.innerGap, max(0, length - 2))
        let room = max(1, length - gap)
        let x = horizontal ? a.size.width : a.size.height
        let y = horizontal ? b.size.width : b.size.height
        let reserveA = horizontal ? a.reserved.width : a.reserved.height
        let reserveB = horizontal ? b.reserved.width : b.reserved.height
        let flexible = x + y - reserveA - reserveB
        var cut = room * x / max(1, x + y)
        if room >= x + y {
            cut = x
        } else if room >= reserveA + reserveB, flexible > 0 {
            cut = reserveA + (room - reserveA - reserveB) * (x - reserveA) / flexible
        } else if reserveA + reserveB > 0 {
            cut = room * reserveA / (reserveA + reserveB)
        }
        if node.edgeExpansion != nil, let ratio = node.splitRatio {
            cut = settings.ratioToFraction(ratio) * length - gap / 2
        }
        let low = max(1, horizontal ? a.minimum.width : a.minimum.height)
        let high = max(1, horizontal ? b.minimum.width : b.minimum.height)
        cut = low + high <= room ? min(max(low, cut), room - high) : room * low / (low + high)
        // Ratio-based keyboard and pointer commands start at the actual divider.
        let ratio = (cut + gap / 2) * 2 / max(length, 1)
        node.adaptiveMeasure?.dividerRatio = ratio
        var r1 = rect
        var r2 = rect
        if horizontal {
            r1.size.width = cut
            r2.origin.x = r1.maxX + gap
            r2.size.width = room - cut
            r1 = r1.insetBy(dx: 0, dy: max(0, rect.height - a.size.height) / 2)
            r2 = r2.insetBy(dx: 0, dy: max(0, rect.height - b.size.height) / 2)
        } else {
            r1.size.height = cut
            r2.origin.y = r1.maxY + gap
            r2.size.height = room - cut
            r1 = r1.insetBy(dx: max(0, rect.width - a.size.width) / 2, dy: 0)
            r2 = r2.insetBy(dx: max(0, rect.width - b.size.width) / 2, dy: 0)
        }
        return (r1, r2)
    }

    /// Only user changes to a divider create preferences. Automatic fits never do.
    func setUserSplit(_ node: DwindleNode, orientation: DwindleOrientation, ratio: CGFloat) {
        node.kind = .split(orientation: orientation, ratio: ratio)
        node.adaptiveMeasure?.dividerRatio = ratio
        guard node.adaptiveMeasure != nil, let frame = node.cachedFrame,
              let first = node.firstChild(), let second = node.secondChild() else { return }
        let length = orientation == .horizontal ? frame.width : frame.height
        let cut = length * settings.ratioToFraction(ratio)
        rememberSpan(first, axis: orientation, span: cut - settings.innerGap / 2)
        rememberSpan(second, axis: orientation, span: length - cut - settings.innerGap / 2)
    }

    private func rememberSpan(_ node: DwindleNode, axis: DwindleOrientation, span: CGFloat) {
        guard node.projectedVisibleLeafCount > 0, span.isFinite, span > 0 else { return }
        if let tile = node.tile {
            let member = tile.activeMember
            let rail = tile.isGrouped ? tabRailWidth : 0
            tile.setPreferredSize(
                for: member.token,
                width: axis == .horizontal ? max(1, span - rail) : member.requestedWidth,
                height: axis == .vertical ? span : member.requestedHeight
            )
        } else if let first = node.firstChild(), let second = node.secondChild() {
            if axis == node.splitOrientation, let ratio = node.resizeRatio,
               first.projectedVisibleLeafCount > 0, second.projectedVisibleLeafCount > 0 {
                let cut = span * settings.ratioToFraction(ratio)
                rememberSpan(first, axis: axis, span: cut - settings.innerGap / 2)
                rememberSpan(second, axis: axis, span: span - cut - settings.innerGap / 2)
            } else {
                rememberSpan(first, axis: axis, span: span)
                rememberSpan(second, axis: axis, span: span)
            }
        }
    }
}
