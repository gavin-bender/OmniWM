// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum SurfaceDerivation {
    private struct BorderFramePolicy {
        let previous: DesiredBorderSurface?
        let allowsLiveBounds: Bool
    }

    @MainActor
    static func derive(world: WorldView, previousBorder: DesiredBorderSurface? = nil) -> DesiredSurfaceScene {
        var retainedBounds: SettledBorderBounds?
        return derive(world: world, previousBorder: previousBorder, retainedBounds: &retainedBounds)
    }

    @MainActor
    static func derive(world: borrowing WorldView, previousBorder: DesiredBorderSurface? = nil, retainedBounds: inout SettledBorderBounds?) -> DesiredSurfaceScene {
        guard world.hasStartedServices else { return .empty }
        let niriColumnsForIPC = world.publishesNiriColumnsToIPC
        let niriColumnsAreFlexOnly = !niriColumnsForIPC && world.observesScriptLayout
        return DesiredSurfaceScene(
            border: deriveBorder(world: world, previous: previousBorder, retainedBounds: &retainedBounds),
            tabRails: world.tabRailInfos(),
            tabRailStyle: world.tabRailStyle,
            placeholders: world.nativeFullscreenPlaceholders(),
            bars: world.barSurfaces(),
            islands: world.islandSurfaces(),
            immersiveBackdrops: world.immersiveBackdropMonitors(),
            parkingEdgeMasks: world.parkingEdgeMasks(),
            niriColumns: niriColumnsForIPC || niriColumnsAreFlexOnly
                ? world.niriColumnSummaries(usesLiveBackingScale: niriColumnsForIPC) : [:],
            niriColumnsAreFlexOnly: niriColumnsAreFlexOnly
        )
    }

    static func deriveParkingEdgeMasks(
        monitors: [Monitor],
        spaceTopology: SpaceTopology
    ) -> [DesiredParkingEdgeMask] {
        let width: CGFloat = 1
        var masks: [DesiredParkingEdgeMask] = []
        masks.reserveCapacity(monitors.count * 2)

        for monitor in monitors {
            guard spaceTopology.isDisplayShowingFullscreenSpace(on: monitor) != true else { continue }
            let frame = monitor.visibleFrame
            guard !frame.isNull,
                  !frame.isInfinite,
                  frame.width >= width * 2,
                  frame.height > 0
            else { continue }

            masks.append(
                DesiredParkingEdgeMask(
                    key: ParkingEdgeMaskKey(monitorId: monitor.id, side: .left),
                    frame: CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
                )
            )
            masks.append(
                DesiredParkingEdgeMask(
                    key: ParkingEdgeMaskKey(monitorId: monitor.id, side: .right),
                    frame: CGRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
                )
            )
        }

        return masks
    }

    @MainActor
    static func deriveBorder(world: WorldView, previous: DesiredBorderSurface? = nil) -> DesiredBorderSurface? {
        var retainedBounds: SettledBorderBounds?
        return deriveBorder(world: world, previous: previous, retainedBounds: &retainedBounds)
    }

    @MainActor
    static func deriveBorder(
        world: borrowing WorldView, previous: DesiredBorderSurface? = nil,
        retainedBounds: inout SettledBorderBounds?
    ) -> DesiredBorderSurface? {
        deriveBorder(world: world, framePolicy: BorderFramePolicy(previous: previous, allowsLiveBounds: true), retainedBounds: &retainedBounds)
    }

    @MainActor
    static func deriveAnimationBorder(
        world: WorldView,
        previous: DesiredBorderSurface?
    ) -> DesiredBorderSurface? {
        var retainedBounds: SettledBorderBounds?
        return deriveBorder(world: world, framePolicy: BorderFramePolicy(previous: previous, allowsLiveBounds: false), retainedBounds: &retainedBounds)
    }

    @MainActor
    private static func deriveBorder(
        world: borrowing WorldView,
        framePolicy: BorderFramePolicy,
        retainedBounds: inout SettledBorderBounds?
    ) -> DesiredBorderSurface? {
        let config = world.borderConfig
        guard config.enabled else { return nil }
        let focused = world.borderFocusToken
        if let transition = world.workspaceBorderTransition {
            let progress = transition.progress
            if progress >= 0.5 {
                guard var border = deriveBorder(for: transition.incoming, world: world, config: config, framePolicy: framePolicy, retainedBounds: &retainedBounds)
                else { return nil }
                let visible = border.frame.intersection(transition.viewport)
                let visibleFraction = visible.isNull ? 0 : visible.width * visible.height / (border.frame.width * border.frame.height)
                border.opacity = WorkspaceSwipeMotion.borderOpacity(at: progress, incoming: true)
                    * WorkspaceSwipeMotion.smoothOpacity(visibleFraction / 0.25)
                return border
            }
            guard let outgoing = transition.outgoing,
                  var border = deriveBorder(for: outgoing, world: world, config: config, framePolicy: framePolicy, retainedBounds: &retainedBounds)
            else { return nil }
            border.opacity = WorkspaceSwipeMotion.borderOpacity(at: progress, incoming: false)
            return border
        }
        if let request = world.pendingAnimatedFocusRequest, request.token != focused {
            // Both passes wait for viewport geometry before handing the border to the pending window.
            let waitsForViewportFrame = request.origin == .viewportSwipe || request.origin == .viewportGesture
            let focusPolicy = waitsForViewportFrame
                ? BorderFramePolicy(previous: framePolicy.previous, allowsLiveBounds: false) : framePolicy
            if let border = deriveBorder(for: request.token, world: world, config: config, framePolicy: focusPolicy, retainedBounds: &retainedBounds) {
                return border
            }
        }
        guard let focused else { return nil }
        return deriveBorder(for: focused, world: world, config: config, framePolicy: framePolicy, retainedBounds: &retainedBounds)
    }

    @MainActor
    private static func deriveBorder(
        for token: WindowToken,
        world: WorldView,
        config: BorderConfig,
        framePolicy: BorderFramePolicy,
        retainedBounds: inout SettledBorderBounds?
    ) -> DesiredBorderSurface? {
        guard let entry = world.entry(for: token), !world.isWorkspaceImmersive(entry.workspaceId),
              entry.target.hostedMetadata?.role.isSheet != true, !entry.ruleEffects.hidesFocusBorder
        else {
            return nil
        }
        guard !world.hasPendingNativeFullscreenTransition(for: token) else { return nil }
        let lifecycle = world.borderLifecycle
        guard !lifecycle.hasPendingClose(for: entry) else { return nil }
        guard world.systemModalFocusToken != token else { return nil }
        let slideFrame = world.workspaceSlideFrame(for: entry)
        let picture = slideFrame == nil ? world.edgePicturePresentation(for: entry) : nil
        guard world.suppressedFocusToken != token,
              !world.hasPendingNativeFullscreenTransition(in: entry.workspaceId),
              !world.isWindowFullscreenInLayout(entry),
              slideFrame != nil || picture != nil ||
              (world.isManagedWindowDisplayable(entry) && !lifecycle.isSuppressedByOrderOut(for: entry)
                  && !world.spaceTopology.isDesktopWindowCoveredByFullscreen(entry.windowId)),
              slideFrame != nil || world.isWorkspaceVisible(entry.workspaceId)
        else {
            return nil
        }
        let frame: CGRect? = if let slideFrame {
            slideFrame
        } else if let picture {
            picture.frame
        } else {
            borderFrame(
                for: entry,
                world: world,
                lifecycle: lifecycle,
                policy: framePolicy,
                retainedBounds: &retainedBounds
            )
        }
        guard let frame,
              frame.width > 0, frame.height > 0
        else {
            return nil
        }
        return DesiredBorderSurface(
            token: entry.token, frame: frame, config: config.applying(entry.mode, entry.ruleEffects),
            presentation: picture.map {
                BorderPresentation(
                    windowId: $0.windowId, displayFrame: $0.displayFrame, scale: $0.scale,
                    otherDisplayFrames: $0.otherDisplayFrames, isMoving: $0.isMoving,
                    clipsToSourceDisplay: $0.clipsToSourceDisplay
                )
            },
            isMoving: slideFrame != nil || world.hasMotion(in: entry.workspaceId)
        )
    }

    @MainActor
    private static func borderFrame(
        for entry: borrowing WindowState,
        world: borrowing WorldView,
        lifecycle: borrowing WorldView.BorderLifecycle,
        policy: BorderFramePolicy,
        retainedBounds: inout SettledBorderBounds?
    ) -> CGRect? {
        let hasMotion = world.hasMotion(in: entry.workspaceId)
        if !policy.allowsLiveBounds || hasMotion {
            if let cached = world.cachedBorderFrame(for: entry) {
                return cached
            }
            if let previous = policy.previous, previous.token == entry.token {
                return previous.frame
            }
        }
        guard policy.allowsLiveBounds else { return nil }
        if hasMotion { return world.borderFrame(for: entry) }
        return world.settledBorderFrame(for: entry, lifecycle: lifecycle, retainedBounds: &retainedBounds)
    }
}
