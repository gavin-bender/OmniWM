// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum LockScreenLayout {
    static func matches(
        selected: String?, uuid: String?, builtIn: Bool, mirrored: Bool
    ) -> Bool {
        guard !mirrored else { return false }
        if let selected { return uuid == selected }
        return builtIn
    }

    // Keep the clock column and lower half completely outside the window, including
    // on displays with a negative origin. A smaller display gets just the cover.
    static func frame(on screen: CGRect, width: CGFloat, expanded: Bool = false) -> CGRect? {
        let available = screen.width / 2 - max(225, screen.width * 0.18) - 36
        guard available >= 104, screen.height >= 480 else { return nil }
        let wide = expanded && available >= 344 && screen.height >= 860
        let height = wide ? min(420, screen.height / 2 - 100) : 104
        let width = wide ? min(available, 460) : (available >= width ? width : 104)
        return CGRect(x: screen.minX + 36, y: screen.maxY - 88 - height, width: width, height: height)
    }
}

@MainActor
final class LockScreenMediaPanel: LockScreenMediaPresenting {
    private var panel: NSPanel?
    private var space: LockScreenSpace?
    private var display: CGDirectDisplayID?
    private let card = LockScreenCardView()
    // No real display combination has completed the expanded authentication checks yet.
    private let verifiedExpansion: (NSScreen) -> Bool
    private let transport: LockScreenTransport?

    init(verifiedExpansion: @escaping (NSScreen) -> Bool = { _ in false }, transport: LockScreenTransport? = nil) {
        self.verifiedExpansion = verifiedExpansion
        self.transport = transport
    }

    func show(_ content: LockScreenContent, displayUUID: String?) -> Bool {
        let screens = NSScreen.screens
        let candidates = screens.filter { screen in
            guard let id = screen.displayId else { return false }
            return LockScreenLayout.matches(
                selected: displayUUID, uuid: displayUUID == nil ? nil : SkyLight.displayUUID(for: id),
                builtIn: CGDisplayIsBuiltin(id) != 0, mirrored: CGDisplayIsInMirrorSet(id) != 0
            )
        }
        guard candidates.count == 1, let screen = candidates.first, let id = screen.displayId,
              let frame = LockScreenLayout.frame(
                  on: screen.frame, width: content.compactWidth,
                  expanded: content.backdrop != nil && verifiedExpansion(screen)
              ), frame.width > 104 || content.cover != nil || content.backdrop != nil else {
            hide()
            return true
        }
        if display != id { hide() }
        if panel == nil {
            let candidate = LockScreenPanel(frame: frame)
            candidate.contentView = card
            candidate.orderFrontRegardless()
            guard let space = LockScreenSpace(window: candidate.windowNumber) else {
                candidate.orderOut(nil)
                candidate.close()
                return false
            }
            self.space = space
            panel = candidate
            display = id
        }
        guard let panel else { return false }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        guard panel.frame == frame else {
            hide()
            return false
        }
        card.update(content)
        panel.alphaValue = 1
        if let details = content.details {
            transport?.show(below: frame, on: screen.frame, playing: details.playing)
        } else {
            transport?.hide()
        }
        return true
    }

    func hide() {
        transport?.hide()
        panel?.orderOut(nil)
        card.update(nil)
        space = nil
        panel?.close()
        panel = nil
        display = nil
    }

    isolated deinit { hide() }
}

final class LockScreenPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        canBecomeVisibleWithoutLogin = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        alphaValue = 0
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
    }
}

// Settings hosts the same view with sample content, without creating a panel or a Space.
final class LockScreenCardView: NSView {
    private let surface = CALayer()
    private let shade = CAGradientLayer()
    private let cover = CALayer()
    private let track = NSTextField(labelWithString: "")
    private let artist = NSTextField(labelWithString: "")
    private let lyric = NSTextField(labelWithString: "")
    private let status = NSImageView()
    private let rail = CALayer()
    private let fill = CALayer()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 344, height: 104))
        surface.cornerRadius = 22
        surface.cornerCurve = .continuous
        surface.masksToBounds = true
        surface.contentsGravity = .resizeAspectFill
        surface.backgroundColor = CGColor(gray: 0.075, alpha: 0.92)
        surface.borderColor = CGColor(gray: 1, alpha: 0.16)
        surface.borderWidth = 0.5
        layer = surface
        wantsLayer = true
        shade.colors = [CGColor(gray: 0, alpha: 0.16), CGColor(gray: 0, alpha: 0.74)]
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 0.45, y: 0.5)
        surface.addSublayer(shade)
        cover.masksToBounds = true
        cover.cornerRadius = 12
        cover.contentsGravity = .resizeAspectFill
        surface.addSublayer(cover)
        track.font = .systemFont(ofSize: 16, weight: .semibold)
        track.textColor = .white
        artist.font = .systemFont(ofSize: 14)
        artist.textColor = .white.withAlphaComponent(0.8)
        lyric.font = .systemFont(ofSize: 13, weight: .medium)
        lyric.textColor = .white
        for label in [track, artist, lyric] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        status.contentTintColor = .white
        addSubview(status)
        rail.backgroundColor = CGColor(gray: 1, alpha: 0.2)
        rail.cornerRadius = 2
        fill.backgroundColor = CGColor(gray: 1, alpha: 0.9)
        fill.cornerRadius = 2
        rail.addSublayer(fill)
        surface.addSublayer(rail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ content: LockScreenContent?) {
        let details = bounds.width >= 344 ? content?.details : nil
        track.stringValue = details?.title ?? ""
        artist.stringValue = details?.artist ?? ""
        lyric.stringValue = details?.lyric ?? ""
        let hasLine = details?.lyric != nil
        lyric.isHidden = !hasLine
        track.isHidden = details == nil
        artist.isHidden = details == nil
        status.image = details.flatMap {
            NSImage(systemSymbolName: $0.playing ? "waveform" : "pause.fill", accessibilityDescription: nil)
        }
        let x: CGFloat = content?.cover == nil || details == nil ? 18 : 104
        track.frame = CGRect(x: x, y: hasLine ? 72 : 60, width: bounds.width - x - 42, height: 21)
        artist.frame = CGRect(x: x, y: hasLine ? 53 : 38, width: bounds.width - x - 18, height: 19)
        lyric.frame = CGRect(x: x, y: 28, width: bounds.width - x - 18, height: 19)
        status.frame = CGRect(x: bounds.width - 36, y: hasLine ? 74 : 62, width: 18, height: 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.contents = content?.backdrop
        shade.frame = bounds
        shade.isHidden = details == nil || content?.backdrop == nil
        let side: CGFloat = details == nil ? min(180, bounds.height - 12, bounds.width - 12) : 76
        cover.frame = details == nil
            ? CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            : CGRect(x: 14, y: 14, width: side, height: side)
        cover.contents = content?.cover
        rail.isHidden = details?.progress == nil
        rail.frame = CGRect(x: x, y: hasLine ? 14 : 22, width: max(0, bounds.width - x - 18), height: 4)
        fill.frame = CGRect(x: 0, y: 0, width: rail.bounds.width * (details?.progress ?? 0), height: 4)
        CATransaction.commit()
    }
}
