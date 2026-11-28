// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import AVFAudio

enum ShellRingtone: String, Sendable {
    case radar = "Radar"
    case alarm = "Alarm"
    case beacon = "Beacon"
    case chimes = "Chimes"
    case marimba = "Marimba"
    case opening = "Opening"
    case silk = "Silk"
}

@MainActor
final class ShellRingtonePlayer {
    private var player: AVAudioPlayer?

    func stop() {
        player?.stop()
        player = nil
    }

    func play(_ tone: ShellRingtone) {
        let directory = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/ToneLibrary.framework/Resources/Ringtones")
        let url = directory.appendingPathComponent(tone.rawValue).appendingPathExtension("m4r")
        stop()
        player = try? AVAudioPlayer(contentsOf: url)
        if player?.play() != true { NSSound.beep() }
    }
}
