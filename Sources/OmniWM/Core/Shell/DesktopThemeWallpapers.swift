// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import TOML

struct DesktopThemeWallpapers: Equatable, Sendable {
    var light: URL?
    var dark: URL?
    private var lightArtist: String?
    private var darkArtist: String?

    init(light: URL? = nil, dark: URL? = nil) {
        self.light = light
        self.dark = dark
    }

    init(theme: [String: TOMLNode], source: URL, overrides: Self?, problems: inout [String]) {
        let directory = source.deletingLastPathComponent().resolvingSymlinksInPath()

        func file(_ key: String) -> URL? {
            guard let node = theme[key] else { return nil }
            if case let .string(path) = node, !path.isEmpty, !(path as NSString).isAbsolutePath {
                let url = directory.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
                if url.path.hasPrefix(directory.standardizedFileURL.path + "/") {
                    return url
                }
            }
            ShellConfig.report(
                "\(source.lastPathComponent): \(key) must be a local path inside the themes folder",
                &problems
            )
            return nil
        }
        func artist(_ key: String) -> String? {
            guard let node = theme[key] else { return nil }
            if case let .string(raw) = node {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
            ShellConfig.report("\(source.lastPathComponent): \(key) must be a nonempty artist name", &problems)
            return nil
        }

        let sharedArtist = artist("wallpaperArtist")
        let dayArtist = artist("wallpaperArtistLight") ?? sharedArtist
        let nightArtist = artist("wallpaperArtistDark") ?? sharedArtist
        light = overrides?.light ?? file("wallpaperLight")
        dark = overrides?.dark ?? file("wallpaperDark")
        lightArtist = light != nil && overrides?.light == nil ? dayArtist : nil
        darkArtist = dark != nil && overrides?.dark == nil ? nightArtist : nil
    }

    func url(isDark: Bool) -> URL? {
        isDark ? dark : light
    }

    func artist(isDark: Bool) -> String? {
        isDark ? darkArtist : lightArtist
    }

    static func overrides(_ node: TOMLNode?, problems: inout [String]) -> [String: Self] {
        guard let node else { return [:] }
        guard case let .table(themes) = node else {
            ShellConfig.report("themeWallpapers must be a table", &problems)
            return [:]
        }
        var overrides: [String: Self] = [:]
        for (name, node) in themes {
            guard ShellConfig.isDesktopPalette(name), case let .table(entries) = node else {
                ShellConfig.report("themeWallpapers.\(name) must describe a named palette", &problems)
                continue
            }
            var pair = Self()
            for (key, node) in entries {
                guard ["light", "dark"].contains(key), case let .string(path) = node,
                      (path as NSString).isAbsolutePath
                else {
                    ShellConfig.report(
                        "themeWallpapers.\(name).\(key) must be a light or dark image's absolute path",
                        &problems
                    )
                    continue
                }
                let url = URL(fileURLWithPath: path)
                if key == "light" { pair.light = url } else { pair.dark = url }
            }
            overrides[name] = pair
        }
        return overrides
    }
}
