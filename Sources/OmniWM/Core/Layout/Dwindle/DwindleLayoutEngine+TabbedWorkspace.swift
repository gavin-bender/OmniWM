// SPDX-License-Identifier: GPL-2.0-only

import CoreGraphics

extension DwindleLayoutEngine {
    /// Only newly admitted windows join automatically. A detached tab stays in its own group.
    func synchronizeTabbedGroups(
        tokens: [WindowToken], preferred: WindowToken?, previousSelection: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID, initialFrame: (WindowToken) -> CGRect?
    ) {
        let state = ensureState(for: workspaceId)
        let eligible = tokens.filter { !state.excludedTokens.contains($0) }
        let known = state.tabbedMembers ?? []
        let entering = known.isEmpty
        state.tabbedMembers = known.intersection(tokens).union(eligible)
        let additions = eligible.filter { !known.contains($0) }
        guard !additions.isEmpty else { return }
        let destination = [preferred, previousSelection].compactMap { $0 }.first {
            eligible.contains($0) && (entering || known.contains($0))
        } ?? eligible.first(where: known.contains) ?? additions[0]
        guard let tile = state.leafByToken[destination]?.tile else { return }
        if tile.freeFrame == nil, !settings.adaptiveSizing { tile.freeFrame = initialFrame(destination) }
        for token in additions where state.leafByToken[token]?.tile !== tile {
            groupWindow(token, into: destination, in: workspaceId)
        }
        if entering, let preferred, tile.memberIndex(for: preferred) != nil {
            _ = activateWindowOutcome(preferred, in: workspaceId)
        }
    }

    func detachTab(_ token: WindowToken, to frame: CGRect, in workspace: WorkspaceDescriptor.ID) -> Bool {
        guard let source = tile(containing: token, in: workspace) else { return false }
        let priorFrame = source.freeFrame ?? tileSnapshot(for: token, in: workspace)?.contentFrame
        guard ungroupWindow(token, direction: .right, in: workspace) else { return false }
        source.freeFrame = priorFrame
        tile(containing: token, in: workspace)?.freeFrame = frame
        return true
    }

    func relocateTabbedGroups(in workspaceId: WorkspaceDescriptor.ID, from source: CGRect, to destination: CGRect) {
        guard let state = existingState(for: workspaceId), state.tabbedMembers != nil else { return }
        for leaf in state.root.collectAllLeaves() {
            guard let tile = leaf.tile else { continue }
            if let frame = tile.freeFrame {
                let normalized = FloatingFrameGeometry.normalizedOrigin(for: frame, in: source)
                // Retain the requested size across a temporary move to a smaller display.
                let requested = tile.requestedTabbedSize ?? frame.size
                let remember = state.adaptiveBounds != nil || tile.requestedTabbedSize != nil
                let origin = FloatingFrameGeometry.origin(from: normalized, windowSize: requested, in: destination)
                let fitted = tabbedBar.contentFrame(
                    fitting: CGRect(origin: origin, size: requested), in: destination, grouped: tile.isGrouped
                )
                tile.freeFrame = fitted
                tile.requestedTabbedSize = remember && fitted.size != requested ? requested : nil
            }
            tile.observedNativePlacement = nil
            leaf.clearAnimations()
            leaf.cachedContentFrame = nil
            leaf.cachedFrame = nil
        }
        state.pendingMovementFrameSeeds.removeAll(keepingCapacity: true)
    }

    func resetTabbedSize(for token: WindowToken, tile: DwindleTile, screen: CGRect) -> Bool {
        let preferred = settings.adaptiveSizing ? settings.adaptiveWindowSize : nil
        let standard = defaultTabbedFrame(for: token, in: screen, preferredSize: preferred)
        guard tile.freeFrame != nil || tile.requestedTabbedSize != nil else { return false }
        let target = if let frame = tile.freeFrame {
            CGRect(
                x: frame.midX - standard.width / 2, y: frame.midY - standard.height / 2,
                width: standard.width, height: standard.height
            )
        } else {
            standard
        }
        guard tile.freeFrame != target || tile.requestedTabbedSize != nil else { return false }
        tile.freeFrame = target
        tile.requestedTabbedSize = nil
        tile.observedNativePlacement = nil
        return true
    }

    private func defaultTabbedFrame(for token: WindowToken, in screen: CGRect, preferredSize: CGSize?) -> CGRect {
        guard let preferredSize else {
            return screen.insetBy(dx: screen.width * 0.1, dy: screen.height * 0.1)
        }
        let limits = constraints(for: token)
        return AdaptiveSizing.centered(CGSize(
            width: limits.clampWidth(preferredSize.width),
            height: limits.clampHeight(preferredSize.height)
        ), in: screen)
    }

    func tabbedFrames(
        state: DwindleWorkspaceState, screen: CGRect, fullscreen: CGRect, barTop: CGFloat,
        touchMovedTab: WindowToken?, preferredSize: CGSize?
    ) -> [WindowToken: CGRect] {
        var frames: [WindowToken: CGRect] = [:]
        for leaf in state.root.collectAllLeaves() {
            guard let tile = leaf.tile, let active = visibleMember(in: tile, excluding: state.excludedTokens) else {
                continue
            }
            let free = tile.freeFrame ?? defaultTabbedFrame(
                for: active.token, in: screen, preferredSize: preferredSize
            )
            let grouped = tile.members.count(where: { !state.excludedTokens.contains($0.token) }) > 1
            let content: CGRect
            if active.isFullscreen {
                content = fullscreen
            } else if active.token == touchMovedTab || (tile.observedNativePlacement?.frame == free && tile.observedNativePlacement?.token == active.token) {
                content = free
            } else {
                content = tabbedBar.settledWindowFrame(free, in: screen, barTop: barTop, grouped: grouped)
            }
            if preferredSize == nil { tile.freeFrame = free }
            leaf.cachedFrame = tabbedBar.tileFrame(around: content, grouped: grouped && !active.isFullscreen)
            leaf.cachedContentFrame = content
            frames[active.token] = content
        }
        return frames
    }

    /// Window Tabs orders overlapping groups by their centers, preferring groups aligned on the cross axis.
    func tabbedNeighbor(from token: WindowToken, direction: Direction, state: DwindleWorkspaceState) -> WindowToken? {
        guard let source = state.leafByToken[token]?.cachedContentFrame else { return nil }
        let horizontal = direction == .left || direction == .right
        var best: (token: WindowToken, aligned: Bool, score: CGFloat)?
        for leaf in state.root.collectAllLeaves() {
            guard let target = visibleMember(in: leaf.tile, excluding: state.excludedTokens)?.token,
                  leaf !== state.leafByToken[token], let frame = leaf.cachedContentFrame else { continue }
            let dx = frame.midX - source.midX
            let dy = frame.midY - source.midY
            let forward = switch direction {
            case .left: -dx
            case .right: dx
            case .up: dy
            case .down: -dy
            }
            guard forward > 1 else { continue }
            let gap = horizontal ? max(0, source.minY - frame.maxY, frame.minY - source.maxY)
                : max(0, source.minX - frame.maxX, frame.minX - source.maxX)
            let aligned = gap == 0
            let score = forward + 1.5 * abs(horizontal ? dy : dx) + 2 * gap
            if let best, best.aligned != aligned ? best.aligned : best.score <= score { continue }
            best = (target, aligned, score)
        }
        return best?.token
    }
}
