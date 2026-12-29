// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Observation

enum ShellDesktopScaleCommand: Equatable, Sendable {
    case select(DesktopScale.Preset)
    case restore

    init?(words: [String]) {
        if words == ["restore"] {
            self = .restore
        } else if words.count == 1, let percent = Int(words[0]), let preset = DesktopScale.Preset(rawValue: percent) {
            self = .select(preset)
        } else {
            return nil
        }
    }
}

struct ShellDesktopScale: Equatable, Sendable, ShellValueWritable {
    let preset: DesktopScale.Preset
    let changing: Bool
    let canRestore: Bool
    let message: String?
    var emergencyShortcut: String? = nil

    func write(into writer: inout ShellValueWriter) {
        writer.map(6)
        writer.key("preset")
        writer.number(Double(preset.rawValue))
        writer.key("presets")
        writer.array(DesktopScale.Preset.allCases.count)
        for preset in DesktopScale.Preset.allCases { writer.number(Double(preset.rawValue)) }
        writer.key("changing")
        writer.bool(changing)
        writer.key("canRestore")
        writer.bool(canRestore)
        writer.key("message")
        if let message { writer.string(message) } else { writer.null() }
        writer.key("emergencyShortcut")
        if let emergencyShortcut { writer.string(emergencyShortcut) } else { writer.null() }
    }
}

@MainActor
final class ShellDesktopScaleMonitor: ShellDeviceSource {
    private(set) var value: ShellDesktopScale?
    var onChange: ((ShellDesktopScale?) -> Void)?
    private var screenObserver: NSObjectProtocol?
    private var observation = 0

    isolated deinit { stop() }

    func setListening(_ listening: Bool) {
        guard listening != (screenObserver != nil) else { return }
        if listening {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { DesktopScale.shared.refreshAvailability() }
            }
            DesktopScale.shared.refreshAvailability()
            observeScale()
        } else {
            stop()
        }
    }

    private func stop() {
        observation &+= 1
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        value = nil
    }

    private func observeScale() {
        guard screenObserver != nil else { return }
        observation &+= 1
        let generation = observation
        let current: ShellDesktopScale? = withObservationTracking {
            let scale = DesktopScale.shared
            guard scale.available else { return nil }
            return ShellDesktopScale(
                preset: scale.preset, changing: scale.isChanging, canRestore: scale.hasSession,
                message: scale.message, emergencyShortcut: scale.emergencyShortcut
            )
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observation == generation else { return }
                self.observeScale()
            }
        }
        guard value != current else { return }
        value = current
        onChange?(current)
    }
}
