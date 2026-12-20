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
    private var paletteCommand: Data?
    let activities = BeaconActivityStore()
    private var bars: [CGDirectDisplayID: Int] = [:]
    private var output: FileHandle?
    private var decoder = BeaconActivityDecoder()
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
        process.arguments = ["--omniwm-host", "--bar-activities"]
        process.standardInput = pipe
        let replies = Pipe()
        process.standardOutput = replies
        let reader = replies.fileHandleForReading
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, self.output === handle else { return }
                if data.isEmpty {
                    self.activities.current = nil
                } else if let update = self.decoder.receive(data) {
                    self.activities.current = update.displays.isEmpty ? nil : update
                }
            }
        }
        do {
            try process.run()
            output = reader
            decoder = BeaconActivityDecoder()
            session = (process, input)
            if let paletteCommand { sendPalette(paletteCommand) }
            for (id, drop) in bars { sendActivity(id, "bar \(drop)") }
        } catch {
            reader.readabilityHandler = nil
            NSLog("Could not launch bundled Beacon: %@", error.localizedDescription)
        }
    }

    func updateTheme(_ theme: @autoclosure () -> ShellTheme) {
        guard isBundled else { return }
        let palette = theme()
        let command = Self.paletteCommand(for: palette) + Self.widgetPaletteCommand(for: palette)
        guard paletteCommand != command else { return }
        activities.theme = palette
        paletteCommand = command
        sendPalette(command)
    }

    static func paletteCommand(for theme: ShellTheme) -> Data {
        // Keep uppercase S out of palette frames: older helpers treat any S as
        // a settings request. P followed immediately by a newline resets the theme.
        guard theme != .native else { return Data("P\n".utf8) }
        let roles: [ShellRole] = [.surface, .foreground, .accent, .border]
        let colors = [false, true].flatMap { paletteFields(theme, roles: roles, dark: $0) }
        return Data("P\(colors.joined(separator: " "))\n".utf8)
    }

    /// The island's pages use a dark appearance. Send the popout-specific
    /// roles separately so an older helper can still read the original palette.
    static func widgetPaletteCommand(for theme: ShellTheme) -> Data {
        guard theme != .native else { return Data() }
        let colors = paletteFields(theme, roles: [.elevatedSurface, .secondaryForeground], dark: true)
        return Data("W\(colors.joined(separator: " "))\n".utf8)
    }

    private static func paletteFields(_ theme: ShellTheme, roles: [ShellRole], dark: Bool) -> [String] {
        let appearance = dark ? ShellPalette.darkAppearance : ShellPalette.lightAppearance
        var colors: [String] = []
        appearance.performAsCurrentDrawingAppearance {
            colors = roles.map { role in
                let color = AppThemeColor(ShellRGBA(theme.resolvedColor(role, dark: dark).cgColor))
                return color.hexStripped + String(format: "%02x", Int((color.alpha * 255).rounded()))
            }
        }
        return colors
    }

    private func sendPalette(_ command: Data) {
        guard let session, session.process.isRunning else { return }
        try? session.input.write(contentsOf: command)
    }

    func registerBar(_ id: CGDirectDisplayID, drop: Int?) {
        guard isBundled, bars[id] != drop else { return }
        bars[id] = drop
        sendActivity(id, "bar \(drop ?? 0)")
    }

    func sendActivity(_ id: CGDirectDisplayID, _ action: String) {
        guard let session, session.process.isRunning,
              let command = Self.activityCommand(id, action) else { return }
        try? session.input.write(contentsOf: command)
    }

    static func activityCommand(_ id: CGDirectDisplayID, _ action: String) -> Data? {
        // Legacy helpers scan every byte for uppercase P and S.
        let payload = "\(id) \(action.lowercased())"
        guard payload.utf8.count <= 71, payload.allSatisfy({
            $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == " " || $0 == "+")
        }) else { return nil }
        return Data("B\(payload)\n".utf8)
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
            // The legacy single-byte command also works between palette frames.
            try session.input.write(contentsOf: Data("S".utf8))
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t open Vorssaint settings"
            alert.informativeText = "Check that Beacon is bundled with OmniWM Dev and isn’t running separately."
            alert.runModal()
        }
    }

    func stop() {
        output?.readabilityHandler = nil
        output = nil
        activities.current = nil
        pendingStart?.cancel()
        pendingStart = nil
        settingsRequested = false
        try? session?.input.close()
        session = nil
    }
}
