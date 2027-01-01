// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
import Carbon
import Foundation
import IOKit.hidsystem

struct HotkeyPlannedRegistration: Equatable {
    let binding: KeyBinding
    let command: HotkeyCommand
    let repeatWhileHeld: Bool
    let onRelease: Bool

    init(binding: KeyBinding, command: HotkeyCommand, repeatWhileHeld: Bool = false, onRelease: Bool = false) {
        self.binding = binding
        self.command = command
        self.repeatWhileHeld = repeatWhileHeld
        self.onRelease = onRelease
    }

    var tapEntry: CommandHotkeyTapMatcher.Entry {
        .init(binding: binding, command: command, repeatWhileHeld: repeatWhileHeld, onRelease: onRelease)
    }
}

enum HotkeyRegistrationFailureReason: Equatable {
    case duplicateBinding
    case systemReserved
    case eventTapUnavailable
}

enum SystemHyperTriggerFailure: Equatable {
    case eventTapUnavailable
    case capsLockRemapUnavailable
}

enum DoNotDisturbKeyRemapFailure: Equatable {
    case eventTapUnavailable
    case keyInUse
    case remapUnavailable
}

struct HotkeyRegistrationPlan: Equatable {
    let registrations: [HotkeyPlannedRegistration]
    let sideSpecificRegistrations: [HotkeyPlannedRegistration]
    let mouseButtonRegistrations: [MouseButtonBinding: HotkeyCommand]
    var failures: [HotkeyCommand: HotkeyRegistrationFailureReason]

    init(
        registrations: [HotkeyPlannedRegistration],
        sideSpecificRegistrations: [HotkeyPlannedRegistration] = [],
        mouseButtonRegistrations: [MouseButtonBinding: HotkeyCommand] = [:],
        failures: [HotkeyCommand: HotkeyRegistrationFailureReason]
    ) {
        self.registrations = registrations
        self.sideSpecificRegistrations = sideSpecificRegistrations
        self.mouseButtonRegistrations = mouseButtonRegistrations
        self.failures = failures
    }
}

struct HotkeyRuntimeConfiguration: Equatable {
    let bindings: [HotkeyBinding]
    let systemHyperTrigger: SystemHyperTrigger
    let darkModeOnDoNotDisturbKey: Bool

    init(
        bindings: [HotkeyBinding] = [],
        systemHyperTrigger: SystemHyperTrigger = .default,
        darkModeOnDoNotDisturbKey: Bool = false
    ) {
        self.bindings = bindings
        self.systemHyperTrigger = systemHyperTrigger
        self.darkModeOnDoNotDisturbKey = darkModeOnDoNotDisturbKey
    }
}
