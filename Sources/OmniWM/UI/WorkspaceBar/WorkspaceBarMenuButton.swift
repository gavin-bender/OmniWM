// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
enum WorkspaceBarMenuButton {
    static func contains(_ event: NSEvent?, in window: NSWindow) -> Bool {
        guard let event, event.window === window else { return false }
        return contains(windowPoint: event.locationInWindow, in: window)
    }

    static func contains(windowPoint: CGPoint, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        let point = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        var view = content.hitTest(point)
        while let candidate = view {
            if let shell = candidate as? ShellSurfaceView {
                return shell.command(atWindowPoint: windowPoint) == ShellRequest.statusMenuCommand
            }
            view = candidate.superview
        }
        return false
    }
}
