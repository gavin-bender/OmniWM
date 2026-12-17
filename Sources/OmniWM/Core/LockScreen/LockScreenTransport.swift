// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon

// Separate from the passive card. Only a validation runner supplies this capability
// until both targeted playback and normal authentication are confirmed on hardware.
@MainActor
final class LockScreenTransport: NSObject {
    enum Action: UInt32, CaseIterable {
        // Kaset.sdef, suite 'Kast'. There is deliberately no global media-key path.
        case previous = 0x70726576
        case toggle = 0x746F6767
        case next = 0x6E657874
    }

    private let media: MediaController
    private let confirmedLock: () -> Bool
    private let verifiedPID: Int32
    private let send: @MainActor (Action, Int32) -> Bool
    private var panel: LockScreenPanel?
    private var space: LockScreenSpace?
    private var failed = false

    init(
        media: MediaController, verifiedPID: Int32, confirmedLock: @escaping () -> Bool,
        send: @escaping @MainActor (Action, Int32) -> Bool = LockScreenTransport.sendToKaset
    ) {
        self.media = media
        self.verifiedPID = verifiedPID
        self.confirmedLock = confirmedLock
        self.send = send
    }

    isolated deinit { hide() }

    private var eligible: Bool {
        guard !failed, verifiedPID > 0, confirmedLock(), let item = media.media else { return false }
        return media.kasetOwner(of: item) == verifiedPID
    }

    @discardableResult
    func dispatch(_ action: Action) -> Bool {
        guard eligible, send(action, verifiedPID) else {
            failed = true
            hide()
            return false
        }
        media.refreshSnapshot()
        return true
    }

    private static func sendToKaset(_ action: Action, pid: Int32) -> Bool {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let suite: AEEventClass = 0x4B617374
        guard let descriptor = target.aeDesc,
              AEDeterminePermissionToAutomateTarget(descriptor, suite, action.rawValue, false) == noErr,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.sertacozercan.Kaset"
        else { return false }
        let event = NSAppleEventDescriptor(
            eventClass: suite, eventID: action.rawValue, targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        do {
            try event.sendEvent(options: [.noReply, .neverInteract], timeout: 1)
            return true
        } catch {
            return false
        }
    }

    func show(below card: CGRect, on screen: CGRect, playing: Bool) {
        let frame = CGRect(x: card.minX, y: card.minY - 52, width: 144, height: 44)
        guard frame.minY > screen.midY, frame.maxX <= card.maxX, eligible else {
            hide()
            return
        }
        if panel?.frame != frame {
            hide()
            let candidate = LockScreenPanel(frame: frame)
            let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
            view.wantsLayer = true
            view.layer?.backgroundColor = CGColor(gray: 0.08, alpha: 0.94)
            view.layer?.cornerRadius = 18
            for (index, action) in Action.allCases.enumerated() {
                let button = NSButton(frame: CGRect(x: 48 * index, y: 0, width: 48, height: 44))
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.contentTintColor = .white
                button.tag = Int(action.rawValue)
                button.target = self
                button.action = #selector(invoke(_:))
                view.addSubview(button)
            }
            candidate.contentView = view
            candidate.orderFrontRegardless()
            guard candidate.frame == frame, let space = LockScreenSpace(window: candidate.windowNumber) else {
                candidate.close()
                failed = true
                return
            }
            panel = candidate
            self.space = space
        }
        let symbols = ["backward.fill", playing ? "pause.fill" : "play.fill", "forward.fill"]
        for (button, symbol) in zip(panel?.contentView?.subviews.compactMap({ $0 as? NSButton }) ?? [], symbols) {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        panel?.ignoresMouseEvents = false
        panel?.alphaValue = 1
    }

    @objc private func invoke(_ button: NSButton) {
        guard let panel, panel.isVisible, button.window === panel,
              let action = Action(rawValue: UInt32(button.tag)) else { return }
        dispatch(action)
    }

    func hide() {
        panel?.orderOut(nil)
        space = nil
        panel?.close()
        panel = nil
    }
}
