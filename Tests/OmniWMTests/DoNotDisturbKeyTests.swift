// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
@testable import OmniWM
import XCTest

@MainActor
final class DoNotDisturbKeyTests: XCTestCase {
    func testOnlyDNDRemapTogglesAppearanceAndItIgnoresRepeat() throws {
        let keyboard = Keyboard()
        let center = keyboard.makeCenter()
        center.start()
        defer { center.stop() }

        XCTAssertTrue(keyboard.mappings.isEmpty)
        let down = try keyEvent(DoNotDisturbKeyMapping.keyCode, down: true)
        XCTAssertNotNil(center.handleHyperTriggerEvent(type: .keyDown, event: down))
        center.updateBindings([], darkModeOnDoNotDisturbKey: true)
        XCTAssertEqual(keyboard.mappings, [DoNotDisturbKeyMapping.mapping])

        let f6 = try keyEvent(UInt32(kVK_F6), down: true)
        XCTAssertNotNil(center.handleHyperTriggerEvent(type: .keyDown, event: f6))
        XCTAssertEqual(keyboard.toggles, 0)
        let repeatEvent = try keyEvent(DoNotDisturbKeyMapping.keyCode, down: true)
        repeatEvent.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        let up = try keyEvent(DoNotDisturbKeyMapping.keyCode, down: false)
        for count in 1 ... 2 {
            XCTAssertNil(center.handleHyperTriggerEvent(type: .keyDown, event: down))
            XCTAssertNil(center.handleHyperTriggerEvent(type: .keyDown, event: repeatEvent))
            XCTAssertNil(center.handleHyperTriggerEvent(type: .keyUp, event: up))
            XCTAssertEqual(keyboard.toggles, count)
        }

        center.updateBindings([], darkModeOnDoNotDisturbKey: false)
        XCTAssertTrue(keyboard.mappings.isEmpty)
        XCTAssertNotNil(center.handleHyperTriggerEvent(type: .keyDown, event: down))
    }

    func testPausingRecordingAndStoppingRestoreTheDNDKey() {
        let unrelated = HIDKeyboardModifierMapping(source: 0x700000004, destination: 0x700000005)
        let keyboard = Keyboard(mappings: [unrelated])
        let center = keyboard.makeCenter()
        center.updateBindings([], darkModeOnDoNotDisturbKey: true)
        center.start()
        XCTAssertEqual(keyboard.mappings, [unrelated, DoNotDisturbKeyMapping.mapping])

        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))
        XCTAssertEqual(keyboard.mappings, [unrelated])
        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))
        XCTAssertEqual(keyboard.mappings, [unrelated, DoNotDisturbKeyMapping.mapping])

        center.setCommandHotkeysSuspended(true)
        XCTAssertEqual(keyboard.mappings, [unrelated])
        center.setCommandHotkeysSuspended(false)
        XCTAssertEqual(keyboard.mappings, [unrelated, DoNotDisturbKeyMapping.mapping])

        center.stop()
        XCTAssertEqual(keyboard.mappings, [unrelated])
    }

    func testExistingShortcutAndHIDMappingsTakePrecedence() {
        let alternateDND = HIDKeyboardModifierMapping(
            source: DoNotDisturbKeyMapping.mapping.source, destination: 0x700000068
        )
        let keyboard = Keyboard(mappings: [alternateDND])
        let center = keyboard.makeCenter()
        center.updateBindings(
            [], systemHyperTrigger: .key(DoNotDisturbKeyMapping.keyCode), darkModeOnDoNotDisturbKey: true
        )
        center.start()
        defer { center.stop() }
        XCTAssertEqual(center.doNotDisturbKeyRemapFailure, .keyInUse)
        XCTAssertEqual(keyboard.mappings, [alternateDND])

        center.updateBindings([], darkModeOnDoNotDisturbKey: true)
        XCTAssertEqual(center.doNotDisturbKeyRemapFailure, .remapUnavailable)
        XCTAssertEqual(keyboard.mappings, [alternateDND])
    }

    func testKeyboardCaptureMustBeAvailableBeforeRemapping() {
        let keyboard = Keyboard()
        let center = keyboard.makeCenter(tapAvailable: false)
        center.updateBindings([], darkModeOnDoNotDisturbKey: true)
        center.start()
        defer { center.stop() }
        XCTAssertEqual(center.doNotDisturbKeyRemapFailure, .eventTapUnavailable)
        XCTAssertTrue(keyboard.mappings.isEmpty)
    }

    private func keyEvent(_ keyCode: UInt32, down: Bool) throws -> CGEvent {
        try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: down))
    }

    @MainActor
    private final class Keyboard {
        var mappings: [HIDKeyboardModifierMapping]
        var toggles = 0
        var tapEnabled = false

        init(mappings: [HIDKeyboardModifierMapping] = []) {
            self.mappings = mappings
        }

        func makeCenter(tapAvailable: Bool = true) -> HotkeyCenter {
            HotkeyCenter(
                doNotDisturbKeyRemapper: HIDKeyRemapper(
                    mapping: DoNotDisturbKeyMapping.mapping,
                    readUserKeyMapping: { HIDKeyboardModifierMapping.propertyValue(for: self.mappings) },
                    writeUserKeyMapping: { property in
                        guard let mappings = HIDKeyboardModifierMapping.mappings(fromPropertyValue: property) else {
                            return false
                        }
                        self.mappings = mappings
                        return true
                    }
                ),
                toggleDarkMode: { self.toggles += 1 },
                tapOverride: HotkeyTapOperations(
                    create: { _, _, _ in tapAvailable ? CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil) : nil },
                    isEnabled: { _ in self.tapEnabled },
                    setEnabled: { _, enabled in self.tapEnabled = enabled }
                )
            )
        }
    }
}
