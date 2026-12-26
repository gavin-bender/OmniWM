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
        private static let trackpadRecognitionFrames = 4
        private static let trackpadHoldSlop: Double = 3
        private static let trackpadHoldSpeed: Double = 48
        private var trackpadStart: (progress: Double, displayedFrames: Int)?
        private var lastTrackpadFrame: (progress: Double, time: TimeInterval)?
        private var trackpadCatchUp: (offset: Double, frames: Int)?
        var pacedReleaseProgress: Double? { trackpadCatchUp == nil ? nil : lastTrackpadFrame?.progress }

        func beginLiveTracking(at time: TimeInterval) {
            guard !runsWithoutFingers, !directTouch else { return }
            trackpadStart = (motion.progress(at: time), 0)
            lastTrackpadFrame = (0, time)
            trackpadCatchUp = nil
        }

        func presentedProgress(
            at time: TimeInterval, onDisplayTick: Bool = false, frameDuration: TimeInterval = 0
        ) -> Double {
            let blending = trackpadStart != nil
            let value = recognitionAdjustedProgress(motion.progress(at: time), onDisplayTick: onDisplayTick)
            guard onDisplayTick, let last = lastTrackpadFrame else { return value }
            let travel = Double(stride)
            var presented = value
            if !blending, motion.target == nil, travel > 0 {
                if abs(motion.velocity(at: time)) * travel < Self.trackpadHoldSpeed {
                    // Slow intentional travel still moves beyond the resting finger's slack.
                    let slop = Self.trackpadHoldSlop / travel
                    presented = last.progress.clamped(to: (value - slop)...(value + slop))
                }
                presented = paceTrackpadCatchUp(to: presented, from: last.progress, travel: travel,
                                                interval: time - last.time, frameDuration: frameDuration)
            } else {
                trackpadCatchUp = nil
            }
            lastTrackpadFrame = (presented, time)
            return presented
        }

        private func paceTrackpadCatchUp(
            to target: Double, from previous: Double, travel: Double, interval: Double, frameDuration: Double
        ) -> Double {
            if frameDuration > 0, interval > 1.5 * frameDuration {
                let delta = target - previous
                let delayed = min(abs(delta) / 2, 24 / travel)
                if delayed * travel > Self.trackpadHoldSlop {
                    // Limit the catch-up after a missed frame without delaying normal finger tracking.
                    let offset = delta < 0 ? -delayed : delayed
                    trackpadCatchUp = (offset, 3)
                    return target - offset
                }
            }
            guard let catchUp = trackpadCatchUp else { return target }
            let frames = catchUp.frames - 1
            let offset = catchUp.offset * Double(frames) / Double(catchUp.frames)
            let paced = (target - offset).clamped(to: min(previous, target)...max(previous, target))
            trackpadCatchUp = paced == target || frames == 0 ? nil : (target - paced, frames)
            return paced
        }

        private func recognitionAdjustedProgress(_ value: Double, onDisplayTick: Bool) -> Double {
            guard var start = trackpadStart else { return value }
            // The display link samples a future deadline. Elapsed time from gesture
            // recognition can spend most of a time-based blend on the first frame.
            if onDisplayTick { start.displayedFrames += 1 }
            if start.displayedFrames >= Self.trackpadRecognitionFrames {
                trackpadStart = nil
                return value
            }
            trackpadStart = start
            let fraction = Double(start.displayedFrames) / Double(Self.trackpadRecognitionFrames)
            return value - start.progress * (1 - Double(WorkspaceSwipeMotion.smoothOpacity(fraction)))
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
        var canUseBatchTransforms: Bool { axis == .vertical && !directTouch && input != .releasedSwipe }
        var pendingSwitches: [PendingSwitch] = []
        var animatesAfterCommit: Bool { isKeyboard && !captureFree }
        var motionFinished = false
        var deferredHandoffConfirmation: Bool?

        @MainActor
        func destinationMotion(_ motion: MotionSnapshot) -> MotionSnapshot {
            guard isKeyboard, liveSlide?.usesBatchTransforms == true else { return motion }
            // Leave room for Dock to verify the batch landing within the keyboard switch's usual duration.
            return MotionSnapshot(animationsEnabled: motion.animationsEnabled, animationSpeed: motion.animationSpeed * 1.08)
        }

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
