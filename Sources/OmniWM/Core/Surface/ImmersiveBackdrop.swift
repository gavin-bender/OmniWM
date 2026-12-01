// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class ImmersiveBackdrop {
    private var windows: [Monitor.ID: ImmersiveBackdropWindow] = [:]

    func apply(_ monitors: [Monitor]) {
        var stale = Set(windows.keys)
        for monitor in monitors {
            stale.remove(monitor.id)
            let window = windows[monitor.id] ?? ImmersiveBackdropWindow(frame: monitor.frame)
            windows[monitor.id] = window
            if window.frame != monitor.frame { window.setFrame(monitor.frame, display: true) }
            if !window.isVisible { window.orderFrontRegardless() }
        }
        for id in stale { windows.removeValue(forKey: id)?.close() }
    }
}

@MainActor
private final class ImmersiveBackdropWindow: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .init(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isExcludedFromWindowsMenu = true
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
        frameRect
    }
}
