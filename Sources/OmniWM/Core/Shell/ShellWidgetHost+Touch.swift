// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension ShellWidgetHost {
    struct DirectTouch {
        let session: MultitouchContactSession
        weak var surface: ShellWidgetSurface?
    }

    func handleDirectTouch(_ snapshot: MouseEventHandler.GestureEventSnapshot) -> Bool {
        guard let session = snapshot.contactSession, session.isTouchScreen,
              let phase = ShellSurfaceView.phase(NSEvent.Phase(rawValue: snapshot.phaseRawValue))
        else { return false }
        let count = MouseEventHandler.activeTouchCount(in: snapshot.touches)
        if phase == .began {
            cancelDirectTouch()
            guard count == 1, let point = snapshot.directDisplayLocation else { return false }
            let popoutSurface = popout.flatMap { $0.contains(screenPoint: point) ? $0.surface : nil }
            let surfaces = [popoutSurface].compactMap { $0 } + (drawer?.sections.map(\.surface) ?? [])
            for surface in surfaces {
                guard let local = localTouchPoint(point, on: surface), surface.shownBounds.contains(local),
                      surface.beginDirectTouch(at: local, timestamp: snapshot.timestamp)
                else { continue }
                directTouch = DirectTouch(session: session, surface: surface)
                return true
            }
            return false
        }
        guard let touch = directTouch, touch.session == session else { return false }
        guard let surface = touch.surface, surface.directTouch != nil, count <= 1 else {
            cancelDirectTouch()
            return true
        }
        let local = snapshot.directDisplayLocation.flatMap { localTouchPoint($0, on: surface) }
        if phase == .ended || phase == .cancelled { directTouch = nil }
        surface.updateDirectTouch(at: local, phase: phase, timestamp: snapshot.timestamp)
        return true
    }

    func cancelDirectTouch() {
        let surface = directTouch?.surface
        directTouch = nil
        surface?.updateDirectTouch(at: nil, phase: .cancelled, timestamp: CACurrentMediaTime())
    }

    private func localTouchPoint(_ point: CGPoint, on surface: ShellWidgetSurface) -> CGPoint? {
        guard let window = surface.view.window, window.isVisible else { return nil }
        return surface.view.convert(window.convertPoint(fromScreen: point), from: nil)
    }
}
