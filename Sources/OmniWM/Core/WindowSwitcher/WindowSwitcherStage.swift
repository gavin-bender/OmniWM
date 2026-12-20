// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import QuartzCore

@MainActor
protocol WindowSwitcherStagePresenting: AnyObject {
    var onReveal: ((Set<UInt32>) -> Void)? { get set }
    func sourceFrame(_ handle: WindowHandle, in screen: CGRect) -> CGRect?
    func present(in window: NSWindow, tiles: [(WindowHandle, CGRect)])
    func seal()
    func stop()
    var hasPendingRestoration: Bool { get }
    func waitForRestoration() async
}

extension WindowSwitcherStagePresenting {
    var hasPendingRestoration: Bool { false }
    func waitForRestoration() async {}
}

extension ParkedPreviewPresenter: WindowSwitcherStagePresenting {}

/// This panel owns input for the whole transition. Only its mask changes
/// while the real windows are on loan, never its size or opacity.
@MainActor
final class WindowSwitcherStage: NSPanel {
    private let registry: OwnedWindowRegistry
    private let presenter: any WindowSwitcherStagePresenting
    private let isAwaitingFrameWrite: (Int) -> Bool
    private let resolvePalette: () -> WindowSwitcherPalette
    private var palette: WindowSwitcherPalette?
    private let wallpaper = WindowSwitcherWallpaper()
    private let canvas = NSView()
    private let counter = NSTextField(labelWithString: "")
    private var cards: [WindowSwitcherStageCard] = []
    private var scope: WindowSwitcherScope?
    private var transition: Task<Void, Never>?
    private var afterRestore: (() -> Void)?
    private var pageStart = 0
    private var openingUntil: CFTimeInterval = 0
    private var layoutQuietUntil: CFTimeInterval = 0
    private var scrollDistance: CGFloat = 0
    private var motion: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var onSelect: (WindowToken) -> Void = { _ in }
    var onClose: (WindowToken) -> Void = { _ in }
    var onScope: () -> Void = {}
    var onCancel: () -> Void = {}
    var onPage: (Int) -> Void = { _ in }

    convenience init(controller: WMController) {
        self.init(registry: controller.ownedWindowRegistry,
                  presenter: ParkedPreviewPresenter(controller: controller, allowsVisible: true),
                  isAwaitingFrameWrite: { [weak controller] in controller?.axManager.isAwaitingFrameWrite($0) == true }) {
            [weak controller] in
            WindowSwitcherPalette(theme: controller?.workspaceBarManager.commandPaletteConfig.theme ?? .native,
                                  dark: AppThemeService.liveSystemIsDark())
        }
    }

