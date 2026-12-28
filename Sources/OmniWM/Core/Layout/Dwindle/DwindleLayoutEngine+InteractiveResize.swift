// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct DwindleInteractiveResize {
    struct Axis {
        let orientation: DwindleOrientation
        let splitId: DwindleNodeId
        let childId: DwindleNodeId
        let originRatio: CGFloat?
        let length: CGFloat
    }

    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    var edges: ResizeEdge
    let startMouseLocation: CGPoint
    let innerGap: CGFloat

    var horizontal: Axis?
    var vertical: Axis?
    let centered: Centered?

    var initialContentSize: CGSize?
    var freeWidth: CGFloat?
    var freeHeight: CGFloat?
    var initialAdaptiveLayout: DwindleLayoutSnapshot?
    var didChange = false
    var pointerEdges: ResizeEdge?
    var usesAdaptiveSizes = false
    var cellSize: CGSize?

    var centersFreeWidth: Bool {
        initialContentSize != nil && edges.contains([.left, .right]) && (usesAdaptiveSizes || centered?.horizontal == nil)
    }

    var centersFreeHeight: Bool {
        initialContentSize != nil && edges.contains([.bottom, .top]) && (usesAdaptiveSizes || centered?.vertical == nil)
    }

    var movesSharedDivider: Bool {
        (horizontal != nil && !centersFreeWidth) || (vertical != nil && !centersFreeHeight)
    }
}

struct DwindleResizeMatch: ~Copyable {
    let split: DwindleNode
    let child: DwindleNode
}

enum DwindleResizeEdgePolicy {
    case exact
    case nearestMovable
}

extension DwindleLayoutEngine {
    func interactiveResizeBegin(
        token: WindowToken,
        edges: ResizeEdge,
        startLocation: CGPoint,
        in workspaceId: WorkspaceDescriptor.ID,
        innerGap: CGFloat,
        edgePolicy: DwindleResizeEdgePolicy = .exact,
        allowsCentered: Bool = false,
        centeredPointerDrag: Bool = false
    ) -> Bool {
        guard interactiveResize == nil else { return false }
        guard let leaf = findNode(for: token, in: workspaceId), leaf.isLeaf, !leaf.isFullscreen else { return false }

        let adaptive = existingState(for: workspaceId)?.adaptiveBounds != nil && leaf.adaptiveMeasure != nil
        let horizontal = resolveControllingSplit(
            from: leaf,
            edges: edges,
            axis: .horizontal,
            policy: adaptive ? .exact : edgePolicy,
            workspaceId: workspaceId
        )
        let vertical = resolveControllingSplit(
            from: leaf,
            edges: edges,
            axis: .vertical,
            policy: adaptive ? .exact : edgePolicy,
            workspaceId: workspaceId
        )
        let initialSize = adaptive || centeredPointerDrag ? leaf.cachedContentFrame?.size : nil
        guard horizontal != nil || vertical != nil || (initialSize != nil && !edges.isEmpty) else { return false }

        let initialLayout = initialSize == nil ? nil : existingLayoutSnapshot(in: workspaceId)
        interactiveResize = DwindleInteractiveResize(
            token: token,
            workspaceId: workspaceId,
            edges: centeredPointerDrag ? edges.includingOppositeEdges
                : (adaptive || edgePolicy == .exact ? edges : [horizontal?.edge ?? [], vertical?.edge ?? []]),
            startMouseLocation: startLocation,
            innerGap: innerGap,
            horizontal: horizontal?.axis,
            vertical: vertical?.axis,
            centered: allowsCentered || centeredPointerDrag ? centeredResizeBindings(
                from: leaf, workspaceId: workspaceId, innerGap: innerGap
            ) : nil
        )
        if centeredPointerDrag {
            interactiveResize?.pointerEdges = edges
            if !adaptive, let cell = leaf.cachedFrame, let tile = leaf.tile {
                interactiveResize?.cellSize = contentFrame(
                    for: tile, member: tile.activeMember, tileFrame: cell,
                    excludedTokens: excludedTokens(in: workspaceId)
                ).size
            }
        }
        interactiveResize?.usesAdaptiveSizes = adaptive
        interactiveResize?.initialContentSize = initialSize
        interactiveResize?.initialAdaptiveLayout = initialLayout
        return true
    }

