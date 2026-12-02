// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AVFAudio
import Foundation

// swift Scripts/render-ambient-spatial.swift Sources/OmniWM/Resources
// The listener faces negative Z. Stereo recordings use a pair of point sources.
let scenes: [(String, [AVAudio3DPoint])] = [
    ("rain", [.init(x: -0.8, y: 1.8, z: -0.6), .init(x: 0.8, y: 1.8, z: -0.6)]),
    ("white", [.init(x: -1.4, y: 0.5, z: -1.1)]),
    ("pink", [.init(x: 1.4, y: 0.2, z: -0.8)]),
    ("brown", [.init(x: -0.5, y: -0.6, z: 1.5)]),
    ("fireplace", [.init(x: 0.6, y: -0.4, z: -1.4), .init(x: 1.4, y: -0.4, z: -1.2)]),
    ("car", [.init(x: -0.9, y: -0.2, z: 1.1), .init(x: 0.9, y: -0.2, z: 1.1)])
]

enum RenderError: Error {
    case invalidInput, unsupportedRenderer, silentOutput
}

func render(_ sound: String, positions: [AVAudio3DPoint], in directory: URL) throws {
    let file = try AVAudioFile(forReading: directory.appendingPathComponent("ambient-\(sound).caf"))
    guard let length = AVAudioFrameCount(exactly: file.length), length > 0,
          file.processingFormat.channelCount == positions.count,
          let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: length),
          let inputData = input.floatChannelData,
          let mono = AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 1),
          let stereo = AVAudioFormat(standardFormatWithSampleRate: mono.sampleRate, channels: 2),
          let loop = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: length),
          let loopData = loop.floatChannelData else { throw RenderError.invalidInput }
    try file.read(into: input)
    guard input.frameLength == length else { throw RenderError.invalidInput }

    let engine = AVAudioEngine()
    let environment = AVAudioEnvironmentNode()
    let blockSize: AVAudioFrameCount = 4096
    guard let block = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: blockSize),
          let blockData = block.floatChannelData else { throw RenderError.invalidInput }
    engine.attach(environment)
    engine.connect(environment, to: engine.mainMixerNode, format: stereo)
    environment.distanceAttenuationParameters.rolloffFactor = 0
    try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: blockSize)

    var sources: [(AVAudioPlayerNode, AVAudioPCMBuffer)] = []
    var inputPower = 0.0
    for (channel, position) in positions.enumerated() {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: length),
              let samples = buffer.floatChannelData?[0] else { throw RenderError.invalidInput }
        buffer.frameLength = length
        samples.update(from: inputData[channel], count: Int(length))
        for index in 0..<Int(length) {
            let value = Double(samples[index])
            inputPower += value * value
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: environment, format: mono)
        player.position = position
        player.renderingAlgorithm = .HRTFHQ
        sources.append((player, buffer))
    }
    try engine.start()
    defer { engine.stop() }
    for (player, buffer) in sources {
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    // Render a full pass before capturing the loop so the filters are warm at the seam.
    for pass in 0...1 {
        var offset: AVAudioFrameCount = 0
        while offset < length {
            let frames = min(length - offset, blockSize)
            guard try engine.renderOffline(frames, to: block) == .success, block.frameLength == frames else {
                throw RenderError.unsupportedRenderer
            }
            if pass == 1 {
                for channel in 0..<2 {
                    loopData[channel].advanced(by: Int(offset)).update(from: blockData[channel], count: Int(frames))
                }
            }
            offset += frames
        }
    }
    loop.frameLength = length

    var peak: Float = 0
    var outputPower = 0.0
    for channel in 0..<2 {
        for index in 0..<Int(length) {
            let sample = loopData[channel][index]
            peak = max(peak, abs(sample))
            outputPower += Double(sample) * Double(sample)
        }
    }
    guard peak > 0, outputPower.isFinite else { throw RenderError.silentOutput }
    let gain = min(0.9 / peak, Float((inputPower * 2 / Double(positions.count) / outputPower).squareRoot()))
    for channel in 0..<2 {
        for index in 0..<Int(length) {
            loopData[channel][index] *= gain
        }
    }

    let url = directory.appendingPathComponent("ambient-\(sound)-spatial.caf")
    let output = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatAppleLossless,
        AVEncoderBitDepthHintKey: 16,
        AVSampleRateKey: stereo.sampleRate,
        AVNumberOfChannelsKey: 2
    ])
    try output.write(from: loop)
    print("\(sound): \(length) frames at \(stereo.sampleRate) Hz")
}

guard CommandLine.arguments.count == 2 else {
    fatalError("Pass the directory containing the original ambient CAF files.")
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for (sound, positions) in scenes {
    try render(sound, positions: positions, in: directory)
}
