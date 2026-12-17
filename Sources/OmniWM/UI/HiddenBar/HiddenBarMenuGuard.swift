// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

enum HiddenBarMenuGuard {
    struct WindowInfo {
        let layer: Int
        let ownerPID: pid_t
        let title: String?
        let bounds: CGRect
        var id: CGWindowID? = nil
    }

    static func isMenuOpen(
        windows: [WindowInfo],
        menuOwnerPIDs: Set<pid_t>,
        menuBarFrames: [CGRect]
    ) -> Bool {
        windows.contains {
            menuOwnerPIDs.contains($0.ownerPID) && isMenuWindow($0, menuBarFrames: menuBarFrames)
        }
    }

    static func presentationWindows(
        in windows: [WindowInfo], ownerPID: pid_t, menuOwnerPIDs: Set<pid_t>, menuBarFrames: [CGRect]
    ) -> Set<CGWindowID> {
        Set(windows.compactMap { window in
            guard let id = window.id else { return nil }
            if window.ownerPID == ownerPID, !window.bounds.isEmpty,
               !menuBarFrames.contains(where: { $0.contains(window.bounds) })
            {
                return id
            }
            return menuOwnerPIDs.contains(window.ownerPID) && isMenuWindow(window, menuBarFrames: menuBarFrames)
                ? id : nil
        })
    }

    private static func isMenuWindow(_ window: WindowInfo, menuBarFrames: [CGRect]) -> Bool {
        let popUpLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        if (window.layer == popUpLevel || window.layer == popUpLevel - 1), window.title?.isEmpty ?? true {
            return true
        }
        let statusBarLevel = Int(CGWindowLevelForKey(.statusWindow))
        return window.layer == statusBarLevel && !window.bounds.isEmpty && !menuBarFrames.isEmpty
            && !menuBarFrames.contains { $0.contains(window.bounds) }
    }

    static func isAnyMenuOpen(menuOwnerPIDs: Set<pid_t>, menuBarFrames: [CGRect]) -> Bool? {
        guard !menuOwnerPIDs.isEmpty else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return isMenuOpen(windows: windowInfos(in: list), menuOwnerPIDs: menuOwnerPIDs, menuBarFrames: menuBarFrames)
    }

    static func windowInfos(in list: [[String: Any]]) -> [WindowInfo] {
        list.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t
            else { return nil }
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                .flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            return WindowInfo(
                layer: layer, ownerPID: pid, title: info[kCGWindowName as String] as? String, bounds: bounds,
                id: info[kCGWindowNumber as String] as? CGWindowID
            )
        }
    }
}