    func interactiveResizeUpdate(currentLocation: CGPoint, edges: ResizeEdge? = nil) -> Bool {
        guard var resize = interactiveResize else { return false }
        guard let leaf = findNode(for: resize.token, in: resize.workspaceId), leaf.isLeaf else {
            clearInteractiveResize()
            return false
        }

        if let edges {
            resize.horizontal = resize.horizontal ?? resolveControllingSplit(
                from: leaf, edges: edges, axis: .horizontal, policy: .exact, workspaceId: resize.workspaceId
            )?.axis
            resize.vertical = resize.vertical ?? resolveControllingSplit(
                from: leaf, edges: edges, axis: .vertical, policy: .exact, workspaceId: resize.workspaceId
            )?.axis
            resize.edges.formUnion(edges)
            interactiveResize = resize
        }

        var location = currentLocation
        if let pointerEdges = resize.pointerEdges {
            // The paired-divider solver measures displacement from the lower edge.
            if pointerEdges.contains(.right) { location.x = 2 * resize.startMouseLocation.x - location.x }
            if pointerEdges.contains(.top) { location.y = 2 * resize.startMouseLocation.y - location.y }
        }
        var changed = resizeFreeEdges(resize, location: location)
        if !resize.usesAdaptiveSizes, resize.centered != nil,
           resize.edges.contains([.left, .right]) || resize.edges.contains([.bottom, .top])
        {
            let changedDividers = updateCenteredResize(resize, leaf: leaf, currentLocation: location)
            if changed || changedDividers { interactiveResize?.didChange = true }
            return changed || changedDividers
        }
        if !resize.centersFreeWidth, applyAxis(
            resize: resize,
            leaf: leaf,
            axis: resize.horizontal,
            delta: currentLocation.x - resize.startMouseLocation.x
        ) {
            changed = true
        }
        if !resize.centersFreeHeight, applyAxis(
            resize: resize,
            leaf: leaf,
            axis: resize.vertical,
            delta: currentLocation.y - resize.startMouseLocation.y
        ) {
            changed = true
        }

        if changed {
            interactiveResize?.didChange = true
        }
        return changed
    }

    @discardableResult
    func interactiveResizeEnd() -> Bool {
        guard let resize = interactiveResize else { return false }
        commitFreeResize()
        interactiveResize = nil
        if resize.didChange {
            if let initial = resize.initialAdaptiveLayout {
                recordLayoutChange(in: resize.workspaceId, since: initial)
            } else {
                recordNativeResizeHistory(resize)
            }
        }
        return resize.didChange
    }

    func clearInteractiveResize() {
        interactiveResize = nil
    }

    func cancelAnimations(in workspaceId: WorkspaceDescriptor.ID) {
        guard let root = root(for: workspaceId) else { return }
        clearAnimationsRecursive(root)
    }

    private func clearAnimationsRecursive(_ node: DwindleNode) {
        node.clearAnimations()
        for child in node.children {
            clearAnimationsRecursive(child)
        }
    }

    // An outside edge changes only the dragged window. Keep these dimensions out of
    // tree measurement until release so centering cannot move the opposite edge.
    private func resizeFreeEdges(_ resize: DwindleInteractiveResize, location: CGPoint) -> Bool {
        guard let start = resize.initialContentSize else { return false }
        let limits = constraints(for: resize.token)
        var width: CGFloat?
        var height: CGFloat?
        if resize.centersFreeWidth || (resize.horizontal == nil && !resize.edges.contains([.left, .right])),
           resize.edges.hasHorizontal {
            let dx = location.x - resize.startMouseLocation.x
            let delta = resize.edges.contains(.left) ? -dx : dx
            let span = start.width + (resize.centersFreeWidth ? 2 * delta : delta)
            let clamped = min(resize.cellSize?.width ?? .infinity, limits.clampWidth(max(1, span)))
            if clamped != start.width { width = clamped }
        }
        if resize.centersFreeHeight || (resize.vertical == nil && !resize.edges.contains([.bottom, .top])),
           resize.edges.hasVertical {
            let dy = location.y - resize.startMouseLocation.y
            let delta = resize.edges.contains(.bottom) ? -dy : dy
            let span = start.height + (resize.centersFreeHeight ? 2 * delta : delta)
            let clamped = min(resize.cellSize?.height ?? .infinity, limits.clampHeight(max(1, span)))
            if clamped != start.height { height = clamped }
        }
        guard width != resize.freeWidth || height != resize.freeHeight else { return false }
        interactiveResize?.freeWidth = width
        interactiveResize?.freeHeight = height
        return true
    }

    func commitFreeResize() {
        guard let resize = interactiveResize, resize.freeWidth != nil || resize.freeHeight != nil,
              let tile = findNode(for: resize.token, in: resize.workspaceId)?.tile,
              let index = tile.memberIndex(for: resize.token) else { return }
        let member = tile.members[index]
        tile.setPreferredSize(
            for: resize.token,
            width: resize.freeWidth ?? member.requestedWidth,
            height: resize.freeHeight ?? member.requestedHeight
        )
        interactiveResize?.freeWidth = nil
        interactiveResize?.freeHeight = nil
    }

    func preferredContentFrame(_ frame: CGRect, for member: DwindleTileMember) -> CGRect {
        let resize = interactiveResize?.token == member.token ? interactiveResize : nil
        let limits = constraints(for: member.token)
        let width = resize?.freeWidth ?? member.requestedWidth
        let height = resize?.freeHeight ?? member.requestedHeight
        guard width != nil || height != nil else { return frame }
        let size = CGSize(
            width: width.map { min(frame.width, limits.clampWidth($0)) } ?? frame.width,
            height: height.map { min(frame.height, limits.clampHeight($0)) } ?? frame.height
        )
        return AdaptiveSizing.centered(size, in: frame)
    }

