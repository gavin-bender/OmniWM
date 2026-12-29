// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Observation
import OmniWMDisplayScale
import Synchronization

public enum DesktopScaleWorker {
    // The process owning the virtual display must start before using CoreGraphics.
    public static func runIfRequested(executable: String, arguments: [String]) {
        guard let command = arguments.first else { return }
        switch command {
        case "--desktop-scale-source":
            guard arguments.count == 1 else { exit(2) }
            exit(OmniWMRunDesktopScaleSource())
        case "--desktop-scale-session":
            guard arguments.count == 2, let scale = Int32(arguments[1]) else { exit(2) }
            exit(OmniWMRunDesktopScaleSession(executable, scale))
        default:
            break
        }
    }
}

@MainActor
@Observable
final class DesktopScale {
    enum Preset: Int, CaseIterable, Identifiable, Sendable {
        case native = 100
        case scale105 = 105
        case scale110 = 110
        case scale115 = 115
        case scale120 = 120
        case threeK = 125
        case scale130 = 130
        case scale135 = 135
        case scale140 = 140
        case scale145 = 145
        case larger = 150
        case largest = 200

        var id: Int { rawValue }

        var menuLabel: String {
            let points = OmniWMDesktopScalePoints(Int32(rawValue))
            let resolution = "\(rawValue)% · \(points.width) × \(points.height)"
            return self == .native ? resolution : "\(resolution) HiDPI"
        }
    }

    struct Display: Sendable {
        let id: CGDirectDisplayID
        let name: String
        let uuid: String?
    }

    static let shared = DesktopScale()
    nonisolated private static let physical = Mutex<Display?>(nil)

    private(set) var available = false
    private(set) var preset: Preset = .native
    private(set) var isChanging = false
    private(set) var message: String?
    private(set) var hasSession = false
    private(set) var emergencyShortcut: String?

    @ObservationIgnored private var session: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var finishing = false
    @ObservationIgnored private var timedOut = false
    @ObservationIgnored private weak var runtimeState: RuntimeStateStore?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var displaySleepObservation: DisplaySleepObservation?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var retryAfter: ContinuousClock.Instant?

    private init() {}

