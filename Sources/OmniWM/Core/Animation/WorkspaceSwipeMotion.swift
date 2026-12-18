// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

final class WorkspaceSwipeMotion {
    static let travelUnits = 300.0
    static let progressBounds = -0.30 ... 1.30
    private static let resistance = 0.55
    private static let stretch = 0.30
    private static let projectionDecay = 1000 * log(0.997)
    static let springConfig = SpringConfig(
        dampingRatio: 1,
        stiffness: 1000,
        epsilon: 0.0001,
        velocityEpsilon: 0.01
    )

    static func borderOpacity(at progress: Double, incoming: Bool) -> CGFloat {
        let distanceFromMidpoint = incoming ? progress - 0.5 : 0.5 - progress
        return smoothOpacity(distanceFromMidpoint / 0.25)
    }

    static func smoothOpacity(_ fraction: Double) -> CGFloat {
        let t = CGFloat(min(1, max(0, fraction)))
        return t * t * (3 - 2 * t)
    }

    private let tracker = SwipeTracker(historyLimit: 0.150)
    private var originUnits: Double
    private var baselineProgress = 0.0
    private var trackedProgress = 0.0
    private var lastTimestamp: TimeInterval
    private var expedited = false
    private var spring: SpringAnimation?
    private(set) var target: Double?

    init(cumulativeUnits: Double, timestamp: TimeInterval, recognitionMovement: SwipeEvent? = nil,
         includeRecognitionDistance: Bool = false) {
        originUnits = cumulativeUnits.isFinite ? cumulativeUnits : 0
        if includeRecognitionDistance {
            baselineProgress = originUnits / Self.travelUnits
            trackedProgress = Self.rubberBand(baselineProgress)
        }
        lastTimestamp = timestamp.isFinite ? timestamp : 0
        tracker.seed(recognitionMovement.map {
            SwipeEvent(delta: $0.delta / Self.travelUnits, timestamp: $0.timestamp)
        }, endingAt: lastTimestamp)
    }

    // Keep any rubber-band distance already under the fingers when the spring takes over.
    var settlingBounds: ClosedRange<Double> { min(0, trackedProgress)...max(1, trackedProgress) }

    func progress(at timestamp: TimeInterval) -> Double {
        guard let spring, timestamp.isFinite else { return trackedProgress }
        return spring.value(at: timestamp).clamped(to: Self.progressBounds)
    }

    // The incoming workspace eases into place, but the outgoing title bar can
    // snap back to the display top if we ease it to a crawl across that edge.
    // Keep position and velocity continuous at release and at the midpoint.
    func upwardExitProgress(_ progress: Double) -> Double {
        guard target == 1, progress < 1 else { return progress }
        let travel = max(0, progress - max(0.5, trackedProgress))
        return min(1, progress + travel * travel)
    }

    func velocity(at timestamp: TimeInterval) -> Double {
        guard let spring, timestamp.isFinite else { return tracker.velocity() }
        let value = spring.value(at: timestamp)
        guard Self.progressBounds.contains(value) else { return 0 }
        return spring.velocity(at: timestamp)
    }

    func isComplete(at timestamp: TimeInterval) -> Bool {
        timestamp.isFinite && (spring?.isComplete(at: timestamp) ?? false)
    }

    @discardableResult
    func update(cumulativeUnits: Double, timestamp: TimeInterval) -> Bool {
        guard target == nil, accepts(cumulativeUnits: cumulativeUnits, timestamp: timestamp) else { return false }
        let raw = baselineProgress + (cumulativeUnits - originUnits) / Self.travelUnits
        guard raw.isFinite else { return false }
        let progress = Self.rubberBand(raw)
        guard tracker.push(delta: progress - trackedProgress, timestamp: timestamp) else { return false }
        trackedProgress = progress
        lastTimestamp = timestamp
        return true
    }