    init(registry: OwnedWindowRegistry, presenter: any WindowSwitcherStagePresenting,
         isAwaitingFrameWrite: @escaping (Int) -> Bool = { _ in false },
         resolvePalette: @escaping () -> WindowSwitcherPalette = {
             WindowSwitcherPalette(theme: .native, dark: AppThemeService.liveSystemIsDark())
         }) {
        self.resolvePalette = resolvePalette
        self.registry = registry
        self.presenter = presenter
        self.isAwaitingFrameWrite = isAwaitingFrameWrite
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        canvas.wantsLayer = true
        contentView = canvas
        setAccessibilityLabel(String(localized: "Window Switcher"))
        presenter.onReveal = { [weak self] ids in
            for card in self?.cards ?? [] {
                card.reveal(UInt32(exactly: card.item.handle.id.windowId).map(ids.contains) == true)
            }
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func display(
        _ content: WindowSwitcherPanel.Content, screen: CGRect, layout: WindowSwitcherStageLayout,
        displayId: CGDirectDisplayID? = nil, selectionPosition: (index: Int, count: Int)? = nil
    ) {
        let opening = !isVisible
        let pageItems = content.items[layout.page]
        let rebuild = opening || scope != content.scope || pageStart != layout.page.lowerBound ||
            cards.count != pageItems.count || zip(cards, pageItems).contains { card, item in
                card.item.handle !== item.handle || card.item.isMinimized != item.isMinimized ||
                    card.item.title != item.title || card.item.workspaceName != item.workspaceName
            }
        if opening { palette = resolvePalette() }
        guard let palette else { return }
        if opening {
            appearance = palette.appearance
            setFrame(screen, display: false)
            let surfaceId = displayId.map { "window-switcher-\($0)" } ?? "window-switcher"
            registry.register(self, surfaceId: surfaceId, policy: SurfacePolicy(
                kind: .utility, hitTestPolicy: .interactive, capturePolicy: .excluded,
                suppressesManagedFocusRecovery: true
            ))
            addBackdrop(palette, display: displayId)
        }
        if rebuild {
            transition?.cancel()
            presenter.stop()
            scope = content.scope
            pageStart = layout.page.lowerBound
            canvas.subviews.forEach { $0.removeFromSuperview() }
            cards = zip(pageItems, layout.frames).map { item, frame in
                let card = WindowSwitcherStageCard(item: item, frame: frame, caption: layout.caption,
                                                    showWorkspace: content.scope != .activeWorkspace, palette: palette)
                let token = item.handle.id
                card.onSelect = { [weak self] in self?.onSelect(token) }
                card.onClose = { [weak self] in self?.onClose(token) }
                canvas.addSubview(card)
                return card
            }
            addControls(content, layout: layout, palette: palette)
        }
        let selected = content.items.firstIndex { $0.handle.id == content.selected } ?? 0
        let position = selectionPosition ?? (index: selected, count: content.items.count)
        counter.stringValue = position.count == 0 ? "" : String(localized: "\(position.index + 1) of \(position.count)")
        for card in cards {
            card.select(card.item.handle.id == content.selected, animated: !rebuild && motion)
        }
        guard rebuild else { return }
        if opening {
            openingUntil = CACurrentMediaTime() + (motion ? 0.095 : 0)
            if motion {
                fade(entering: true)
                for card in cards {
                    let source = presenter.sourceFrame(card.item.handle, in: screen)
                    card.enter(from: source.map { card.convert(convertFromScreen($0), from: nil) })
                }
            }
            orderFrontRegardless()
            displayIfNeeded()
        }
        schedulePreviews(in: screen)
    }

    func layoutWillChange(_ changes: [LayoutFrameChange], resumePreviews: Bool = true) {
        guard isVisible, cards.contains(where: { card in
            !card.item.isMinimized && changes.contains { $0.token == card.item.handle.id }
        }) else { return }
        // Return borrowed windows before layout changes the geometry used to restore them.
        presenter.stop()
        guard resumePreviews else { return }
        layoutQuietUntil = CACurrentMediaTime() + 0.05
        schedulePreviews(in: frame)
    }

    var hasPendingRestoration: Bool { presenter.hasPendingRestoration }

    func waitForRestoration() async { await presenter.waitForRestoration() }

    private func schedulePreviews(in screen: CGRect) {
        transition?.cancel()
        let delay = max(0, max(openingUntil, layoutQuietUntil) - CACurrentMediaTime())
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            let deadline = ContinuousClock.now + .milliseconds(500)
            while !Task.isCancelled, let self, isVisible, frame == screen,
                  canvas.bounds.size == screen.size, canvas.layer?.opacity == 1
            {
                let candidates = cards.filter { !$0.item.isMinimized }
                let ready = candidates.filter { !isAwaitingFrameWrite($0.item.handle.id.windowId) }
                if ready.count == candidates.count || ContinuousClock.now >= deadline {
                    let tiles = ready.map { ($0.item.handle, convertToScreen($0.convert($0.face, to: nil))) }
                    presenter.present(in: self, tiles: tiles)
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    func exit(activate: @escaping () -> Void) {
        guard motion, isVisible, CACurrentMediaTime() >= openingUntil else {
            hide()
            activate()
            return
        }
        transition?.cancel()
        afterRestore = activate
        presenter.seal()
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled, let self else { return }
            presenter.stop()
            cards.forEach { $0.leave() }
            fade(entering: false)
            completeSelection()
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    // A second chord can arrive before the previous exit animation finishes.
    func hide(commitPending: Bool = false) {
        transition?.cancel()
        transition = nil
        presenter.stop()
        if isVisible { orderOut(nil) }
        registry.unregister(self)
        canvas.layer?.removeAllAnimations()
        canvas.subviews.forEach { $0.removeFromSuperview() }
        canvas.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        cards.removeAll()
        scrollDistance = 0
        layoutQuietUntil = 0
        if commitPending { completeSelection() }
        afterRestore = nil
    }

    private func completeSelection() {
        let action = afterRestore
        afterRestore = nil
        action?()
    }

    private func fade(entering: Bool) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = entering ? 0 : canvas.layer?.presentation()?.opacity ?? 1
        animation.toValue = entering ? 1 : 0
        animation.duration = entering ? 0.09 : 0.135
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = entering
        canvas.layer?.add(animation, forKey: "fade")
    }

    private func addBackdrop(_ palette: WindowSwitcherPalette, display: CGDirectDisplayID?) {
        let display = display ?? NSScreen.screens.first(where: { $0.frame == frame })?.displayId
        canvas.layer?.insertSublayer(
            wallpaper.backdrop(in: canvas.bounds, display: display, palette: palette, usesWallpaperSample: false), at: 0
        )
    }

    private func addControls(_ content: WindowSwitcherPanel.Content, layout: WindowSwitcherStageLayout,
                             palette: WindowSwitcherPalette) {
        let title = switch content.scope {
        case .activeWorkspace: String(localized: "Active Workspace")
        case .visibleWorkspaces: String(localized: "Visible Workspaces")
        case .allWorkspaces: String(localized: "All Workspaces")
        }
        let button = NSButton(title: "◇  " + title, target: self, action: #selector(changeScope))
        button.isBordered = false
        button.contentTintColor = palette.foreground
        button.font = .systemFont(ofSize: min(23, max(16, frame.width * 0.014)), weight: .semibold)
        button.toolTip = String(localized: "Press S to change workspace scope")
        button.sizeToFit()
        button.setFrameOrigin(CGPoint(x: layout.margin, y: layout.headerY - button.frame.height / 2))
        if content.showsFooter { canvas.addSubview(button) }
        counter.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        counter.alignment = .right
        counter.textColor = palette.secondary
        counter.frame = CGRect(x: canvas.bounds.width - layout.margin - 142, y: layout.headerY - 10,
                               width: 142, height: 20)
        if content.showsFooter { canvas.addSubview(counter) }
        if content.items.isEmpty {
            let empty = NSTextField(labelWithString: String(localized: "No windows in this workspace"))
            empty.textColor = palette.foreground
            empty.sizeToFit()
            empty.setFrameOrigin(CGPoint(x: canvas.bounds.midX - empty.frame.width / 2, y: canvas.bounds.midY))
            canvas.addSubview(empty)
        }
        guard content.showsFooter else { return }
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 8
        for (keys, text) in [(["←", "→"], String(localized: "Switch")),
                             (["↵"], String(localized: "Open")), (["esc"], String(localized: "Cancel")),
                             (["W"], String(localized: "Close Window")), (["Q"], String(localized: "Quit App"))] {
            for key in keys {
                let cap = NSTextField(labelWithString: " " + key + " ")
                cap.font = .systemFont(ofSize: 12, weight: .medium)
                cap.textColor = palette.foreground
                cap.alignment = .center
                cap.wantsLayer = true
                cap.layer?.cornerRadius = 5
                cap.layer?.backgroundColor = palette.foreground.withAlphaComponent(0.10).cgColor
                cap.layer?.borderColor = palette.foreground.withAlphaComponent(0.13).cgColor
                cap.layer?.borderWidth = 1
                bar.addArrangedSubview(cap)
            }
            let label = NSTextField(labelWithString: text)
            label.textColor = palette.secondary
            bar.addArrangedSubview(label)
            bar.setCustomSpacing(24, after: label)
        }
        let size = bar.fittingSize
        bar.frame = CGRect(x: canvas.bounds.midX - size.width / 2, y: layout.footerY - size.height / 2,
                           width: size.width, height: size.height)
        canvas.addSubview(bar)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { scrollDistance = 0 }
        scrollDistance += event.scrollingDeltaY
        guard abs(scrollDistance) >= (event.hasPreciseScrollingDeltas ? 70 : 1) else { return }
        onPage(scrollDistance < 0 ? 1 : -1)
        scrollDistance = 0
    }

    override func mouseDown(with event: NSEvent) { onCancel() }
    @objc private func changeScope() { onScope() }
}
