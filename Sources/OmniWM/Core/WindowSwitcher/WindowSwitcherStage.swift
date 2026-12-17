// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import QuartzCore

/// This panel owns input for the whole transition. Only its mask changes
/// while the real windows are on loan, never its size or opacity.
@MainActor
final class WindowSwitcherStage: NSPanel {
    private let registry: OwnedWindowRegistry
    private let presenter: ParkedPreviewPresenter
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
    private var scrollDistance: CGFloat = 0
    private var motion: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var onSelect: (WindowToken) -> Void = { _ in }
    var onClose: (WindowToken) -> Void = { _ in }
    var onScope: () -> Void = {}
    var onCancel: () -> Void = {}
    var onPage: (Int) -> Void = { _ in }

    convenience init(controller: WMController) {
        self.init(registry: controller.ownedWindowRegistry,
                  presenter: ParkedPreviewPresenter(controller: controller, allowsVisible: true)) { [weak controller] in
            WindowSwitcherPalette(theme: controller?.workspaceBarManager.commandPaletteConfig.theme ?? .native,
                                  dark: AppThemeService.liveSystemIsDark())
        }
    }

    init(registry: OwnedWindowRegistry, presenter: ParkedPreviewPresenter,
         resolvePalette: @escaping () -> WindowSwitcherPalette = {
             WindowSwitcherPalette(theme: .native, dark: AppThemeService.liveSystemIsDark())
         }) {
        self.resolvePalette = resolvePalette
        self.registry = registry
        self.presenter = presenter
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

    func display(_ content: WindowSwitcherPanel.Content, screen: CGRect, layout: WindowSwitcherStageLayout) {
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
            registry.register(self, surfaceId: "window-switcher", policy: SurfacePolicy(
                kind: .utility, hitTestPolicy: .interactive, capturePolicy: .excluded,
                suppressesManagedFocusRecovery: true
            ))
            addBackdrop(palette)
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
        counter.stringValue = content.items.isEmpty ? "" : String(localized: "\(selected + 1) of \(content.items.count)")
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
        let delay = max(0, openingUntil - CACurrentMediaTime())
        transition = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, isVisible, frame == screen,
                  canvas.bounds.size == screen.size, canvas.layer?.opacity == 1 else { return }
            let tiles = cards.filter { !$0.item.isMinimized }.map {
                ($0.item.handle, convertToScreen($0.convert($0.face, to: nil)))
            }
            presenter.present(in: self, tiles: tiles)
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

    private func addBackdrop(_ palette: WindowSwitcherPalette) {
        let gradient = CAGradientLayer()
        gradient.frame = canvas.bounds
        gradient.startPoint = CGPoint(x: 0, y: 1)
        gradient.endPoint = CGPoint(x: 1, y: 0)
        gradient.colors = palette.backdrop
        canvas.layer?.insertSublayer(gradient, at: 0)
        for (point, color) in [
            (CGPoint(x: 0.2, y: 0.9), palette.startGlow),
            (CGPoint(x: 0.79, y: 0.17), palette.endGlow)
        ] {
            let glow = CAGradientLayer()
            glow.frame = gradient.bounds
            glow.type = .radial
            glow.startPoint = point
            glow.endPoint = CGPoint(x: point.x + 0.58, y: point.y + 0.74)
            glow.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
            gradient.addSublayer(glow)
        }
        if let display = NSScreen.screens.first(where: { $0.frame == frame })?.displayId {
            wallpaper.apply(to: gradient, display: display, tint: palette.wallpaperTint)
        }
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
                             (["↵"], String(localized: "Open")), (["esc"], String(localized: "Cancel"))] {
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
