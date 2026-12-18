// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension WorkspaceSwipePresentation {
    struct Workspace {
        let id: WorkspaceDescriptor.ID
        let items: [WorkspaceSwipePreview.Item]
        var immersive = false
    }

    struct Preparation {
        let monitor: Monitor
        let frame: CGRect
        let source: Workspace
        let previous: Workspace?
        let next: Workspace?
    }

    enum Phase {
        case tracking, settling, committing, waitingForPlacement
    }

    struct PendingSwitch {
        let target: WorkspaceDescriptor.ID
        let isNext: Bool?
        let focusOrigin: ManagedFocusOrigin
        let focusedWindow: WindowHandle?
        let fromSwipe: Bool
    }

    final class Flight {
        private(set) var preparation: Preparation
        private(set) var destination: Workspace
        let axis: WorkspaceSwipeAxis
        let isNext: Bool
        let captureFree: Bool
        let focusOrigin: ManagedFocusOrigin
        let focusedWindow: WindowHandle?
        let inputSign: Double
        let visualSign: CGFloat
        let motion: WorkspaceSwipeMotion
        var progress = 0.0
        var phase = Phase.tracking
        var committing: Bool {
            phase == .committing || phase == .waitingForPlacement
        }

        let directTouch: Bool
        private static let trackpadRecognitionBlend = 2.0 / 120.0
        private var trackpadStart: (time: TimeInterval, progress: Double)?

        @MainActor func beginLiveTracking(at time: TimeInterval) {
            guard !isKeyboard, !directTouch, liveSlide?.followsDisplayLink == true else { return }
            trackpadStart = (time, motion.progress(at: time))
        }

        func presentedProgress(at time: TimeInterval) -> Double {
            let value = motion.progress(at: time)
            guard let start = trackpadStart else { return value }
            // Catch up to the recognition travel without holding it back for several display intervals.
            let remaining = max(0, min(1, 1 - (time - start.time) / Self.trackpadRecognitionBlend))
            if remaining == 0 { trackpadStart = nil }
            return value - start.progress * remaining * remaining
        }

        var liveSlide: LiveWorkspaceSlide?
        var borderTargets: (outgoing: WindowToken?, incoming: WindowToken)?
        var earlyFocus: (source: WindowToken, target: WindowToken, intent: IntentID?)?
        var landingTask: Task<Void, Never>?
        var settlement: AXFrameSettlement?
        var handoff: Handoff?
        var carry: ((TimeInterval) -> CGVector?)?
        var carried = CGVector.zero
        var chained = false
        var serial = 0
        enum Input { case gesture, releasedSwipe, keyboard }
        var input = Input.gesture
        var isKeyboard: Bool { input == .keyboard }
        var runsWithoutFingers: Bool { input != .gesture }
        var pendingSwitches: [PendingSwitch] = []
        var animatesAfterCommit: Bool { isKeyboard && !captureFree }
        var motionFinished = false
        var deferredFinishReason: String?

        init(
            preparation: Preparation,
            destination: Workspace,
            axis: WorkspaceSwipeAxis,
            cumulative: Double,
            isNext: Bool,
            timestamp: TimeInterval,
            recognitionMovement: SwipeEvent?,
            directTouch: Bool = false, captureFree: Bool = false,
            focusOrigin: ManagedFocusOrigin = .workspaceSlide,
            focusedWindow: WindowHandle? = nil
        ) {
            self.directTouch = directTouch
            self.preparation = preparation
            self.destination = destination
            self.axis = axis
            self.isNext = isNext
            self.captureFree = captureFree
            self.focusOrigin = focusOrigin
            self.focusedWindow = focusedWindow
            inputSign = cumulative < 0 ? -1 : 1
            if directTouch {
                visualSign = axis == .vertical ? inputSign : -inputSign
            } else {
                visualSign = isNext ? 1 : -1
            }
            motion = WorkspaceSwipeMotion(
                cumulativeUnits: abs(cumulative), timestamp: timestamp,
                recognitionMovement: recognitionMovement.map {
                    SwipeEvent(delta: $0.delta * (cumulative < 0 ? -1 : 1), timestamp: $0.timestamp)
                }, includeRecognitionDistance: directTouch || captureFree
            )
        }

        func refreshGeometry(source: Workspace, destination: Workspace) {
            preparation = Preparation(monitor: preparation.monitor, frame: preparation.frame, source: source,
                                      previous: isNext ? nil : destination, next: isNext ? destination : nil)
            self.destination = destination
        }

        var stride: CGFloat {
            (axis == .horizontal ? preparation.frame.width : preparation.frame.height) * 1.1
        }

        func offset(destination: Bool) -> CGVector {
            let exitsUpward = !destination && axis == .vertical && visualSign > 0 && liveSlide != nil && phase == .settling
            let distance = exitsUpward ? motion.upwardExitProgress(progress) : progress
            let own = vector((CGFloat(distance) - (destination ? 1 : 0)) * stride * visualSign)
            return CGVector(dx: own.dx + carried.dx, dy: own.dy + carried.dy)
        }

        func residual(at timestamp: TimeInterval) -> CGVector? {
            let inherited = carry?(timestamp)
            if inherited == nil { carry = nil }
            guard inherited != nil || !motion.isComplete(at: timestamp) else { return nil }
            let own = vector((CGFloat(motion.progress(at: timestamp)) - 1) * stride * visualSign)
            return CGVector(dx: own.dx + (inherited?.dx ?? 0), dy: own.dy + (inherited?.dy ?? 0))
        }

        private func vector(_ translation: CGFloat) -> CGVector {
            axis == .horizontal ? CGVector(dx: -translation, dy: 0) : CGVector(dx: 0, dy: translation)
        }
    }
}
