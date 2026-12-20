// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Carbon
import Testing
@testable import OmniWM

struct WindowSwitcherStageTests {
    private func splitWallpaper() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 384, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 192, height: 96))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 192, y: 0, width: 192, height: 96))
        return try #require(context.makeImage())
    }

    @Test func wallpaperBlurSoftensDetailAndPreservesOpaqueEdges() async throws {
        let input = try splitWallpaper()
        let image = await WindowSwitcherWallpaper.render(input, for: CGSize(width: 144, height: 96))
        let result = try #require(image)
        #expect(result.width == 144)
        #expect(result.height == 96)
        let context = try #require(CGContext(data: nil, width: 144, height: 96, bitsPerComponent: 8, bytesPerRow: 576,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(result, in: CGRect(x: 0, y: 0, width: 144, height: 96))
        let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        #expect(pixels[0] < 5)
        #expect(pixels[143 * 4] > 250)
        #expect(pixels[3] == 255)
        #expect(pixels[144 * 96 * 4 - 1] == 255)
        #expect(pixels[68 * 4] > 10)
        #expect(pixels[76 * 4] < 250)
    }

    @MainActor @Test func gradientsFollowThemeAndAppearance() throws {
        var theme = ShellTheme.native
        let red = SettingsColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        let blue = SettingsColor(red: 0, green: 0, blue: 1, alpha: 0.3)
        theme.borderGradient = BorderGradient(enabled: true, start: red, end: blue,
                                              direction: .topLeftToBottomRight,
                                              dark: .init(start: blue, end: red))
        theme.dark[ShellRole.background.rawValue] = NSColor.black.withAlphaComponent(0.1)
        let light = WindowSwitcherPalette(theme: theme, dark: false)
        let dark = WindowSwitcherPalette(theme: theme, dark: true)
        #expect(light.startGlow.redComponent == 1)
        #expect(light.endGlow.blueComponent == 1)
        #expect(dark.startGlow.blueComponent == 1)
        #expect(dark.endGlow.redComponent == 1)
        #expect(dark.backdrop.allSatisfy { $0.alpha == 1 })
        #expect(dark.card.allSatisfy { $0.alpha == 1 })
        #expect(dark.wallpaperTint.allSatisfy { $0.alpha > 0 && $0.alpha < 1 })
        theme.borderGradient = nil
        theme.dark[ShellRole.accent.rawValue] = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        let alternate = WindowSwitcherPalette(theme: theme, dark: true)
        #expect(alternate.startGlow.greenComponent == 1)
        #expect(alternate.card != dark.card)
        #expect(alternate.backdrop != dark.backdrop)
        #expect(alternate.wallpaperTint != dark.wallpaperTint)
    }

    @MainActor @Test func wallpaperReuseAndFallback() async throws {
        let wallpaper = WindowSwitcherWallpaper()
        let source = try splitWallpaper()
        let backdrop = CALayer()
        backdrop.frame = CGRect(x: 0, y: 0, width: 160, height: 96)
        let light = WindowSwitcherPalette(theme: .native, dark: false)
        let dark = WindowSwitcherPalette(theme: .native, dark: true)
        wallpaper.apply(source, to: backdrop, tint: light.wallpaperTint)
        for _ in 0 ..< 100 where backdrop.sublayers == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let initial = try #require(backdrop.sublayers?.first?.contents)
        let second = CALayer()
        second.frame = backdrop.frame
        wallpaper.apply(source, to: second, tint: dark.wallpaperTint)
        let reused = try #require(second.sublayers?.first?.contents)
        #expect((reused as AnyObject) === (initial as AnyObject))
        let tint = try #require(second.sublayers?.first?.sublayers?.first as? CAGradientLayer)
        #expect(tint.colors as? [CGColor] == dark.wallpaperTint)
        let unavailable = CALayer()
        unavailable.frame = backdrop.frame
        wallpaper.apply(nil, to: unavailable, tint: light.wallpaperTint)
        #expect(unavailable.sublayers == nil)
    }

    @Test func pageGeometry() {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 600),
                     CGSize(width: 1080, height: 1920), CGSize(width: 3440, height: 1440)] {
            for count in 0 ... 38 {
                let selected = max(count - 1, 0)
                let layout = WindowSwitcherStageLayout(size: size, count: count, selected: selected, footer: true)
                #expect(layout.page.count <= 12)
                #expect(layout.page.count == layout.frames.count)
                #expect(count == 0 || layout.page.contains(selected))
                for (i, frame) in layout.frames.enumerated() {
                    #expect(frame.minY > layout.footerY)
                    #expect(frame.maxY < layout.headerY)
                    #expect(frame.height > layout.caption + 24)
                    #expect(CGRect(origin: .zero, size: size).contains(frame))
                    #expect(!layout.frames.prefix(i).contains { $0.intersects(frame) })
                }
            }
        }
    }

    @Test func bothChordsNavigateAndCancel() {
        for flags: CGEventFlags in [.maskCommand, .maskAlternate] {
            var input = WindowSwitcherInput()
            let begin = input.handle(type: .keyDown, keyCode: kVK_Tab, flags: flags, isRepeat: false, canBegin: true)
            let scope: WindowSwitcherScope = flags == .maskCommand ? .activeWorkspace : .allWorkspaces
            #expect(begin.action == .begin(reverse: false, scope: scope))
            let cancel = input.handle(type: .keyDown, keyCode: kVK_Escape, flags: flags, isRepeat: false, canBegin: true)
            #expect(cancel.action == .cancel)
            let release = input.handle(type: .flagsChanged, keyCode: 0, flags: [], isRepeat: false, canBegin: true)
            #expect(release.action == nil)
        }
    }

    @MainActor private final class PreviewSpy: WindowSwitcherStagePresenting {
        var onReveal: ((Set<UInt32>) -> Void)?
        var presentations: [[WindowToken]] = []
        var stops = 0

        func sourceFrame(_ handle: WindowHandle, in screen: CGRect) -> CGRect? { nil }
        func present(in window: NSWindow, tiles: [(WindowHandle, CGRect)]) {
            presentations.append(tiles.map { $0.0.id })
        }
        func seal() {}
        func stop() { stops += 1 }
    }

    @MainActor @Test func reborrowsSurvivingWindowAfterItsLayoutWriteSettles() async throws {
        _ = NSApplication.shared
        let presenter = PreviewSpy()
        let survivor = WindowToken(pid: 1001, windowId: 1)
        let removed = WindowToken(pid: 1002, windowId: 2)
        let other = WindowToken(pid: 1003, windowId: 3)
        var waitingForFrame = false
        var observedPendingWrite = false
        let stage = WindowSwitcherStage(registry: OwnedWindowRegistry(), presenter: presenter,
                                        isAwaitingFrameWrite: { id in
            guard id == survivor.windowId, waitingForFrame else { return false }
            observedPendingWrite = true
            return true
        })
        defer { stage.hide(); stage.close() }
        let screen = CGRect(x: 32, y: 40, width: 720, height: 480)
        let items = [survivor, removed, other].map { token in
            WindowSwitcherItem(handle: WindowHandle(id: token), title: "Document", appName: "Editor",
                               icon: nil, workspaceName: token == other ? "2" : "1", isMinimized: false)
        }
        func display(_ items: [WindowSwitcherItem]) {
            let layout = WindowSwitcherStageLayout(size: screen.size, count: items.count, selected: 0, footer: true)
            stage.display(.init(items: items, selected: survivor, scope: .allWorkspaces, hasCaptureAccess: false),
                          screen: screen, layout: layout)
        }
        func waitUntil(_ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(predicate())
        }

        display(items)
        try await waitUntil { presenter.presentations.count == 1 }
        #expect(presenter.presentations.last == [survivor, removed, other])
        let stopCount = presenter.stops
        stage.layoutWillChange([.init(token: .init(pid: 1004, windowId: 4), frame: screen, forceApply: false)])
        #expect(presenter.stops == stopCount)
        stage.layoutWillChange([.init(token: survivor, frame: screen, forceApply: false)])
        #expect(presenter.stops == stopCount + 1)
        waitingForFrame = true
        display([items[0], items[2]])
        try await waitUntil { observedPendingWrite }
        #expect(presenter.presentations.count == 1)
        waitingForFrame = false
        try await waitUntil { presenter.presentations.count == 2 }
        #expect(presenter.presentations.last == [survivor, other])
    }

    @MainActor @Test func interruptionCompletesSelectionOnce() async throws {
        _ = NSApplication.shared
        let registry = OwnedWindowRegistry()
        let presenter = ParkedPreviewPresenter(parks: NativeParkedWindows()) { _ in false }
        var openings = 0
        let stage = WindowSwitcherStage(registry: registry, presenter: presenter, resolvePalette: {
            openings += 1
            return WindowSwitcherPalette(theme: .native, dark: openings == 1)
        })
        defer { stage.hide(); stage.close() }
        let items = (1 ... 4).map { index in
            WindowSwitcherItem(handle: WindowHandle(id: .init(pid: 1001, windowId: index)),
                               title: "Document", appName: "Editor", icon: nil, workspaceName: "1", isMinimized: false)
        }
        let screen = CGRect(x: 32, y: 40, width: 720, height: 480)
        let layout = WindowSwitcherStageLayout(size: screen.size, count: 4, selected: 1, footer: true)
        let content = WindowSwitcherPanel.Content(items: items, selected: items[1].handle.id,
                                                   scope: .allWorkspaces, hasCaptureAccess: false)
        stage.display(content, screen: screen, layout: layout)
        try await Task.sleep(for: .milliseconds(140))
        #expect(stage.isVisible)
        #expect(stage.appearance?.name == .darkAqua)
        #expect(stage.frame == screen)
        #expect(stage.contentView?.bounds.size == screen.size)
        #expect(stage.contentView?.subviews.compactMap { $0 as? WindowSwitcherStageCard }.count == 4)
        var activations = 0
        stage.exit { activations += 1 }
        stage.hide(commitPending: true)
        stage.display(content, screen: screen, layout: layout)
        try await Task.sleep(for: .milliseconds(245))
        #expect(activations == 1)
        #expect(stage.appearance?.name == .aqua)
        #expect(openings == 2)
        #expect(stage.isVisible)
        stage.exit { activations += 1 }
        try await Task.sleep(for: .milliseconds(270))
        #expect(!stage.isVisible)
        #expect(activations == 2)
        #expect(registry.visibleWindows().isEmpty)
    }
}
