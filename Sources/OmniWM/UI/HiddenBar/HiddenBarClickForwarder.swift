// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices

struct MenuBarAppHandoff {
    let isCurrent: @MainActor () -> Bool
    let complete: @MainActor (Bool) -> Void
}

@MainActor
final class HiddenBarClickForwarder {
    private static let warpSettleDelay: Duration = .milliseconds(10)
    private static let cursorRestoreDelay: Duration = .milliseconds(50)
    private static let menuOpenCheckDelay: Duration = .milliseconds(1500)
    private static let menuBarAppClickTag: Int64 = 0x4F4D4E494D454E55

    var onCursorWarp: ((CGPoint) -> Void)?

    private let itemService: MenuBarItemService
    private var diagnosticTask: Task<Void, Never>?
    private var diagnosticGeneration = 0

    init(itemService: MenuBarItemService) {
        self.itemService = itemService
    }

    @discardableResult
    func forward(to target: ResolvedMenuBarItem) async -> Bool {
        await forward(to: target, handoff: nil)
    }

    func openMenuBarApp(
        _ target: ResolvedMenuBarItem, handoff: MenuBarAppHandoff
    ) async -> MenuBarItemService.Presentation? {
        guard handoff.isCurrent(),
              let baseline = await itemService.presentationBaseline(ownerPID: target.pid), handoff.isCurrent(),
              await forward(to: target, handoff: handoff)
        else { return nil }
        let deadline = ContinuousClock.now.advanced(by: Self.menuOpenCheckDelay)
        while !Task.isCancelled, handoff.isCurrent(), ContinuousClock.now < deadline {
            if await itemService.isPresenting(baseline) == true { return baseline }
            try? await Task.sleep(for: .milliseconds(75))
        }
        return nil
    }

    static func isMenuBarAppClick(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == menuBarAppClickTag
    }

    private func forward(to target: ResolvedMenuBarItem, handoff: MenuBarAppHandoff?) async -> Bool {
        diagnosticTask?.cancel()
        diagnosticTask = nil
        diagnosticGeneration += 1
        return await run(target, handoff: handoff)
    }

    func cancel() {
        diagnosticGeneration += 1
        diagnosticTask?.cancel()
        diagnosticTask = nil
    }

    private func run(_ target: ResolvedMenuBarItem, handoff: MenuBarAppHandoff?) async -> Bool {
        let key = target.key
        let covered = handoff == nil && Self.isCoveredByOwnWindow(target.bounds.center)
        let candidates: [MenuBarItemActivationCandidate] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.bundleIdentifier == key.bundleID,
                  app.processIdentifier == target.pid
            else { return nil }
            var candidate = Self.activationCandidate(
                pid: app.processIdentifier,
                covered: covered,
                electron: Self.isElectronApp(app)
            )
            if handoff != nil {
                candidate.allowsUnpositioned = true
                candidate.verifiesClickTarget = true
                candidate.menuBarFrames = NSScreen.screens.map { screen in
                    MenuBarItemService.menuBarFrame(
                        frame: screen.frame, visibleFrame: screen.visibleFrame,
                        safeAreaTop: screen.safeAreaInsets.top, thickness: NSStatusBar.system.thickness
                    )
                }
            }
            return candidate
        }
        guard !candidates.isEmpty else { return false }

        let activation = await itemService.activate(
            candidates: candidates,
            target: target
        )
        guard !Task.isCancelled, handoff?.isCurrent() != false else { return false }

        switch activation {
        case .axPressed:
            return true
        case let .clickFrame(frame):
            guard await postClick(at: frame, handoff: handoff), !Task.isCancelled else { return false }
            if handoff == nil { scheduleMenuOpenDiagnostic(bundleID: key.bundleID) }
            return true
        case .unavailable:
            FallbackFiringRecorder.shared.note(.ax, "hiddenBarLocateTimeout")
            return false
        }
    }

    nonisolated static func activationCandidate(
        pid: pid_t,
        covered: Bool,
        electron: Bool
    ) -> MenuBarItemActivationCandidate {
        MenuBarItemActivationCandidate(pid: pid, useAXPress: covered || electron, allowsClick: !covered)
    }

    nonisolated static func isCoveredByOwnWindow(_ point: CGPoint) -> Bool {
        isCoveredByOwnWindow(
            point,
            windows: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
        )
    }

    nonisolated static func isCoveredByOwnWindow(_ point: CGPoint, windows: [[String: Any]]) -> Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == own,
                  let info = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: info)
            else { return false }
            return bounds.contains(point)
        }
    }

    private static func isElectronApp(_ app: NSRunningApplication) -> Bool {
        guard let bundleURL = app.bundleURL else { return false }
        let framework = bundleURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path)
    }

    private func postClick(at frame: CGRect, handoff: MenuBarAppHandoff?) async -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            FallbackFiringRecorder.shared.note(.input, "hiddenBarClickSourceFailed")
            return false
        }
        let clickPoint = CGPoint(x: frame.midX, y: frame.midY)
        guard let mouseDown = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: clickPoint,
            mouseButton: .left
        ), let mouseUp = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: clickPoint,
            mouseButton: .left
        ) else {
            FallbackFiringRecorder.shared.note(.input, "hiddenBarClickEventFailed")
            return false
        }

        for event in [mouseDown, mouseUp] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            if handoff != nil { event.setIntegerValueField(.eventSourceUserData, value: Self.menuBarAppClickTag) }
        }

        let restorePoint = CGEvent(source: nil)?.location
        defer {
            if let restorePoint {
                CGWarpMouseCursorPosition(restorePoint)
                onCursorWarp?(ScreenCoordinateSpace.toAppKit(point: restorePoint))
            }
        }
        CGWarpMouseCursorPosition(clickPoint)
        onCursorWarp?(ScreenCoordinateSpace.toAppKit(point: clickPoint))
        try? await Task.sleep(for: Self.warpSettleDelay)
        guard !Task.isCancelled, handoff?.isCurrent() != false else { return false }
        mouseDown.post(tap: .cghidEventTap)
        mouseUp.post(tap: .cghidEventTap)
        try? await Task.sleep(for: Self.cursorRestoreDelay)
        return true
    }

    private func scheduleMenuOpenDiagnostic(bundleID: String) {
        diagnosticTask?.cancel()
        diagnosticGeneration += 1
        let generation = diagnosticGeneration
        diagnosticTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.menuOpenCheckDelay)
            guard let self, !Task.isCancelled, generation == diagnosticGeneration else { return }
            let ownerPIDs = Set(
                NSWorkspace.shared.runningApplications.compactMap { app in
                    app.bundleIdentifier == bundleID ? app.processIdentifier : nil
                }
            )
            let menuOpen = await itemService.isMenuOpen(ownerPIDs: ownerPIDs)
            guard !Task.isCancelled, generation == diagnosticGeneration else { return }
            if menuOpen == false {
                FallbackFiringRecorder.shared.note(.input, "hiddenBarClickNoMenu")
            }
            if generation == diagnosticGeneration {
                diagnosticTask = nil
            }
        }
    }
}
