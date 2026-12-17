// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Cocoa

final class QuakeTerminalWindow: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }

    override var contentLayoutRect: NSRect {
        NSRect(origin: .zero, size: frame.size)
    }

    var initialFrame: NSRect?
    var isAnimating: Bool = false

    private var previewSessions: Set<UUID> = []
    private static let previewLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)

    // Keep the terminal ordered in and preserve focus. Multiple Overview
    // displays can share the same floating terminal.
    func lowerForPreviews(_ session: UUID) {
        guard !isAnimating, attachedSheet == nil, level == .floating || !previewSessions.isEmpty else { return }
        if previewSessions.isEmpty { level = Self.previewLevel }
        previewSessions.insert(session)
    }

    func restoreAfterPreviews(_ session: UUID) {
        guard previewSessions.remove(session) != nil, previewSessions.isEmpty else { return }
        if level == Self.previewLevel { level = .floating }
    }

    convenience init() {
        self.init(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        setup()
    }

    private func setup() {
        identifier = NSUserInterfaceItemIdentifier(rawValue: "com.omniwm.quakeTerminal")
        setAccessibilitySubrole(.floatingWindow)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        tabbingMode = .disallowed
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if isAnimating {
            super.setFrame(initialFrame ?? frameRect, display: flag)
        } else {
            super.setFrame(frameRect, display: flag)
        }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
