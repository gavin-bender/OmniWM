// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import TOML

struct KasetSettings: Equatable, Sendable {
    enum Style: String, Sendable {
        case blur
        case gradient
    }

    var desktop = false
    var lockScreen = false
    var style = Style.blur
    // An absent list follows all displays, including newly connected ones.
    var displays: Set<String>?
    var lock = LockAppearance()
    var animate = false
    var reactive = false

    struct LockAppearance: Equatable, Sendable {
        enum Player: String, Sendable { case hidden, cover, details }
        enum Background: String, Sendable { case system, twilight, lagoon, image }

        var player = Player.cover
        var background = Background.system
        var imagePath: String?
        var music: Style?
        // External displays must have a unique, persistent ID. Never reuse the desktop's numeric fallback.
        var displayUUID: String?
        var lyrics = false

        var needsMedia: Bool { player != .hidden || music != nil }
        var showsLyrics: Bool { player == .details && lyrics }
    }

    static func key(for monitor: Monitor) -> String {
        monitor.displayUUID ?? "id-\(monitor.displayId)"
    }

    func includes(_ monitor: Monitor) -> Bool {
        desktop && (displays?.contains(Self.key(for: monitor)) ?? true)
    }

    static func read(_ node: TOMLNode?, problems: inout [String]) -> Self {
        guard let node else { return Self() }
        guard case let .table(values) = node else {
            ShellConfig.report("shell.toml: kaset must be a table", &problems)
            return Self()
        }
        ShellConfig.unknownKeys(
            in: values, known: [
                "desktop", "lockScreen", "style", "displays", "lockPlayer", "lockBackground",
                "lockImage", "lockMusic", "lockDisplay", "animate", "reactive", "lockLyrics"
            ], of: "kaset", &problems
        )
        var settings = Self()
        for (key, path) in [
            ("desktop", \Self.desktop), ("lockScreen", \Self.lockScreen), ("animate", \Self.animate),
            ("reactive", \Self.reactive), ("lockLyrics", \Self.lock.lyrics)
        ] {
            guard let value = values[key] else { continue }
            if case let .boolean(flag) = value {
                settings[keyPath: path] = flag
            } else {
                ShellConfig.report("shell.toml: kaset.\(key) must be true or false", &problems)
            }
        }
        if let style = values["style"] {
            if case let .string(name) = style, let parsed = Style(rawValue: name) {
                settings.style = parsed
            } else {
                ShellConfig.report("shell.toml: kaset.style must be blur or gradient", &problems)
            }
        }
        if let entry = values["lockPlayer"] {
            if case let .string(value) = entry, let player = LockAppearance.Player(rawValue: value) {
                settings.lock.player = player
            } else {
                settings.lock.player = .hidden
                ShellConfig.report("shell.toml: kaset.lockPlayer must be hidden, cover or details", &problems)
            }
        }
        if let entry = values["lockBackground"] {
            if case let .string(value) = entry, let background = LockAppearance.Background(rawValue: value) {
                settings.lock.background = background
            } else {
                ShellConfig.report("shell.toml: invalid kaset.lockBackground", &problems)
            }
        }
        if let entry = values["lockImage"] {
            if case let .string(path) = entry, path.hasPrefix("/") {
                settings.lock.imagePath = path
            } else {
                ShellConfig.report("shell.toml: kaset.lockImage needs an absolute file path", &problems)
            }
        }
        if let entry = values["lockMusic"] {
            if case let .string(value) = entry, let style = Style(rawValue: value) {
                settings.lock.music = style
            } else {
                ShellConfig.report("shell.toml: kaset.lockMusic must be blur or gradient", &problems)
            }
        }
        if let entry = values["lockDisplay"] {
            if case let .string(value) = entry, let uuid = DisplayUUID.canonical(value) {
                settings.lock.displayUUID = uuid
            } else {
                settings.lockScreen = false
                ShellConfig.report("shell.toml: invalid kaset.lockDisplay, Lock Screen disabled", &problems)
            }
        }
        if let displays = values["displays"] {
            settings.displays = []
            guard case let .array(entries) = displays else {
                ShellConfig.report("shell.toml: kaset.displays must be a list of display identifiers", &problems)
                return settings
            }
            for entry in entries {
                if case let .string(key) = entry, let uuid = DisplayUUID.canonical(key) {
                    settings.displays?.insert(uuid)
                } else if case let .string(key) = entry, key.hasPrefix("id-"), UInt32(key.dropFirst(3)) != nil {
                    settings.displays?.insert(key)
                } else {
                    ShellConfig.report("shell.toml: invalid Kaset display identifier", &problems)
                }
            }
        }
        return settings
    }

    func save(profile: String, in directory: URL) throws -> Bool {
        let prefix = ShellProfiles.key("kaset", of: profile)
        let list = displays.map { "[" + $0.sorted().map { ShellTOMLText.quoted($0) }.joined(separator: ", ") + "]" }
        return try ShellProfiles.setTopLevel([
            (prefix + ["desktop"], String(desktop)),
            (prefix + ["animate"], String(animate)),
            (prefix + ["reactive"], String(reactive)),
            (prefix + ["lockLyrics"], String(lock.lyrics)),
            (prefix + ["lockScreen"], String(lockScreen)),
            (prefix + ["lockPlayer"], ShellTOMLText.quoted(lock.player.rawValue)),
            (prefix + ["lockBackground"], ShellTOMLText.quoted(lock.background.rawValue)),
            (prefix + ["lockImage"], lock.imagePath.map { ShellTOMLText.quoted($0) }),
            (prefix + ["lockMusic"], lock.music.map { ShellTOMLText.quoted($0.rawValue) }),
            (prefix + ["lockDisplay"], lock.displayUUID.map { ShellTOMLText.quoted($0) }),
            (prefix + ["style"], ShellTOMLText.quoted(style.rawValue)),
            (prefix + ["displays"], list)
        ], in: directory)
    }
}
