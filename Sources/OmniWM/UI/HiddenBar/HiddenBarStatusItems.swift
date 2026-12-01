// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class HiddenBarStatusItems {
    private weak var omniButton: NSStatusBarButton?

    func ownsStatusItemWindow(_ window: NSWindow) -> Bool {
        window === omniButton?.window
    }

    func containsStatusItem(at point: CGPoint) -> Bool {
        guard let button = omniButton, let window = button.window, window.isVisible else { return false }
        return button.bounds.contains(button.convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func bind(omniButton: NSStatusBarButton) {
        self.omniButton = omniButton
    }
}
