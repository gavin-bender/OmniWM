// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import QuartzCore

@MainActor
final class WindowSwitcherStageCard: NSView {
    private static let accent = NSColor(srgbRed: 0.62, green: 0.79, blue: 1, alpha: 1)
    let item: WindowSwitcherItem
    let face: CGRect
    private let proxy = CAGradientLayer()
    private let symbol = CALayer()
    private let ring = CALayer()
    private let check = NSTextField(labelWithString: "✓")
    private let closeButton = NSButton()
    private var desktop: CGRect?
    private var isSelected = false
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}

    init(item: WindowSwitcherItem, frame: CGRect, caption: CGFloat, showWorkspace: Bool) {
        self.item = item
        face = CGRect(x: 0, y: caption, width: frame.width, height: frame.height - caption)
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        let radius = min(16, face.height * 0.08)
        proxy.frame = face
        proxy.cornerRadius = radius
        proxy.cornerCurve = .continuous
        proxy.type = .radial
        proxy.startPoint = CGPoint(x: 0.48, y: 0.66)
        proxy.endPoint = CGPoint(x: 1.12, y: -0.15)
        let hue = item.appName.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
        proxy.colors = [
            NSColor(calibratedHue: CGFloat(hue) / 360, saturation: 0.30, brightness: 0.38, alpha: 1).cgColor,
            NSColor(srgbRed: 0.148, green: 0.157, blue: 0.224, alpha: 1).cgColor
        ]
        proxy.borderColor = NSColor.white.withAlphaComponent(0.17).cgColor
        proxy.borderWidth = 1
        proxy.shadowOpacity = 0.3
        proxy.shadowRadius = 20
        proxy.shadowOffset = CGSize(width: 0, height: -8)
        proxy.shadowPath = CGPath(roundedRect: proxy.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        layer?.addSublayer(proxy)
        let iconSize = min(108, face.width * 0.19, face.height * 0.45)
        symbol.frame = CGRect(x: (face.width - iconSize) / 2, y: (face.height - iconSize) / 2,
                              width: iconSize, height: iconSize)
        symbol.contents = item.icon?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        symbol.contentsGravity = .resizeAspect
        proxy.addSublayer(symbol)
        let dot = min(8, face.width / 60)
        for index in 0 ..< 3 {
            let light = CALayer()
            light.frame = CGRect(x: dot * (2 + CGFloat(index) * 1.6), y: face.height - dot * 3,
                                 width: dot, height: dot)
            light.cornerRadius = dot / 2
            light.backgroundColor = NSColor.white.withAlphaComponent(0.32).cgColor
            proxy.addSublayer(light)
        }
        ring.frame = face.insetBy(dx: -5, dy: -5)
        ring.cornerRadius = radius + 5
        ring.cornerCurve = .continuous
        ring.borderWidth = 3
        ring.borderColor = Self.accent.cgColor
        ring.shadowColor = Self.accent.cgColor
        ring.shadowOpacity = 0.38
        ring.shadowRadius = 12
        ring.shadowOffset = .zero
        ring.opacity = 0
        layer?.addSublayer(ring)
        addCaption(showWorkspace: showWorkspace)
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                    accessibilityDescription: String(localized: "Close Window"))
        closeButton.isBordered = false
        closeButton.contentTintColor = .systemRed
        closeButton.frame = CGRect(x: -4, y: (caption - 22) / 2, width: 22, height: 22)
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        closeButton.toolTip = String(localized: "Close Window")
        closeButton.isHidden = true
        addSubview(closeButton)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(item.appName), \(item.title), \(item.workspaceName)")
        if item.isMinimized { setAccessibilityHelp(String(localized: "Minimized")) }
        toolTip = item.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func addCaption(showWorkspace: Bool) {
        let size = min(17, max(12, face.minY * 0.39))
        let text = WindowSwitcherTitle.label(appName: item.appName, title: item.title)
        let suffix = (showWorkspace ? "   ·   " + item.workspaceName : "") +
            (item.isMinimized ? "   ·   " + String(localized: "Minimized") : "")
        let label = NSTextField(labelWithString: "")
        let title = NSMutableAttributedString(string: text + suffix, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(white: 0.81, alpha: 1)
        ])
        if text.hasPrefix(item.appName) {
            title.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                 .foregroundColor: NSColor.white], range: NSRange(location: 0, length: item.appName.utf16.count))
        }
        label.attributedStringValue = title
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        let iconSize = size * 1.5
        let labelWidth = min(max(1, bounds.width - 82), ceil(title.size().width) + 5)
        let x = (bounds.width - labelWidth - iconSize - 7) / 2
        let midY = face.minY * 0.44
        let icon = NSImageView(frame: CGRect(x: x, y: midY - iconSize / 2, width: iconSize, height: iconSize))
        icon.image = item.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.frame = CGRect(x: icon.frame.maxX + 7, y: midY - ceil(size * 0.65),
                             width: labelWidth, height: ceil(size * 1.3))
        check.frame = CGRect(x: label.frame.maxX + 2, y: label.frame.minY, width: 22, height: label.frame.height)
        check.font = .systemFont(ofSize: size, weight: .bold)
        check.textColor = Self.accent
        addSubview(label)
        addSubview(icon)
        addSubview(check)
    }

    func select(_ selected: Bool, animated: Bool) {
        isSelected = selected
        setAccessibilitySelected(selected)
        check.isHidden = !selected
        let opacity: Float = selected ? 1 : 0
        if animated, opacity != ring.opacity {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = ring.presentation()?.opacity ?? ring.opacity
            animation.toValue = opacity
            animation.duration = 0.13
            ring.add(animation, forKey: "selection")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.opacity = opacity
        CATransaction.commit()
    }

    func reveal(_ shown: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.opacity = shown ? 0 : 1
        CATransaction.commit()
    }

    func enter(from source: CGRect?) {
        desktop = source
        fly(returning: false)
    }

    func leave() {
        closeButton.isHidden = true
        if isSelected { fly(returning: true) }
    }

    private func fly(returning: Bool) {
        let source = desktop ?? face.insetBy(dx: face.width * 0.075, dy: face.height * 0.075)
        let transform = CATransform3DScale(
            CATransform3DMakeTranslation(source.midX - face.midX, source.midY - face.midY, 0),
            source.width / face.width, source.height / face.height, 1
        )
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = returning ? CATransform3DIdentity : transform
        animation.toValue = returning ? transform : CATransform3DIdentity
        animation.duration = returning ? 0.135 : 0.17
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.82, 0.28, 1)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = !returning
        proxy.add(animation, forKey: "flight")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        if !closeButton.isHidden, closeButton.frame.contains(convert(point, from: superview)) { return closeButton }
        return self
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect() }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }

    @objc private func closeWindow() { onClose() }
}
