// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class WorkspaceSwipeMotionTests: XCTestCase {
    func testUpwardExitClearsDisplayBeforeLateTitleBarClamp() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 0)
        motion.animateToDestination(startTime: 1, motion: .enabled)
        // 3440x1440 display, 30-point menu inset, 44-point workspace bar.
        let progress = motion.progress(at: 1.105)
        let stride = 1410.0 * 1.1
        XCTAssertLessThan(progress * stride, 1440)
        XCTAssertGreaterThanOrEqual(motion.upwardExitProgress(progress) * stride, 1440)
        XCTAssertEqual(motion.upwardExitProgress(0.5), 0.5)
        XCTAssertEqual(motion.upwardExitProgress(0.99), 1)
        XCTAssertEqual(motion.upwardExitProgress(1.1), 1.1)
    }

    func testUpwardExitDoesNotJumpAtReleaseOrChangeCancellation() {
        for commit in [false, true] {
            let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 0)
            motion.update(cumulativeUnits: 210, timestamp: 0.2)
            XCTAssertEqual(motion.upwardExitProgress(0.7), 0.7)
            XCTAssertTrue(motion.release(timestamp: 0.21, allowFlick: commit, animationTime: 1))
            XCTAssertEqual(motion.upwardExitProgress(0.7), 0.7)
            XCTAssertEqual(motion.upwardExitProgress(0.7001), 0.7001, accuracy: 0.0000001)
            if commit {
                XCTAssertGreaterThan(motion.upwardExitProgress(0.8), 0.8)
            } else {
                XCTAssertEqual(motion.upwardExitProgress(0.8), 0.8)
            }
        }
    }

    func testQueuedSwitchShortensLandingWithoutJumpingOrRestarting() {
        let regular = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 0)
        let rapid = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 0)
        for motion in [regular, rapid] {
            motion.animateToDestination(startTime: 1, motion: .enabled)
        }
        rapid.expediteLanding(at: 1.04)
        XCTAssertEqual(rapid.progress(at: 1.04), regular.progress(at: 1.04), accuracy: 0.00001)
        XCTAssertEqual(rapid.velocity(at: 1.04), regular.velocity(at: 1.04), accuracy: 0.00001)
        XCTAssertGreaterThan(rapid.progress(at: 1.08), regular.progress(at: 1.08))
        let next = rapid.progress(at: 1.11)
        rapid.expediteLanding(at: 1.08)
        XCTAssertEqual(rapid.progress(at: 1.11), next)
    }

    func testKeyboardSwitchKeepsItsDestinationWhileWaitingForStagedWindows() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        XCTAssertTrue(motion.animateToDestination(startTime: 1, motion: .enabled, waitingForPlacement: true))
        XCTAssertEqual(motion.target, 1)
        XCTAssertFalse(motion.update(cumulativeUnits: 90, timestamp: 1.1))
        XCTAssertFalse(motion.release(timestamp: 1.1, allowFlick: false, animationTime: 1.1))
        XCTAssertEqual(motion.progress(at: 1.20), 0)
        XCTAssertFalse(motion.isComplete(at: 1.20))
        motion.startDestinationSpring(at: 1.20, motion: .enabled)
        XCTAssertEqual(motion.progress(at: 1.20), 0)
        XCTAssertGreaterThan(motion.progress(at: 1.23), 0)
        XCTAssertTrue(motion.isComplete(at: 3))
    }

    func testRecognitionMovementCommitsSingleFrameFlickWithoutProgressJump() {
        let frameInterval = 1.0 / 128
        let recognitionTime = 1 + frameInterval
        let movement = 4.0
        let motion = WorkspaceSwipeMotion(
            cumulativeUnits: movement, timestamp: recognitionTime,
            recognitionMovement: SwipeEvent(delta: movement, timestamp: 1)
        )

        let trackedVelocity = movement / WorkspaceSwipeMotion.travelUnits / (recognitionTime - 1)
        let releaseTime = 100.0

        XCTAssertEqual(motion.progress(at: recognitionTime), 0)
        XCTAssertEqual(motion.velocity(at: recognitionTime), trackedVelocity)
        XCTAssertTrue(motion.release(
            timestamp: recognitionTime + frameInterval, allowFlick: true, animationTime: releaseTime
        ))
        XCTAssertEqual(motion.target, 1)
        let committed = SpringAnimation(
            from: 0, to: 1, initialVelocity: trackedVelocity, startTime: releaseTime,
            config: MotionSnapshot.enabled.scaled(WorkspaceSwipeMotion.springConfig)
        )
        XCTAssertEqual(motion.velocity(at: releaseTime), committed.velocity(at: releaseTime))
    }

    func testLiveTrackpadRecognitionCatchesUpAcrossDisplayTicksEvenWhenFirstTickIsLate() {
        let flight = makeLiveTrackpadFlight()
        flight.beginLiveTracking(at: 100)
        var previous = flight.presentedProgress(at: 100)
        XCTAssertEqual(previous, 0)
        for tick in 1...4 {
            let time = 100.05 + Double(tick - 1) / 120
            XCTAssertTrue(flight.motion.update(cumulativeUnits: 17.17 + 2 * Double(tick), timestamp: 1 + Double(tick) / 120))
            XCTAssertEqual(flight.presentedProgress(at: time) - previous, 2 / WorkspaceSwipeMotion.travelUnits, accuracy: 0.0001,
                           "Between ticks only new finger travel should affect presentation")
            let progress = flight.presentedProgress(at: time, onDisplayTick: true)
            XCTAssertGreaterThan(progress, previous)
            XCTAssertLessThan((progress - previous) * flight.stride, 35)
            previous = progress
        }
        XCTAssertEqual(previous, flight.motion.progress(at: 101), accuracy: 0.0001)
    }

    func testLiveTrackpadHoldFiltersSmallDriftWithoutHoldingIntentionalMovementOrRelease() {
        let flight = makeLiveTrackpadFlight()
        flight.beginLiveTracking(at: 1)
        for tick in 1...4 { _ = flight.presentedProgress(at: 1 + Double(tick) / 120, onDisplayTick: true) }

        func render(_ units: Double, at time: TimeInterval) -> Double {
            XCTAssertTrue(flight.motion.update(cumulativeUnits: units, timestamp: time))
            return flight.presentedProgress(at: time, onDisplayTick: true)
        }
        let held = render(75, at: 1.08)
        XCTAssertEqual(held, 0.25, accuracy: 0.0001)
        _ = render(75, at: 1.3)
        _ = render(75, at: 1.4)
        XCTAssertEqual(render(75.3, at: 1.46), held)
        XCTAssertEqual(render(74.8, at: 1.53), held)
        XCTAssertEqual(render(75.4, at: 1.60), held)

        // Keep the preceding reverse drift sample in the 150 ms velocity window.
        XCTAssertTrue(flight.motion.update(cumulativeUnits: 76.1, timestamp: 1.67))
        let speed = abs(flight.motion.velocity(at: 1.67)) * Double(flight.stride)
        XCTAssertGreaterThan(speed, 0)
        XCTAssertLessThan(speed, 48)
        let slow = flight.presentedProgress(at: 1.67, onDisplayTick: true)
        XCTAssertGreaterThan(slow, held)
        XCTAssertEqual((flight.motion.progress(at: 1.67) - slow) * Double(flight.stride), 3, accuracy: 0.0001)

        XCTAssertTrue(flight.motion.update(cumulativeUnits: 79, timestamp: 1.68))
        XCTAssertGreaterThan(abs(flight.motion.velocity(at: 1.68)) * Double(flight.stride), 48)
        let fast = flight.presentedProgress(at: 1.68, onDisplayTick: true)
        XCTAssertEqual(fast, flight.motion.progress(at: 1.68))
        XCTAssertEqual(render(79.3, at: 2), fast)
        XCTAssertTrue(flight.motion.release(timestamp: 2.02, allowFlick: true, animationTime: 2.02))
        XCTAssertEqual(flight.presentedProgress(at: 2.02, onDisplayTick: true), flight.motion.progress(at: 2.02))
    }

    func testLiveTrackpadSpreadsMissedFrameTravelAndThenTracksNormally() {
        let flight = makeLiveTrackpadFlight()
        let frame = 1.0 / 120
        let stride = Double(flight.stride)
        flight.beginLiveTracking(at: 1)

        func render(_ points: Double, tick: Double) -> Double {
            let time = 1 + tick * frame
            let units = points / stride * WorkspaceSwipeMotion.travelUnits
            XCTAssertTrue(flight.motion.update(cumulativeUnits: units, timestamp: time))
            return flight.presentedProgress(at: time, onDisplayTick: true, frameDuration: frame) * stride
        }
        for tick in 1...4 { _ = render(100, tick: Double(tick)) }
        XCTAssertEqual(render(122, tick: 5), 122, accuracy: 0.001)
        XCTAssertEqual(render(166, tick: 7.5), 144, accuracy: 0.001)

        var previous = 144.0
        for step in 1...3 {
            let presented = render(166 + 22 * Double(step), tick: 7.5 + Double(step))
            XCTAssertEqual(presented - previous, 22 + 22.0 / 3, accuracy: 0.001)
            previous = presented
        }
        XCTAssertNil(flight.pacedReleaseProgress)
        XCTAssertEqual(render(254, tick: 11.5), 254, accuracy: 0.001)
    }

    func testReleaseDuringTrackpadCatchUpStartsAtPresentedPositionButProjectsRawInput() {
        let flight = makeLiveTrackpadFlight()
        let frame = 1.0 / 120
        flight.beginLiveTracking(at: 1)
        for tick in 1...4 {
            _ = flight.presentedProgress(at: 1 + Double(tick) * frame, onDisplayTick: true, frameDuration: frame)
        }
        XCTAssertTrue(flight.motion.update(cumulativeUnits: 151, timestamp: 1.06))
        let paced = flight.presentedProgress(at: 1.06, onDisplayTick: true, frameDuration: frame)
        XCTAssertLessThan(paced, 0.5)
        XCTAssertEqual(flight.pacedReleaseProgress, paced)
        // Expire input velocity so the raw and presented positions would pick different destinations.
        XCTAssertTrue(flight.motion.release(timestamp: 1.22, allowFlick: true, animationTime: 10,
                                            presentedProgress: flight.pacedReleaseProgress))
        XCTAssertEqual(flight.motion.target, 1)
        XCTAssertEqual(flight.presentedProgress(at: 10, onDisplayTick: true, frameDuration: frame), paced)
    }

    private func makeLiveTrackpadFlight() -> WorkspaceSwipePresentation.Flight {
        let frame = CGRect(x: 0, y: 0, width: 1800, height: 1128)
        let monitor = Monitor(id: .init(displayId: 1), displayId: 1, frame: frame, visibleFrame: frame,
                              hasNotch: true, name: "Swipe test")
        let source = WorkspaceSwipePresentation.Workspace(id: UUID(), items: [])
        let destination = WorkspaceSwipePresentation.Workspace(id: UUID(), items: [])
        return WorkspaceSwipePresentation.Flight(
            preparation: .init(monitor: monitor, frame: frame, source: source, previous: nil, next: destination),
            destination: destination, axis: .vertical, cumulative: 17.17, isNext: true,
            timestamp: 1, recognitionMovement: .init(delta: 2, timestamp: 0.992), captureFree: true
        )
    }

    func testSlowRecognitionUsesRecentMovementInsteadOfWholeContactDisplacement() {
        let motion = WorkspaceSwipeMotion(
            cumulativeUnits: 20, timestamp: 2,
            recognitionMovement: SwipeEvent(delta: 2, timestamp: 1.95)
        )

        XCTAssertEqual(motion.velocity(at: 2), 2 / WorkspaceSwipeMotion.travelUnits / (2 - 1.95))
        XCTAssertTrue(motion.release(timestamp: 2.01, allowFlick: true, animationTime: 100))
        XCTAssertEqual(motion.target, 0)
        XCTAssertTrue(motion.isComplete(at: 100))
    }

    func testRecognitionVelocityExpiresWithItsStartingSample() {
        for releaseTime in [1.16, 1.30] {
            let motion = WorkspaceSwipeMotion(
                cumulativeUnits: 20, timestamp: 1.1,
                recognitionMovement: SwipeEvent(delta: 20, timestamp: 1)
            )

            XCTAssertTrue(motion.release(timestamp: releaseTime, allowFlick: true, animationTime: 100))
            XCTAssertEqual(motion.target, 0)
            XCTAssertEqual(motion.velocity(at: 100), 0)
        }
    }

    func testInvalidRecognitionIntervalDoesNotSeedVelocity() {
        for previousTime in [Double.nan, -Double.infinity, 1, 1.1] {
            let motion = WorkspaceSwipeMotion(
                cumulativeUnits: 180, timestamp: 1,
                recognitionMovement: SwipeEvent(delta: 180, timestamp: previousTime)
            )
            XCTAssertEqual(motion.velocity(at: 1), 0)
            motion.release(timestamp: 1.01, allowFlick: true, animationTime: 100)
            XCTAssertEqual(motion.target, 0)
        }
    }

    func testTrackingStartsAtRecognitionBaselineAndFollowsFinger() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 24, timestamp: 1)

        XCTAssertEqual(motion.progress(at: 1), 0)
        XCTAssertTrue(motion.update(cumulativeUnits: 174, timestamp: 1.1))
        XCTAssertEqual(motion.progress(at: 1.1), 0.5)
        XCTAssertTrue(motion.update(cumulativeUnits: 324, timestamp: 1.2))
        XCTAssertEqual(motion.progress(at: 1.2), 1)
        XCTAssertNil(motion.target)
        XCTAssertFalse(motion.isComplete(at: 5))
    }

    func testReversalCancelsAfterCrossingHalfway() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 210, timestamp: 1.1)
        motion.update(cumulativeUnits: 210, timestamp: 1.18)
        motion.update(cumulativeUnits: 120, timestamp: 1.25)

        XCTAssertTrue(motion.release(timestamp: 1.26, allowFlick: true, animationTime: 1.26))
        XCTAssertEqual(motion.target, 0)
        XCTAssertEqual(motion.progress(at: 1.26), 120 / WorkspaceSwipeMotion.travelUnits)
        XCTAssertEqual(motion.progress(at: 5), 0)
        XCTAssertTrue(motion.isComplete(at: 5))
    }

    func testReleaseWithoutMovementCompletesWithCancellationTarget() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 24, timestamp: 1)

        XCTAssertTrue(motion.release(timestamp: 1.1, allowFlick: true, animationTime: 1.1))
        XCTAssertEqual(motion.target, 0)
        XCTAssertEqual(motion.progress(at: 1.1), 0)
        XCTAssertTrue(motion.isComplete(at: 1.1))
    }

    func testQuickFlickCommitsBeforeHalfway() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 60, timestamp: 1.04)

        XCTAssertTrue(motion.release(timestamp: 1.05, allowFlick: true, animationTime: 1.05))
        XCTAssertEqual(motion.target, 1)
        XCTAssertEqual(motion.progress(at: 1.05), 1 + (60 / WorkspaceSwipeMotion.travelUnits - 1))
        XCTAssertGreaterThan(motion.progress(at: 1.10), 0.2)
        XCTAssertEqual(motion.progress(at: 5), 1)
    }

    func testHeldReleaseDropsVelocityOnBothSidesOfCommitThreshold() {
        let cases: [(units: Double, update: TimeInterval, release: TimeInterval, target: Double)] = [
            (60, 1.04, 1.30, 0), (180, 1.10, 1.40, 1)
        ]
        for entry in cases {
            let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
            motion.update(cumulativeUnits: entry.units, timestamp: entry.update)
            motion.release(timestamp: entry.release, allowFlick: true, animationTime: entry.release)
            XCTAssertEqual(motion.target, entry.target)
            XCTAssertEqual(motion.velocity(at: entry.release), 0)
            if entry.target == 0 {
                XCTAssertLessThan(motion.progress(at: 1.40), 0.2)
            }
        }
    }

    func testDisallowedFlickCancelsRegardlessOfProgress() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 240, timestamp: 1.04)

        motion.release(timestamp: 1.05, allowFlick: false, animationTime: 1.05)

        XCTAssertEqual(motion.target, 0)
        XCTAssertEqual(motion.progress(at: 5), 0)
    }

    func testCatchingSpringPreservesProgressAndResetsFingerOrigin() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 90, timestamp: 1.1)
        motion.release(timestamp: 1.11, allowFlick: true, animationTime: 1.11)
        let caughtProgress = motion.progress(at: 1.16)

        XCTAssertTrue(motion.catchMotion(cumulativeUnits: 42, timestamp: 1.16, animationTime: 1.16))
        XCTAssertEqual(motion.progress(at: 1.16), caughtProgress)
        XCTAssertEqual(motion.progress(at: 2), caughtProgress)
        XCTAssertEqual(motion.velocity(at: 1.16), 0)
        XCTAssertNil(motion.target)
        XCTAssertTrue(motion.update(cumulativeUnits: 42, timestamp: 1.17))
        XCTAssertEqual(motion.progress(at: 1.17), caughtProgress)
        motion.update(cumulativeUnits: 12, timestamp: 1.18)
        XCTAssertEqual(motion.progress(at: 1.18), caughtProgress - 0.1)
    }

    func testReleaseAndCatchKeepGestureAndAnimationClocksSeparate() {
        for (gestureStart, animationStart) in [(1673.0, 288343.0), (288343.0, 1673.0)] {
            let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: gestureStart)
            motion.update(cumulativeUnits: 60, timestamp: gestureStart + 0.04)
            XCTAssertTrue(motion.release(
                timestamp: gestureStart + 0.05, allowFlick: true, animationTime: animationStart
            ))
            XCTAssertEqual(motion.target, 1)
            XCTAssertEqual(motion.progress(at: animationStart), 1 + (60 / WorkspaceSwipeMotion.travelUnits - 1))
            XCTAssertFalse(motion.isComplete(at: animationStart + 0.01))
            let caught = motion.progress(at: animationStart + 0.05)
            XCTAssertGreaterThan(caught, 0.2)
            XCTAssertLessThan(caught, 1)

            XCTAssertTrue(motion.catchMotion(
                cumulativeUnits: 20, timestamp: gestureStart + 0.10, animationTime: animationStart + 0.05
            ))
            XCTAssertEqual(motion.progress(at: animationStart + 1), caught)
            XCTAssertNil(motion.target)
            motion.update(cumulativeUnits: 20, timestamp: gestureStart + 0.11)
            XCTAssertEqual(motion.progress(at: animationStart + 1), caught)
            XCTAssertTrue(motion.release(
                timestamp: gestureStart + 0.30, allowFlick: false, animationTime: animationStart + 1
            ))
            XCTAssertFalse(motion.isComplete(at: animationStart + 1.01))
            XCTAssertTrue(motion.isComplete(at: animationStart + 2))
            XCTAssertEqual(motion.progress(at: animationStart + 2), 0)
        }
    }

    func testRubberBandResistsOverscrollOnBothEnds() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: -300, timestamp: 1.1)
        let lower = motion.progress(at: 1.1)
        XCTAssertLessThan(lower, 0)
        XCTAssertGreaterThan(lower, -0.3)

        motion.update(cumulativeUnits: 600, timestamp: 1.2)
        let upper = motion.progress(at: 1.2)
        XCTAssertGreaterThan(upper, 1)
        XCTAssertLessThan(upper, 1.3)
        XCTAssertEqual(upper, 1 - lower)
        motion.update(cumulativeUnits: .greatestFiniteMagnitude, timestamp: 1.3)
        XCTAssertEqual(motion.progress(at: 1.3), 1.3)
        motion.release(timestamp: 1.31, allowFlick: true, animationTime: 1.31)
        XCTAssertTrue(WorkspaceSwipeMotion.progressBounds.contains(motion.progress(at: 1.32)))
    }

    func testCatchingOverscrollDoesNotJumpAtNextUnmovedSample() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 450, timestamp: 1.1)
        let progress = motion.progress(at: 1.1)

        motion.catchMotion(cumulativeUnits: 0, timestamp: 1.2, animationTime: 1.2)
        motion.update(cumulativeUnits: 0, timestamp: 1.3)

        XCTAssertEqual(motion.progress(at: 1.3), progress)
    }

    func testInvalidOrDecreasingInputDoesNotChangeTracking() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 90, timestamp: 1.1)

        XCTAssertFalse(motion.update(cumulativeUnits: .nan, timestamp: 1.2))
        XCTAssertFalse(motion.update(cumulativeUnits: 120, timestamp: .infinity))
        XCTAssertFalse(motion.update(cumulativeUnits: 120, timestamp: 1.09))
        XCTAssertFalse(motion.release(timestamp: .nan, allowFlick: true, animationTime: .nan))
        XCTAssertFalse(motion.release(timestamp: 1.09, allowFlick: true, animationTime: 1.09))
        XCTAssertFalse(motion.catchMotion(cumulativeUnits: .infinity, timestamp: 1.2, animationTime: 1.2))
        XCTAssertFalse(motion.catchMotion(cumulativeUnits: 0, timestamp: 1.09, animationTime: 1.09))
        XCTAssertEqual(motion.progress(at: 1.2), 0.3)
        XCTAssertNil(motion.target)
        XCTAssertTrue(motion.update(cumulativeUnits: 120, timestamp: 1.2))
        XCTAssertEqual(motion.progress(at: 1.2), 0.4)
    }

    func testReleasedMotionRejectsSamplesUntilCaughtAndInvalidQueriesStayFinite() {
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 1)
        motion.update(cumulativeUnits: 90, timestamp: 1.1)
        motion.release(timestamp: 1.11, allowFlick: true, animationTime: 1.11)

        XCTAssertFalse(motion.update(cumulativeUnits: 120, timestamp: 1.2))
        XCTAssertFalse(motion.release(timestamp: 1.2, allowFlick: false, animationTime: 1.2))
        XCTAssertEqual(motion.target, 1)
        XCTAssertEqual(motion.progress(at: .nan), 0.3)
        XCTAssertEqual(motion.progress(at: 0), 1 + (90 / WorkspaceSwipeMotion.travelUnits - 1))
        XCTAssertTrue(motion.velocity(at: .infinity).isFinite)
        XCTAssertFalse(motion.isComplete(at: .nan))
    }
}
