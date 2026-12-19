// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    private var allPreviews: [WorkspaceSwipePreview] {
        Array(previews.values) + (unclaimedPreview.map { [$0] } ?? [])
    }

    func cancelFlights(onDisplay displayId: CGDirectDisplayID, reason: String) {
        for flight in Array(flights.values) where flight.preparation.monitor.displayId == displayId {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        forgetNewestGesture(onDisplay: displayId)
        for monitorId in previews.keys where monitorId.displayId == displayId {
            previews.removeValue(forKey: monitorId)?.release()
        }
    }

    func windowRemoved(_ token: WindowToken) {
        for preview in allPreviews {
            preview.remove(token: token)
        }
    }

    func resetRenderer() {
        cancelAll(reason: "renderer-changed")
        for preview in allPreviews { preview.release() }
        previews.removeAll()
        unclaimedPreview = nil
        warmPreviews()
    }

    func syncAvailability() {
        guard let controller else { return }
        let swipes = controller.settings.gestures.workspaceSwipeEnabled
        let slides = controller.settings.slideWorkspaceSwitchesUntracked
        let menuBarSlides = controller.settings.slideWorkspaceSwitchesFromMenuBarUntracked
        for flight in Array(flights.values) {
            let enabled = switch (flight.isKeyboard, flight.focusOrigin) {
            case (false, _): swipes
            case (true, .pointerWorkspaceSlide): menuBarSlides
            case (true, _): slides
            }
            if !enabled { cancel(flight, reason: "disabled", settlingFocus: false) }
        }
        guard !allPreviews.isEmpty, !controller.motionPolicy.animationsEnabled || !(swipes || slides || menuBarSlides)
        else { return }
        cancelAll(reason: "disabled")
        for preview in allPreviews {
            preview.release()
        }
        previews.removeAll()
        unclaimedPreview = nil
    }

    func previewSurface(_ controller: WMController, for monitorId: Monitor.ID) -> WorkspaceSwipePreview {
        if let preview = previews[monitorId] { return preview }
        let preview = unclaimedPreview ?? previewFactory?(controller)
            ?? WorkspaceSwipePreview(ownedWindowRegistry: controller.ownedWindowRegistry)
        unclaimedPreview = nil
        previews[monitorId] = preview
        return preview
    }

    func present(_ flight: Flight, at timestamp: TimeInterval, onDisplayTick: Bool = false, frameDuration: TimeInterval = 0) {
        flight.progress = flight.presentedProgress(at: timestamp, onDisplayTick: onDisplayTick, frameDuration: frameDuration)
        flight.carried = flight.carry?(timestamp) ?? .zero
        if flight.carried == .zero { flight.carry = nil }
        if let slide = flight.liveSlide {
            if flight.phase == .settling {
                flight.progress = flight.motion.isComplete(at: timestamp)
                    ? (flight.motion.target ?? flight.progress) : flight.progress.clamped(to: flight.motion.settlingBounds)
            }
            let wasStaging = slide.isStaging
            if !slide.update(source: flight.offset(destination: false), destination: flight.offset(destination: true)) {
                liveRendererInterrupted(flight, reason: "live-slide-update-failed")
            } else if !flight.runsWithoutFingers, wasStaging, !slide.isStaging {
                revealIncomingWindows(for: flight)
            } else if !slide.followsDisplayLink, flight.motion.target == nil {
                controller?.surfaceReconciler.noteBorderChanged()
            }
            return
        }
        previews[flight.preparation.monitor.id]?.update(
            sourceOffset: flight.offset(destination: false),
            destinationOffset: flight.offset(destination: true),
            borderProgress: flight.isKeyboard ? flight.progress : nil
        )
    }

    func trace(_ action: String, progress: Double = 0, for presentedFlight: Flight? = nil) {
        guard TrackpadScrollTrace.shared.isActive else { return }
        let flight = presentedFlight ?? self.flight
        let renderer: String
        if let slide = flight?.liveSlide {
            renderer = slide.usesBatchTransforms ? "dock-batch" : (slide.followsDisplayLink ? "dock" : "hosted")
        } else {
            renderer = controller?.settings.usesLiveWorkspaceSwipes == true ? "none" : "preview"
        }
        TrackpadScrollTrace.record(.workspacePresentation(
            renderer: renderer,
            action: action,
            progress: progress,
            velocity: flight?.motion.velocity(at: mediaTimeProvider()),
            target: flight?.motion.target
        ))
    }
}
