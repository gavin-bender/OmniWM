// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

@MainActor
final class ShellLogoLight: ShellDeviceSource {
    private(set) var value: Bool?
    var onChange: ((Bool?) -> Void)?
    private let read: () -> Bool?
    private let set: (Bool) -> Bool
    private var listening = false

    init(
        read: @escaping @MainActor () -> Bool? = { CoreBrightnessLogoLight.shared?.enabled },
        set: @escaping @MainActor (Bool) -> Bool = { CoreBrightnessLogoLight.shared?.setEnabled($0) ?? false }
    ) {
        self.read = read
        self.set = set
    }

    func setListening(_ listening: Bool) {
        guard self.listening != listening else { return }
        self.listening = listening
        value = listening ? read() : nil
    }

    func toggle() {
        let current = read()
        var next = current
        if let current {
            let sent = set(!current)
            next = read()
            if !sent || next != !current {
                Log.shell.error("CoreBrightness did not confirm the Apple logo light change")
            }
        }
        guard listening, next != value else { return }
        value = next
        onChange?(next)
    }
}

// The persistent mode is independent of the LED's instantaneous output during display sleep.
@MainActor
private final class CoreBrightnessLogoLight {
    private typealias CopyProperty = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias SetProperty = @convention(c) (AnyObject, Selector, NSNumber, NSString) -> Bool

    static let shared: CoreBrightnessLogoLight? = TouchDisplay.isPROLEDMac ? CoreBrightnessLogoLight() : nil

    private let modeKey: NSString = "LEBacklightMode"
    private let copySelector = NSSelectorFromString("copyPropertyForKey:")
    private let setSelector = NSSelectorFromString("setProperty:forKey:")
    private let client: NSObject
    private let copyProperty: CopyProperty
    private let setProperty: SetProperty

    private init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let type = NSClassFromString("BrightnessSystemClient") as? NSObject.Type,
              type.instancesRespond(to: copySelector), type.instancesRespond(to: setSelector)
        else { return nil }
        client = type.init()
        copyProperty = unsafeBitCast(client.method(for: copySelector), to: CopyProperty.self)
        setProperty = unsafeBitCast(client.method(for: setSelector), to: SetProperty.self)
    }

    var enabled: Bool? {
        guard let mode = copyProperty(client, copySelector, modeKey)?.takeRetainedValue() as? NSNumber else {
            return nil
        }
        return mode.intValue != 0
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        // Mode 2 restores automatic illumination. Mode 0 turns it off.
        setProperty(client, setSelector, NSNumber(value: enabled ? 2 : 0), modeKey)
    }
}
