// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

/// Launch directly so the helper inherits OmniWM's Accessibility attribution.
/// The private stdin pipe carries commands and ends the session on host exit.
@MainActor
final class BundledBeacon {
    static let shared = BundledBeacon()
    static let settingsTitle = "Vorssaint settings"

    private let executable: URL?
    private var session: (process: Process, input: FileHandle)?
    private var pendingStart: Task<Void, Never>?
    private var settingsRequested = false
    var isBundled: Bool { executable != nil }

    private init() {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Beacon.app/Contents/MacOS/Beacon")
        executable = Bundle.main.bundleIdentifier == "com.barut.OmniWM.dev"
            && FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    func start() {
        guard let executable, session?.process.isRunning != true, pendingStart == nil else { return }
        pendingStart = Task { [self] in
            // The previous host's helper or a LaunchServices handoff may
            // still be exiting. Don't race it for the global shortcut.
            for _ in 0..<20 {
                if !hasExistingHelper { break }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            pendingStart = nil
            if !hasExistingHelper { launch(executable) }
            if settingsRequested { sendSettingsRequest() }
        }
    }

    private var hasExistingHelper: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "dev.gavinbender.beacon.dev").isEmpty
    }

    private func launch(_ executable: URL) {
        let pipe = Pipe()
        let input = pipe.fileHandleForWriting
        // A helper exiting between isRunning and write must not terminate OmniWM.
        guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            NSLog("Unable to configure Beacon command pipe")
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--omniwm-host"]
        process.standardInput = pipe
        do {
            try process.run()
            session = (process, input)
        } catch {
            NSLog("Could not launch bundled Beacon: %@", error.localizedDescription)
        }
    }

    func openSettings() {
        if session?.process.isRunning == true {
            sendSettingsRequest()
        } else {
            settingsRequested = true
            start()
        }
    }

    private func sendSettingsRequest() {
        settingsRequested = false
        do {
            guard let session, session.process.isRunning else { throw CocoaError(.executableNotLoadable) }
            // One byte per command. Beacon reads queued requests after launch.
            try session.input.write(contentsOf: Data("S".utf8))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t open Vorssaint settings"
            alert.informativeText = "Check that Beacon is bundled with OmniWM Dev and isn’t running separately."
            alert.runModal()
        }
    }

    func stop() {
        pendingStart?.cancel()
        pendingStart = nil
        settingsRequested = false
        try? session?.input.close()
        session = nil
    }
}
