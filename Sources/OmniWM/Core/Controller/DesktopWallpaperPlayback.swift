// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import AVFoundation
import ImageIO

@MainActor
final class DesktopWallpaperPlayback {
    private struct Source: Equatable {
        let wallpaper: URL
        let motion: DesktopThemeWallpapers.Motion
    }

    private var source: Source?
    private var image: CGImage?
    private var panels: [CGDirectDisplayID: WallpaperPanel] = [:]

    func show(wallpaper: URL, motion: DesktopThemeWallpapers.Motion, on screens: [NSScreen]) {
        let next = Source(wallpaper: wallpaper, motion: motion)
        if source != next {
            stop()
            guard FileManager.default.isReadableFile(atPath: motion.url.path),
                  let imageSource = CGImageSourceCreateWithURL(wallpaper as CFURL, nil),
                  let still = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
            else { return }
            source = next
            image = still
        }
        guard let image else { return }
        let displays = Set(screens.compactMap(\.displayId))
        for id in panels.keys where !displays.contains(id) {
            panels.removeValue(forKey: id)?.stop()
        }
        for screen in screens {
            guard let id = screen.displayId else { continue }
            let panel = panels[id] ?? WallpaperPanel(frame: screen.frame, image: image, motion: motion)
            panels[id] = panel
            panel.place(on: screen)
        }
    }

    func stop() {
        for panel in panels.values { panel.stop() }
        panels.removeAll()
        image = nil
        source = nil
    }
}

@MainActor
private class DesktopPanel: NSPanel {
    init(frame: CGRect, offset: Int) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .init(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - offset)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isExcludedFromWindowsMenu = true
        backgroundColor = .black
        isReleasedWhenClosed = false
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

@MainActor
private final class WallpaperPanel: DesktopPanel {
    private let player = AVQueuePlayer()
    private let video = AVPlayerLayer()
    private let horizontalFade = CAGradientLayer()
    private let verticalFade = CAGradientLayer()
    private let imageSize: CGSize
    private let motion: DesktopThemeWallpapers.Motion
    private var loop: AVPlayerLooper?

    init(frame: CGRect, image: CGImage, motion: DesktopThemeWallpapers.Motion) {
        self.motion = motion
        imageSize = CGSize(width: image.width, height: image.height)
        super.init(frame: frame, offset: 2)

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let canvas = CALayer()
        canvas.contents = image
        canvas.contentsGravity = .resizeAspectFill
        canvas.masksToBounds = true
        canvas.addSublayer(video)
        view.layer = canvas
        view.wantsLayer = true
        contentView = view

        let fade = [CGColor(gray: 0, alpha: 0), CGColor(gray: 1, alpha: 1)]
        for gradient in [horizontalFade, verticalFade] {
            gradient.colors = [fade[0], fade[1], fade[1], fade[0]]
            gradient.locations = [0, 0.075, 0.925, 1]
        }
        horizontalFade.startPoint = CGPoint(x: 0, y: 0.5)
        horizontalFade.endPoint = CGPoint(x: 1, y: 0.5)
        verticalFade.startPoint = CGPoint(x: 0.5, y: 0)
        verticalFade.endPoint = CGPoint(x: 0.5, y: 1)
        horizontalFade.mask = verticalFade
        video.mask = horizontalFade

        player.isMuted = true
        video.videoGravity = .resize
        video.player = player
        loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: motion.url))
    }

    func place(on screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: true) }
        let size = screen.frame.size
        let scale = max(size.width / imageSize.width, size.height / imageSize.height)
        let image = CGRect(
            x: (size.width - imageSize.width * scale) / 2, y: (size.height - imageSize.height * scale) / 2,
            width: imageSize.width * scale, height: imageSize.height * scale
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = motion.frame(in: image)
        horizontalFade.frame = video.bounds
        verticalFade.frame = horizontalFade.bounds
        CATransaction.commit()
        if !isVisible {
            orderFrontRegardless()
            player.play()
        }
    }

    func stop() {
        player.pause()
        loop?.disableLooping()
        loop = nil
        player.removeAllItems()
        close()
    }
}

@MainActor
final class MusicWallpaperPanels {
    private var panels: [CGDirectDisplayID: MusicPanel] = [:]

    func image(for display: CGDirectDisplayID) -> CGImage? {
        panels[display]?.image
    }

    func pulse(_ strength: Float) {
        for panel in panels.values { panel.motion.pulse(strength) }
    }

    func update(
        image: CGImage?, screens: [NSScreen], animated: Bool, moving: Bool = false
    ) -> Set<CGDirectDisplayID> {
        let targets = image == nil ? [] : Set(screens.compactMap(\.displayId))
        var changed = Set<CGDirectDisplayID>()
        for id in panels.keys where !targets.contains(id) {
            guard let panel = panels[id] else { continue }
            panel.motion.stop()
            if panel.image != nil { changed.insert(id) }
            if !animated {
                panel.close()
                panels[id] = nil
            } else if panel.image != nil {
                panel.fadeOut { [weak self, weak panel] in
                    guard let panel, panel.image == nil, self?.panels[id] === panel else { return }
                    panel.close()
                    self?.panels[id] = nil
                }
            }
        }
        guard let image else { return changed }
        for screen in screens {
            guard let id = screen.displayId else { continue }
            let panel = panels[id] ?? MusicPanel(frame: screen.frame)
            panels[id] = panel
            if panel.image !== image || panel.frame != screen.frame || !panel.isVisible {
                changed.insert(id)
                panel.display(image, on: screen, animated: animated)
            } else if !animated {
                panel.finishTransition()
            }
            panel.setMoving(moving)
        }
        return changed
    }

    isolated deinit {
        for panel in panels.values { panel.close() }
    }
}

@MainActor
private final class MusicPanel: DesktopPanel {
    private let canvas = CALayer()
    let motion = MusicGradientMotion()
    private(set) var image: CGImage?

    init(frame: CGRect) {
        super.init(frame: frame, offset: 1)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        canvas.contentsGravity = .resizeAspectFill
        canvas.masksToBounds = true
        view.layer = canvas
        view.wantsLayer = true
        contentView = view
    }

    func setMoving(_ moving: Bool) {
        motion.update(on: canvas, image: moving ? image : nil)
    }

    func finishTransition() {
        canvas.removeAnimation(forKey: "artwork")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = 1
        }
    }

    func display(_ next: CGImage, on screen: NSScreen, animated: Bool) {
        if frame != screen.frame { setFrame(screen.frame, display: true) }
        let entering = image == nil
        if animated, !entering, image !== next {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.45
            canvas.add(fade, forKey: "artwork")
        }
        image = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.contents = next
        CATransaction.commit()
        if !isVisible {
            alphaValue = animated ? 0 : 1
            orderFrontRegardless()
        }
        if !animated { finishTransition() }
        else if entering {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                animator().alphaValue = 1
            }
        }
    }

    func fadeOut(completion: @escaping @MainActor () -> Void) {
        image = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in completion() }
        }
    }
}
