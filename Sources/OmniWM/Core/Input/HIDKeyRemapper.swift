// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import Foundation
import IOKit.hidsystem

struct HIDKeyboardModifierMapping: Equatable {
    let source: UInt64
    let destination: UInt64
    static let userKeyMappingKey = "UserKeyMapping"
    private static let sourceKey = "HIDKeyboardModifierMappingSrc"
    private static let destinationKey = "HIDKeyboardModifierMappingDst"

    func applying(to mappings: [Self]) -> [Self] {
        mappings.filter { $0.source != source } + [self]
    }

    func restoring(current: [Self], original: [Self]) -> [Self] {
        var restored = current.filter { $0 != self }
        if !restored.contains(where: { $0.source == source }) {
            restored.append(contentsOf: original.filter { $0.source == source && $0 != self })
        }
        return restored
    }

    static func mappings(fromPropertyValue value: Any?) -> [HIDKeyboardModifierMapping]? {
        guard let value else { return [] }
        guard let entries = value as? [[String: Any]] else { return nil }
        var mappings: [HIDKeyboardModifierMapping] = []
        mappings.reserveCapacity(entries.count)
        for entry in entries {
            guard let source = entry[sourceKey] as? UInt64,
                  let destination = entry[destinationKey] as? UInt64
            else { return nil }
            mappings.append(HIDKeyboardModifierMapping(source: source, destination: destination))
        }
        return mappings
    }

    static func propertyValue(for mappings: [HIDKeyboardModifierMapping]) -> CFArray {
        mappings.map { [sourceKey: $0.source, destinationKey: $0.destination] } as CFArray
    }
}

enum CapsLockHyperMapping {
    static let capsLockSource: UInt64 = 0x700000039
    static let f18KeyCode = UInt32(kVK_F18)
    static let omniMapping = HIDKeyboardModifierMapping(source: capsLockSource, destination: 0x70000006D)
}

enum DoNotDisturbKeyMapping {
    static let keyCode = UInt32(kVK_F20)
    // Generic Desktop System Do Not Disturb (0x01/0x9B) to Keyboard F20 (0x07/0x6F).
    static let mapping = HIDKeyboardModifierMapping(source: 0x10000009B, destination: 0x70000006F)
}

final class HIDKeyRemapper {
    private let mapping: HIDKeyboardModifierMapping
    private let readUserKeyMapping: () -> Any?
    private let writeUserKeyMapping: (CFArray) -> Bool
    private var originalMappings: [HIDKeyboardModifierMapping]?

    var hasPendingRestore: Bool {
        originalMappings != nil
    }

    init(
        mapping: HIDKeyboardModifierMapping,
        readUserKeyMapping: @escaping () -> Any? = {
            IOHIDEventSystemClientCopyProperty(
                IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault),
                HIDKeyboardModifierMapping.userKeyMappingKey as CFString
            )
        },
        writeUserKeyMapping: @escaping (CFArray) -> Bool = {
            IOHIDEventSystemClientSetProperty(
                IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault),
                HIDKeyboardModifierMapping.userKeyMappingKey as CFString,
                $0
            )
        }
    ) {
        self.mapping = mapping
        self.readUserKeyMapping = readUserKeyMapping
        self.writeUserKeyMapping = writeUserKeyMapping
    }

    func apply(preservingExistingMappings: Bool = false) -> Bool {
        if hasPendingRestore { return true }
        guard let currentMappings = readMappings() else { return false }
        if preservingExistingMappings, currentMappings.contains(where: {
            $0 != mapping && ($0.source == mapping.source || $0.destination == mapping.destination
                || $0.source == mapping.destination)
        }) {
            return false
        }
        guard writeMappings(mapping.applying(to: currentMappings)) else { return false }
        originalMappings = currentMappings
        return true
    }

    func restore() {
        guard let originalMappings,
              let currentMappings = readMappings(),
              writeMappings(mapping.restoring(current: currentMappings, original: originalMappings))
        else { return }
        self.originalMappings = nil
    }

    private func readMappings() -> [HIDKeyboardModifierMapping]? {
        HIDKeyboardModifierMapping.mappings(fromPropertyValue: readUserKeyMapping())
    }

    private func writeMappings(_ mappings: [HIDKeyboardModifierMapping]) -> Bool {
        writeUserKeyMapping(HIDKeyboardModifierMapping.propertyValue(for: mappings))
    }
}
