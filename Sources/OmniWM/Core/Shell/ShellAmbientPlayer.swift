// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AVFAudio
import Foundation

enum ShellAmbientSound: String, CaseIterable, Sendable {
    case rain, white, pink, brown, fireplace, car
}

enum ShellAmbientCommand: Equatable, Sendable {
    case play(ShellAmbientSound)
    case stop
    case stopSound(ShellAmbientSound)
    case set(percent: Double)
    case setSound(ShellAmbientSound, percent: Double)
    case spatial(Bool)

    init?(words: [String]) {
        switch words {
        case ["stop"]: self = .stop
        case ["spatial", "on"]: self = .spatial(true)
        case ["spatial", "off"]: self = .spatial(false)
        case let words where words.count == 2 && words[0] == "play":
            guard let sound = ShellAmbientSound(rawValue: words[1]) else { return nil }
            self = .play(sound)
        case let words where words.count == 2 && words[0] == "stop":
            guard let sound = ShellAmbientSound(rawValue: words[1]) else { return nil }
            self = .stopSound(sound)
        case let words where words.count == 2 && words[0] == "set":
            guard let percent = Double(words[1]), percent.isFinite else { return nil }
            self = .set(percent: percent)
        case let words where words.count == 3 && words[0] == "set":
            guard let sound = ShellAmbientSound(rawValue: words[1]),
                  let percent = Double(words[2]), percent.isFinite else { return nil }
            self = .setSound(sound, percent: percent)
        default: return nil
        }
    }
}

struct ShellAmbientState: Equatable, Sendable {
    var sounds: [ShellAmbientSound: Double] = [:]
    var failed = false
    var spatial = false

    func write(into writer: inout ShellValueWriter) {
        writer.map(3)
        writer.key("sounds")
        writer.map(sounds.count)
        for sound in ShellAmbientSound.allCases {
            guard let level = sounds[sound] else { continue }
            writer.key(sound.rawValue)
            writer.number(level)
        }
        writer.key("failed")
        writer.bool(failed)
        writer.key("spatial")
        writer.bool(spatial)
    }
}

@MainActor
final class ShellAmbientPlayer {
    private var players: [ShellAmbientSound: AVAudioPlayer] = [:]
    private var levels: [ShellAmbientSound: Double] = [:]
    private var defaultLevel = 0.4
    private var failed = false
    private var spatial = false

    var state: ShellAmbientState {
        ShellAmbientState(sounds: levels.filter { players[$0.key] != nil }, failed: failed, spatial: spatial)
    }

    func perform(_ command: ShellAmbientCommand) {
        switch command {
        case let .play(sound): play(sound)
        case .stop: stop()
        case let .stopSound(sound):
            players.removeValue(forKey: sound)?.stop()
            failed = false
            updateVolumes()
        case let .set(percent):
            defaultLevel = min(max(percent / 100, 0), 1)
            for sound in players.keys { levels[sound] = defaultLevel }
            updateVolumes()
        case let .setSound(sound, percent):
            levels[sound] = min(max(percent / 100, 0), 1)
            updateVolumes()
        case let .spatial(enabled): setSpatial(enabled)
        }
    }

    func stop() {
        players.values.forEach { $0.stop() }
        players.removeAll()
        failed = false
    }

    private func play(_ sound: ShellAmbientSound) {
        guard players[sound] == nil else { return }
        guard let next = makePlayer(for: sound, spatial: spatial), next.play() else {
            failed = true
            return
        }
        levels[sound] = levels[sound] ?? defaultLevel
        players[sound] = next
        failed = false
        updateVolumes()
    }

    private func setSpatial(_ enabled: Bool) {
        guard enabled != spatial else { return }
        var replacements: [ShellAmbientSound: AVAudioPlayer] = [:]
        for (sound, current) in players {
            guard let next = makePlayer(for: sound, spatial: enabled) else { break }
            next.currentTime = current.currentTime
            guard next.play() else { break }
            replacements[sound] = next
        }
        guard replacements.count == players.count else {
            replacements.values.forEach { $0.stop() }
            failed = true
            return
        }
        players.values.forEach { $0.stop() }
        players = replacements
        spatial = enabled
        failed = false
        updateVolumes()
    }

    private func makePlayer(for sound: ShellAmbientSound, spatial: Bool) -> AVAudioPlayer? {
        let name = "ambient-" + sound.rawValue + (spatial ? "-spatial" : "")
        guard let url = Bundle.omniWMResources.url(forResource: name, withExtension: "caf"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.numberOfLoops = -1
        player.volume = 0
        return player.prepareToPlay() ? player : nil
    }

    private func updateVolumes() {
        let activeLevels = state.sounds
        let power = activeLevels.values.reduce(0) { $0 + $1 * $1 }
        // Keep the relative levels when several tracks are near full volume.
        let headroom = max(1, power.squareRoot())
        for (sound, level) in activeLevels {
            players[sound]?.setVolume(Float(level / headroom), fadeDuration: 0.08)
        }
    }
}