    @discardableResult
    func release(
        timestamp: TimeInterval,
        allowFlick: Bool,
        animationTime: TimeInterval,
        motion: MotionSnapshot = .enabled,
        presentedProgress: Double? = nil
    ) -> Bool {
        guard target == nil, timestamp.isFinite, timestamp >= lastTimestamp,
              animationTime.isFinite else { return false }
        tracker.push(delta: 0, timestamp: timestamp)
        let velocity = allowFlick ? tracker.velocity() : 0
        let projected = trackedProgress - velocity / Self.projectionDecay
        let destination = allowFlick && projected >= 0.5 ? 1.0 : 0.0
        TrackpadScrollTrace.record(.workspacePresentation(
            renderer: "preview", action: "released", progress: trackedProgress, velocity: velocity,
            projectedProgress: projected, target: destination, allowFlick: allowFlick
        ))
        target = destination
        // Only the spring's starting point changes; projection uses the raw finger position.
        if let presentedProgress { trackedProgress = presentedProgress }
        lastTimestamp = timestamp
        spring = SpringAnimation(
            from: trackedProgress,
            to: destination,
            initialVelocity: velocity,
            startTime: animationTime,
            config: motion.scaled(Self.springConfig)
        )
        return true
    }

    @discardableResult
    func animateToDestination(startTime: TimeInterval, motion: MotionSnapshot, waitingForPlacement: Bool = false) -> Bool {
        guard spring == nil, target == nil, startTime.isFinite else { return false }
        target = 1
        if waitingForPlacement { return true }
        startDestinationSpring(at: startTime, motion: motion)
        return true
    }

    func startDestinationSpring(at startTime: TimeInterval, motion: MotionSnapshot) {
        guard target == 1, spring == nil else { return }
        spring = SpringAnimation(
            from: trackedProgress,
            to: 1,
            startTime: startTime,
            config: landingConfig(motion.scaled(Self.springConfig))
        )
    }

    // When another switch is waiting, shorten the remaining landing while
    // preserving the position and velocity already visible on screen.
    func expediteLanding(at time: TimeInterval) {
        guard target == 1, !expedited else { return }
        expedited = true
        guard let spring, !spring.isComplete(at: time) else { return }
        self.spring = SpringAnimation(from: progress(at: time), to: 1, initialVelocity: velocity(at: time),
                                      startTime: time, config: landingConfig(spring.config))
    }

    private func landingConfig(_ config: SpringConfig) -> SpringConfig {
        guard expedited else { return config }
        return SpringConfig(dampingRatio: config.dampingRatio, stiffness: config.stiffness * 4,
                            epsilon: config.epsilon, velocityEpsilon: config.velocityEpsilon)
    }

    @discardableResult
    func catchMotion(cumulativeUnits: Double, timestamp: TimeInterval, animationTime: TimeInterval) -> Bool {
        guard accepts(cumulativeUnits: cumulativeUnits, timestamp: timestamp),
              animationTime.isFinite else { return false }
        trackedProgress = progress(at: animationTime)
        baselineProgress = Self.rubberBandInverse(trackedProgress)
        originUnits = cumulativeUnits
        lastTimestamp = timestamp
        spring = nil
        target = nil
        tracker.reset()
        tracker.push(delta: 0, timestamp: timestamp)
        return true
    }

    private func accepts(cumulativeUnits: Double, timestamp: TimeInterval) -> Bool {
        cumulativeUnits.isFinite && timestamp.isFinite && timestamp >= lastTimestamp
    }

    private static func rubberBand(_ raw: Double) -> Double {
        if raw < 0 { return -resist(-raw) }
        if raw > 1 { return 1 + resist(raw - 1) }
        return raw
    }

    private static func rubberBandInverse(_ progress: Double) -> Double {
        if progress < 0 { return -unresist(-progress) }
        if progress > 1 { return 1 + unresist(progress - 1) }
        return progress
    }

    private static func resist(_ excess: Double) -> Double {
        stretch / (1 + stretch / (resistance * excess))
    }

    private static func unresist(_ excess: Double) -> Double {
        let bounded = min(excess, stretch - 1e-9)
        return bounded * stretch / (resistance * (stretch - bounded))
    }
}
