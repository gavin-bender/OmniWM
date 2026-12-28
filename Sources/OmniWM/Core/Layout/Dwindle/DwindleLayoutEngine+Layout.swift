// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import QuartzCore

extension DwindleLayoutEngine {
    func calculateLayout(
        for workspaceId: WorkspaceDescriptor.ID,
        screen: CGRect,
        borderSafeFillScreen: CGRect? = nil,
        fullscreenScreen: CGRect? = nil,
        calculationSettings: DwindleSettings? = nil,
        tabBarTop: CGFloat? = nil,
        touchMovedTab: WindowToken? = nil
    ) -> [WindowToken: CGRect] {
        guard let state = existingState(for: workspaceId) else { return [:] }
        let calculationSettings = calculationSettings ?? settings
        state.adaptiveBounds = calculationSettings.adaptiveSizing ? screen : nil
        if state.tabbedMembers != nil {
            let preferredSize = calculationSettings.adaptiveSizing ? calculationSettings.adaptiveWindowSize : nil
            return tabbedFrames(
                state: state, screen: screen, fullscreen: fullscreenScreen ?? screen,
                barTop: tabBarTop ?? screen.maxY, touchMovedTab: touchMovedTab, preferredSize: preferredSize
            )
        }
        let excludedTokens = state.excludedTokens
        prepareProjectedLayoutFacts(
            for: state.root,
            boundaryEdges: .all,
            excludedTokens: excludedTokens,
            innerGap: calculationSettings.innerGap
        )
        guard state.root.projectedVisibleLeafCount > 0 else { return [:] }

        var output: [WindowToken: CGRect] = [:]
        output.reserveCapacity(state.root.projectedVisibleLeafCount)
        let tilingArea: CGRect
        if calculationSettings.adaptiveSizing {
            let measure = measureAdaptive(state.root, excluding: excludedTokens, settings: calculationSettings)
            tilingArea = AdaptiveSizing.centered(measure.size, in: screen)
        } else {
            tilingArea = screen
        }
        let borderSafeFillArea = borderSafeFillScreen ?? fullscreenScreen ?? screen
        let fullscreenArea = fullscreenScreen ?? screen

        let calculation = LayoutCalculation(
            tilingArea: state.root.projectedVisibleLeafCount == 1 ? screen : tilingArea,
            fullscreenArea: fullscreenArea,
            excludedTokens: excludedTokens,
            settings: calculationSettings
        )
        if state.root.projectedVisibleLeafCount == 1 {
            calculateSingleWindowLayout(
                root: state.root,
                calculation: calculation,
                borderSafeFillArea: borderSafeFillArea,
                output: &output
            )
        } else {
            calculateLayoutRecursive(node: state.root, rect: tilingArea, calculation: calculation, output: &output)
        }

        return output
    }

    private func calculateSingleWindowLayout(
        root: DwindleNode,
        calculation: LayoutCalculation,
        borderSafeFillArea: CGRect,
        output: inout [WindowToken: CGRect]
    ) {
        if let leaf = firstVisibleLeaf(in: root, excluding: calculation.excludedTokens),
           let tile = leaf.tile,
           let active = visibleMember(in: tile, excluding: calculation.excludedTokens)
        {
            let rect: CGRect
            if active.isFullscreen {
                rect = calculation.fullscreenArea
            } else {
                rect = singleWindowRect(
                    screen: calculation.tilingArea,
                    borderSafeFillScreen: borderSafeFillArea,
                    minSize: minimumSize(for: tile, excluding: calculation.excludedTokens),
                    settings: calculation.settings
                )
            }
            var fitted = rect
            if calculation.settings.adaptiveSizing, !active.isFullscreen,
               (calculation.settings.singleWindowFit.mode == .custom
                   || active.requestedWidth != nil || active.requestedHeight != nil
                   || interactiveResize?.pointerEdges != nil) {
                let bounds = calculation.tilingArea
                let limits = constraints(for: active.token)
                let rail = tile.members.count(where: { !calculation.excludedTokens.contains($0.token) }) > 1
                    ? tabRailWidth : 0
                let minimum = minimumSize(for: tile, excluding: calculation.excludedTokens)
                let size = CGSize(
                    width: max(minimum.width, limits.clampWidth(active.requestedWidth ?? rect.width) + rail),
                    height: max(minimum.height, limits.clampHeight(active.requestedHeight ?? rect.height))
                )
                fitted = anchoredResizeFrame(AdaptiveSizing.centered(size, in: bounds), for: active.token)
            }
            if !calculation.settings.adaptiveSizing { leaf.adaptiveMeasure = nil }
            leaf.cachedFrame = fitted
            var content = contentFrame(
                for: tile,
                member: active,
                tileFrame: fitted,
                excludedTokens: calculation.excludedTokens
            )
            if !calculation.settings.adaptiveSizing, !active.isFullscreen {
                content = preferredContentFrame(content, for: active)
            }
            leaf.cachedContentFrame = content
            output[active.token] = content
        }
    }
}
