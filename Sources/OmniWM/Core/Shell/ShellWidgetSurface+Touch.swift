// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct ShellDirectTouch {
    let start: CGPoint
    var point: CGPoint
    var moved = false
}

extension ShellWidgetSurface {
    func hasScrollGesture(at point: CGPoint) -> Bool {
        element(at: point) {
            ($0.gestureAction != 0 || $0.gestureTrack != 0) && $0.gesture.axis != .none && $0.gesture.source != .pointer
        }.slot >= 0
    }

    func beginDirectTouch(at point: CGPoint, timestamp: TimeInterval) -> Bool {
        guard hasScrollGesture(at: point) else { return false }
        // The touch device may have already emitted a primary mouse down.
        cancelInput(hover: false)
        directTouch = ShellDirectTouch(start: point, point: point)
        let event = ShellEvent(button: .none, precise: true, phase: .began, kind: .scroll)
        _ = scroll(at: point, event: event, timestamp: timestamp)
        return true
    }

    func updateDirectTouch(at point: CGPoint?, phase: ShellEvent.Phase, timestamp: TimeInterval) {
        guard var touch = directTouch else { return }
        let point = point ?? touch.point
        let delta = CGPoint(x: touch.point.x - point.x, y: touch.point.y - point.y)
        touch.point = point
        touch.moved = touch.moved || hypot(point.x - touch.start.x, point.y - touch.start.y) >= Self.dragThreshold
        let finished = phase == .ended || phase == .cancelled
        directTouch = finished ? nil : touch
        let event = ShellEvent(
            button: .none, dx: Double(delta.x), dy: Double(delta.y), precise: true, phase: phase, kind: .scroll
        )
        _ = scroll(at: touch.start, event: event, content: delta, timestamp: timestamp)
        if finished { consumesScrollMomentum = false }
        if phase == .ended, !touch.moved {
            press(at: touch.start, timestamp: timestamp)
            release(at: point, timestamp: timestamp)
        }
    }
}
