// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

/// Owns exactly one temporary Space for the preview panel. Never moves application windows.
@MainActor
final class LockScreenSpace {
    private typealias Create = @convention(c) (Int32, Int32, UnsafeRawPointer?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias GetLevel = @convention(c) (Int32, UInt64) -> Int32
    private typealias Toggle = @convention(c) (Int32, CFArray) -> Void
    private typealias Attach = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias Detach = @convention(c) (Int32, CFArray, CFArray) -> Void
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Void

    private let cleanup: () -> Void

    init?(window: Int) {
        let sky = SkyLight.shared
        let connection = sky.getMainConnectionID()
        var resolver = SkyLightSymbolResolver()
        guard connection != 0, window > 0,
              let copyWindows = sky.spaces.copyWindowsWithOptionsAndTags,
              let create = resolver.resolveOptional("SLSSpaceCreate", as: Create.self),
              let setLevel = resolver.resolveOptional("SLSSpaceSetAbsoluteLevel", as: SetLevel.self),
              let getLevel = resolver.resolveOptional("SLSSpaceGetAbsoluteLevel", as: GetLevel.self),
              let show = resolver.resolveOptional("SLSShowSpaces", as: Toggle.self),
              let hide = resolver.resolveOptional("SLSHideSpaces", as: Toggle.self),
              let attach = resolver.resolveOptional("SLSSpaceAddWindowsAndRemoveFromSpaces", as: Attach.self),
              let detach = resolver.resolveOptional("SLSRemoveWindowsFromSpaces", as: Detach.self),
              let destroy = resolver.resolveOptional("SLSSpaceDestroy", as: Destroy.self)
        else { return nil }

        let id = create(connection, 1, nil)
        guard id != 0 else { return nil }
        let spaces = [NSNumber(value: id)] as CFArray
        let windows = [NSNumber(value: window)] as CFArray
        let release = {
            detach(connection, windows, spaces)
            hide(connection, spaces)
            destroy(connection, id)
        }
        setLevel(connection, id, 400)
        show(connection, spaces)
        attach(connection, id, windows, 7)

        // The return registers and reverse window-to-Space query are unreliable for this
        // kind of Space. Check the actual level and forward inventory before revealing it.
        var required: UInt64 = 0
        var excluded: UInt64 = 0
        guard getLevel(connection, id) == 400,
              let members = copyWindows(connection, 0, spaces, 7, &required, &excluded)?.takeRetainedValue()
                as? [NSNumber],
              members.contains(NSNumber(value: window))
        else {
            release()
            return nil
        }
        cleanup = release
    }

    isolated deinit { cleanup() }
}
