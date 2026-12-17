// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Metal
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class MusicGradientRenderTests: XCTestCase {
    func testGradientChangesPixelsAndReturnsToStill() async throws {
        let gradient = await LockScreenBackdrop.load(.init(background: .twilight))
        let still = try XCTUnwrap(gradient)
        let root = canvas(still, width: 320, height: 180)
        let renderer = try ShellOffscreenRenderer(root: root, width: 320, height: 180)
        _ = try renderer.render(paused: 0)
        let baseline = try renderer.render(paused: 0.01)
        let motion = MusicGradientMotion()
        motion.update(on: root, image: still)
        let early = try renderer.render(paused: 0.1)
        let late = try renderer.render(paused: 7)
        func delta(_ a: [UInt8], _ b: [UInt8]) -> Int {
            zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
        }
        XCTAssertGreaterThan(delta(early, baseline), 2)
        XCTAssertGreaterThan(delta(early, late), 2)
        motion.stop()
        let restored = try renderer.render(paused: 8)
        XCTAssertLessThanOrEqual(delta(restored, baseline), 1)
        if ProcessInfo.processInfo.environment["OMNIWM_BENCHMARK_MUSIC"] == "1" {
            for count in [1, 2] {
                for animated in [false, true] {
                    try measureRendering(still, count: count, animated: animated)
                }
            }
        }
    }

    private func canvas(_ still: CGImage, width: Int, height: Int) -> CALayer {
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        root.contentsGravity = .resizeAspectFill
        root.masksToBounds = true
        root.contents = still
        root.speed = 0
        return root
    }

    // Force identical redraws on one or two independent Metal targets. These are
    // rendering costs, not estimates of battery life or WindowServer idle power.
    private func measureRendering(_ still: CGImage, count: Int, animated: Bool) throws {
        var rasters: [ShellLayerRaster] = []
        let motion = (0 ..< count).map { _ in MusicGradientMotion() }
        for effect in motion {
            let root = canvas(still, width: 1920, height: 1080)
            if animated { effect.update(on: root, image: still) }
            rasters.append(try ShellLayerRaster(root: root, width: 1920, height: 1080))
        }
        // Bracket Core Animation's submissions on the same Metal queue, including scheduling gaps.
        let queues = try rasters.map { raster in
            let marker = try raster.encode(paused: 0)
            marker.commit()
            marker.waitUntilCompleted()
            return marker.commandQueue
        }
        var gpuSpan = 0.0
        func draw(_ frame: Int) throws {
            try autoreleasepool {
                let buffers = try zip(rasters, queues).map { raster, queue in
                    let start = try XCTUnwrap(queue.makeCommandBuffer())
                    start.commit()
                    let buffer = try raster.encode(paused: Double(frame) / 24)
                    buffer.commit()
                    return (start, buffer)
                }
                for (start, buffer) in buffers {
                    buffer.waitUntilCompleted()
                    XCTAssertEqual(buffer.status, .completed)
                    if start.gpuStartTime > 0, buffer.gpuEndTime > start.gpuStartTime {
                        gpuSpan += buffer.gpuEndTime - start.gpuStartTime
                    }
                }
            }
        }
        for frame in 0 ..< 12 { try draw(frame) }
        let before = try XCTUnwrap(ProcessResourceSnapshot.capture())
        gpuSpan = 0
        let frames = 120
        for frame in 12 ..< 12 + frames { try draw(frame) }
        let after = try XCTUnwrap(ProcessResourceSnapshot.capture())
        let delta = try XCTUnwrap(before.delta(to: after))
        let cpu = (delta.userSeconds + delta.systemSeconds) * 1000 / Double(frames)
        let energy = delta.energyNanojoules.map { String(Double($0) / 1e6 / Double(frames)) } ?? "unavailable"
        let gpu = gpuSpan > 0 ? String(gpuSpan * 1000 / Double(frames)) : "unavailable"
        print("Music rendering screens=\(count) animated=\(animated) cpuMs=\(cpu) gpuSpanMs=\(gpu) energymJ=\(energy)")
    }
}
