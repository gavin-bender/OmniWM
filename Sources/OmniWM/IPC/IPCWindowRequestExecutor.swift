// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMIPC

@MainActor
struct IPCWindowRequestExecutor {
    private let controller: WMController
    private let sessionToken: String

    init(controller: WMController, sessionToken: String) {
        self.controller = controller
        self.sessionToken = sessionToken
    }

    func handle(_ request: IPCWindowRequest) -> ExternalCommandResult {
        if let refusal = controller.automationRefusal { return refusal }
        guard let address = IPCWindowOpaqueID.decode(request.windowId) else { return .invalidArguments }
        guard address.sessionToken == sessionToken else { return .staleWindowId }
        let token = WindowToken(pid: address.pid, windowId: address.windowId)
        if request.name == .newWindow {
            guard let entry = controller.workspaceManager.entry(for: token) else { return .notFound }
            guard entry.target.hostedMetadata == nil else { return .windowActionFailed }
            return Self.requestNewWindow(pid: token.pid) ? .executed : .windowActionFailed
        }
        guard let action = WindowAction(request) else { return .invalidArguments }
        return controller.performWindowAction(action, on: token)
    }

    // Use only a named, enabled command in the owning application's File menu.
    // A global shortcut could reach the focused app or start a different action.
    private static func requestNewWindow(pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let raw = app.getAttribute(kAXMenuBarAttribute),
              CFGetTypeID(raw as CFTypeRef) == AXUIElementGetTypeID(),
              let file = (raw as! AXUIElement).getChildren()?.first(where: {
                  $0.getAttribute(kAXTitleAttribute) as? String == "File"
              }),
              let menu = file.getChildren()?.first,
              let item = menu.getChildren()?.first(where: {
                  $0.getAttribute(kAXTitleAttribute) as? String == "New Window"
              }),
              item.getAttribute(kAXEnabledAttribute) as? Bool == true,
              item.getChildren() == nil else { return false }
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        // A timed-out action may already have been accepted. Never retry it.
        return result == .success || result == .cannotComplete
    }
}

extension WindowAction {
    init?(_ request: IPCWindowRequest) {
        let change = request.change.map(NiriSizeChange.init(ipc:))
        let forward = request.cycle.map { $0 == .forward }
        let action: WindowAction? = switch request.name {
        case .focus: .focus
        case .navigate: .navigate
        case .newWindow: nil
        case .summonRight: .summonRight
        case .close: .close
        case .moveToWorkspace: request.workspaceTarget.map { .moveToWorkspace($0) }
        case .moveColumnToFirst: .moveColumn(.first)
        case .moveColumnToLast: .moveColumn(.last)
        case .moveColumnToIndex: request.columnIndex.flatMap { $0 >= 1 ? .moveColumn(.index($0)) : nil }
        case .moveColumn: request.direction.map { .moveColumn(.direction(Direction(ipc: $0))) }
        case .toggleContainerFullPrimarySpan: .toggleContainerFullPrimarySpan
        case .setContainerPrimarySpan: change.map { .setContainerPrimarySpan($0) }
        case .setWindowPrimarySpan: change.map { .setWindowPrimarySpan($0) }
        case .cycleWindowPrimarySpan: forward.map { .cycleWindowPrimarySpan(forward: $0) }
        case .setWindowSecondarySpan: change.map { .setWindowSecondarySpan($0) }
        case .resetWindowSecondarySpan: .resetWindowSecondarySpan
        case .cycleWindowSecondarySpan: forward.map { .cycleWindowSecondarySpan(forward: $0) }
        case .toggleColumnTabbed: .toggleColumnTabbed
        case .toggleFloating: .toggleFloating
        case .assignToScratchpad: request.scratchpadIndex.flatMap(ScratchpadIndex.init).map { .assignToScratchpad($0) }
        }
        guard let action else { return nil }
        self = action
    }
}