    func start(runtimeState: RuntimeStateStore) {
        self.runtimeState = runtimeState
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayEnvironmentChanged() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayEnvironmentChanged() }
        }
        displaySleepObservation = DisplaySleepObservation { [weak self] asleep in
            if !asleep { self?.displayEnvironmentChanged() }
        }
        displayEnvironmentChanged()
    }

    func shutdown() {
        cancelRecovery()
        watchdog?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        screenObserver = nil
        wakeObserver = nil
        displaySleepObservation = nil
        stop()
    }

    func refreshAvailability() {
        available = session != nil || OmniWMDesktopScaleDisplay() != 0 || message != nil
    }

    func select(_ target: Preset) {
        guard !isChanging, target != preset else { return }
        cancelRecovery()
        message = nil
        if let input {
            beginChange()
            do {
                try input.write(contentsOf: Data("\(target.rawValue)\n".utf8))
            } catch {
                Log.shell.error("Desktop scale command failed: \(error.localizedDescription)")
                stop()
            }
            return
        }
        let display = OmniWMDesktopScaleDisplay()
        guard display != 0 else {
            message = "Connect the Odyssey G95NC in extended mode at 7680 × 2160 and 120 Hz."
            return
        }
        startSession(target, display: display)
    }

    private func startSession(_ target: Preset, display: CGDirectDisplayID) {
        guard let executable = Bundle.main.executableURL, target != .native else { return }
        message = nil
        let process = Process()
        let commands = Pipe()
        let output = Pipe()
        let writer = commands.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            message = "Could not open the desktop scaling session."
            return
        }
        process.executableURL = executable
        process.arguments = ["--desktop-scale-session", String(target.rawValue)]
        process.standardInput = commands
        process.standardOutput = output
        do {
            try process.run()
        } catch {
            Log.shell.error("Desktop scale session failed to launch: \(error.localizedDescription)")
            message = "Could not start desktop scaling."
            return
        }
        let physical = Display(
            id: display,
            name: NSScreen.screens.first(where: { $0.displayId == display })?.localizedName ?? "Odyssey G95NC",
            uuid: SkyLight.displayUUID(for: display)
        )
        Self.physical.withLock { $0 = physical }
        session = process
        hasSession = true
        input = writer
        beginChange()

        let reader = output.fileHandleForReading
        Task.detached { [weak self] in
            var pending = Data()
            while true {
                let chunk = reader.availableData
                guard !chunk.isEmpty else { break }
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[..<newline], as: UTF8.self)
                    pending.removeSubrange(...newline)
                    await self?.receiveWorkerMessage(line)
                }
            }
            process.waitUntilExit()
            await self?.didExit(status: process.terminationStatus)
        }
    }

    func restoreNative() {
        cancelRecovery()
        runtimeState?.desktopScale = nil
        guard session != nil, !finishing else { return }
        beginChange()
        stop()
    }

    nonisolated static func physicalDisplay() -> Display? {
        physical.withLock { $0 }
    }

    nonisolated static func isMirrorSource(_ display: CGDirectDisplayID) -> Bool {
        OmniWMIsDesktopScaleSource(display)
    }

    private func displayEnvironmentChanged() {
        refreshAvailability()
        scheduleRecovery()
    }

    private func scheduleRecovery() {
        guard session == nil, recovery == nil, let saved = runtimeState?.desktopScale,
              let target = Preset(rawValue: saved.percent), target != .native,
              retryAfter.map({ ContinuousClock.now >= $0 }) ?? true
        else { return }

        recovery = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                let display = OmniWMDesktopScaleDisplay()
                guard display != 0, SkyLight.displayUUID(for: display) == saved.displayUUID else { continue }
                recovery = nil
                retryAfter = ContinuousClock.now + .seconds(20)
                startSession(target, display: display)
                return
            }
            self?.recovery = nil
        }
    }

    private func cancelRecovery() {
        recovery?.cancel()
        recovery = nil
    }

    private func beginChange() {
        isChanging = true
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, let session else { return }
            timedOut = true
            stop()
            if session.isRunning { session.terminate() }
        }
    }

    private func stop() {
        finishing = true
        try? input?.close()
        input = nil
    }

    private func receiveWorkerMessage(_ line: String) {
        if line == "emergency-stop" {
            restoreNative()
            runtimeState?.flushNow()
        } else if line == "emergency-shortcut=1" {
            emergencyShortcut = "⌃⌥⇧Esc"
        } else if line.hasPrefix("scale="), let scale = Int(line.dropFirst(6)),
                  let confirmed = Preset(rawValue: scale) {
            confirm(confirmed)
        }
    }

    private func confirm(_ preset: Preset) {
        guard !finishing else { return }
        self.preset = preset
        retryAfter = nil
        if preset == .native {
            runtimeState?.desktopScale = nil
        } else if let uuid = Self.physicalDisplay()?.uuid {
            runtimeState?.desktopScale = RuntimeDesktopScale(displayUUID: uuid, percent: preset.rawValue)
        }
        isChanging = false
        watchdog?.cancel()
    }

    private func didExit(status: Int32) {
        let interrupted = (!finishing || timedOut) && preset != .native
        watchdog?.cancel()
        try? input?.close()
        input = nil
        session = nil
        hasSession = false
        emergencyShortcut = nil
        Self.physical.withLock { $0 = nil }
        preset = .native
        isChanging = false
        finishing = false
        if status == 6 {
            message = "Could not verify native mode. Check the Odyssey in Displays Settings."
        } else if timedOut {
            message = "The display change timed out."
        } else {
            message = switch status {
            case 0: nil
            case 3: "Connect the Odyssey G95NC in extended mode at 7680 × 2160 and 120 Hz."
            case 9: "The display connection changed. Native mode was restored."
            default: "Could not apply desktop scaling."
            }
        }
        timedOut = false
        refreshAvailability()
        if interrupted { scheduleRecovery() }
    }
}
