// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct MediaProcessOwner: Equatable {
    let pid: pid_t
    let bundle: String
    let name: String

    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t

    private static let responsiblePID: ResponsiblePID? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2),
        "responsibility_get_pid_responsible_for_pid"
    ).map { unsafeBitCast($0, to: ResponsiblePID.self) }

    static func pid(for source: pid_t) -> pid_t {
        guard source > 0, let owner = responsiblePID?(source), owner > 0 else { return source }
        return owner
    }

    @MainActor
    static func resolve(_ source: pid_t) -> Self? {
        let owner = pid(for: source)
        guard owner > 0, let app = NSRunningApplication(processIdentifier: owner),
              let bundle = app.bundleIdentifier else { return nil }
        return Self(pid: owner, bundle: bundle, name: app.localizedName ?? "")
    }
}
