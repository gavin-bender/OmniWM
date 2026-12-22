// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
import OmniWMAutomation
import OmniWMIPC

extension IPCPresentationCommand {
    func actionDisplayName() -> String {
        switch self {
        case .overview: "Toggle Overview"
        case .systemStats: "Toggle System Stats"
        case .quakeTerminal: "Toggle Quake Terminal"
        case .workspaceBar: "Toggle Workspace Bar"
        case .hiddenBar: "Toggle Hidden Icons Panel"
        case .hideTopBar: "Hide Top Bar"
        case .toggleTopBar: "Switch Native and OmniWM Top Bars"
        case .cycleTopBar: "Cycle Top Bar Mode"
        case .immersiveMode: "Toggle Immersive Mode"
        }
    }

    func actionSpec() -> ActionSpec {
        let id: String
        let keywords: [String]
        let binding: KeyBinding
        switch self {
        case .overview:
            id = "toggleOverview"
            keywords = ["overview"]
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(optionKey | shiftKey))
        case .systemStats:
            id = "toggleSystemStats"
            keywords = ["stats", "system", "cpu", "memory", "gpu", "disk", "fetch"]
            binding = .unassigned
        case .quakeTerminal:
            id = "toggleQuakeTerminal"
            keywords = ["quake", "terminal"]
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey))
        case .workspaceBar:
            id = "toggleWorkspaceBarVisibility"
            keywords = ["workspace bar", "bar"]
            binding = .unassigned
        case .hideTopBar:
            id = "hideTopBar"
            keywords = ["hide", "top bar", "menu bar"]
            binding = .unassigned
        case .toggleTopBar:
            id = "toggleTopBar"
            keywords = ["switch", "top bar", "native", "workspace bar"]
            binding = .unassigned
        case .cycleTopBar:
            id = "cycleTopBar"
            keywords = ["cycle", "top bar", "native", "hidden", "workspace bar"]
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey | shiftKey))
        case .immersiveMode:
            id = "toggleImmersiveMode"
            keywords = ["immersive", "workspace", "focus", "black background"]
            binding = KeyBinding(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(optionKey))
        case .hiddenBar:
            id = "toggleHiddenBarPanel"
            keywords = ["hidden bar", "icons", "menu bar"]
            binding = .unassigned
        }
        return ActionCatalog.action(
            id: id,
            command: .presentation(self),
            category: .focus,
            binding: binding,
            keywords: keywords
        )
    }
}