    /// Apply live size changes to the tile after the rest of the tree has been laid out.
    func anchoredResizeFrame(_ rect: CGRect, for token: WindowToken) -> CGRect {
        guard let resize = interactiveResize, resize.token == token,
              let start = resize.initialContentSize else { return rect }
        var frame = rect
        if let width = resize.freeWidth {
            let dx = width - start.width
            frame.size.width += dx
            if resize.centersFreeWidth { frame.origin.x -= dx / 2 }
            else if resize.edges.contains(.left) { frame.origin.x -= dx }
        }
        if let height = resize.freeHeight {
            let dy = height - start.height
            frame.size.height += dy
            if resize.centersFreeHeight { frame.origin.y -= dy / 2 }
            else if resize.edges.contains(.bottom) { frame.origin.y -= dy }
        }
        return frame
    }

    private func applyAxis(
        resize: DwindleInteractiveResize,
        leaf: DwindleNode,
        axis: DwindleInteractiveResize.Axis?,
        delta: CGFloat
    ) -> Bool {
        guard let axis, let originRatio = axis.originRatio,
              let match = controllingSplit(
                  from: leaf,
                  orientation: axis.orientation,
                  wantFirstChild: resize.edges.contains(axis.orientation == .horizontal ? .right : .top),
                  workspaceId: resize.workspaceId
              ),
              match.split.id == axis.splitId,
              match.child.id == axis.childId
        else {
            return false
        }

        let newRatio = clampedRatioRespectingMinimums(
            originRatio + 2 * delta / axis.length,
            for: match.split,
            innerGap: resize.innerGap,
            excludedTokens: excludedTokens(in: resize.workspaceId),
            referenceRatio: originRatio
        )
        guard newRatio != match.split.resizeRatio else { return false }
        setUserSplit(match.split, orientation: axis.orientation, ratio: newRatio)
        return true
    }

    private func resolveControllingSplit(
        from leaf: DwindleNode,
        edges: ResizeEdge,
        axis: DwindleOrientation,
        policy: DwindleResizeEdgePolicy,
        workspaceId: WorkspaceDescriptor.ID
    ) -> (axis: DwindleInteractiveResize.Axis, edge: ResizeEdge)? {
        let (firstEdge, secondEdge): (ResizeEdge, ResizeEdge) = switch axis {
        case .horizontal: (.right, .left)
        case .vertical: (.top, .bottom)
        }
        let preferred: ResizeEdge
        if edges.contains(firstEdge) {
            preferred = firstEdge
        } else if edges.contains(secondEdge) {
            preferred = secondEdge
        } else {
            return nil
        }
        if let resolved = resolveAxis(
            from: leaf,
            axis: axis,
            wantFirstChild: preferred == firstEdge,
            workspaceId: workspaceId
        ) {
            return (resolved, preferred)
        }
        guard policy == .nearestMovable,
              let resolved = resolveAxis(
                  from: leaf,
                  axis: axis,
                  wantFirstChild: preferred != firstEdge,
                  workspaceId: workspaceId
              )
        else { return nil }
        return (resolved, preferred == firstEdge ? secondEdge : firstEdge)
    }

    func resolveAxis(
        from leaf: DwindleNode,
        axis: DwindleOrientation,
        wantFirstChild: Bool,
        workspaceId: WorkspaceDescriptor.ID
    ) -> DwindleInteractiveResize.Axis? {
        guard let match = controllingSplit(
            from: leaf,
            orientation: axis,
            wantFirstChild: wantFirstChild,
            workspaceId: workspaceId
        )
        else {
            return nil
        }
        return resizeAxis(from: match, orientation: axis)
    }

    func resizeAxis(
        from match: borrowing DwindleResizeMatch,
        orientation: DwindleOrientation
    ) -> DwindleInteractiveResize.Axis? {
        guard let frame = match.split.cachedFrame else { return nil }
        let axisLength = orientation == .horizontal ? frame.width : frame.height
        guard axisLength.isFinite, axisLength > 0 else { return nil }
        return DwindleInteractiveResize.Axis(
            orientation: orientation,
            splitId: match.split.id,
            childId: match.child.id,
            originRatio: match.split.resizeRatio,
            length: axisLength
        )
    }

    func controllingSplit(
        from leaf: DwindleNode,
        orientation: DwindleOrientation,
        wantFirstChild: Bool,
        workspaceId: WorkspaceDescriptor.ID
    ) -> DwindleResizeMatch? {
        var child = leaf
        var current = leaf.parent
        while let parent = current {
            if case let .split(splitOrientation, _) = parent.kind,
               splitOrientation == orientation,
               splitHasTwoVisibleBranches(
                   parent,
                   excluding: excludedTokens(in: workspaceId)
               ),
               child.isFirstChild(of: parent) == wantFirstChild
            {
                return DwindleResizeMatch(split: parent, child: child)
            }
            child = parent
            current = parent.parent
        }
        return nil
    }
}
