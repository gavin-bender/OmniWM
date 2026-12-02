// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class ShellHomelabStatsTests: XCTestCase {
    func testBadgeRequiresSustainedCPULoadAndResetsOnMissingSamples() {
        var load = ShellHomelabCPULoad()
        let start = ContinuousClock.now
        XCTAssertNil(load.update(0.95, at: start))
        XCTAssertNil(load.update(0.94, at: start + .seconds(119)))
        XCTAssertEqual(load.update(0.90, at: start + .seconds(120)), 120)
        XCTAssertEqual(load.update(0.94, at: start + .seconds(181)), 180)
        XCTAssertNil(load.update(nil, at: start + .seconds(182)))
        XCTAssertNil(load.update(0.94, at: start + .seconds(210)))
        XCTAssertNil(load.update(0.89, at: start + .seconds(329)))
        XCTAssertNil(load.update(0.94, at: start + .seconds(330)))
    }

    func testParsesMacOSStatsAndOptionalTemperatures() throws {
        let output = Data("""
        SSH login banner
        omniwm-stats 25.00 4294967296 17179869184 84 2
        {"temp":{"cpu_temp_avg":58.4,"gpu_temp_avg":null},"gpu_active_ratio":0.12}
        """.utf8)

        let stats = try XCTUnwrap(ShellHomelabSampler.parse(output))
        XCTAssertEqual(stats.status, .available)
        XCTAssertEqual(stats.cpu, 0.25)
        XCTAssertEqual(stats.memory, 0.25)
        XCTAssertEqual(stats.disk, 0.84)
        XCTAssertEqual(stats.thermalPressure, "serious")
        XCTAssertEqual(stats.cpuTemperature, 58.4)
        XCTAssertEqual(stats.gpu, 0.12)
        XCTAssertNil(stats.gpuTemperature)
    }

    func testMissingAndMalformedReadings() throws {
        let output = Data("omniwm-stats 0 0 - - -\n{invalid}".utf8)
        let stats = try XCTUnwrap(ShellHomelabSampler.parse(output))
        XCTAssertEqual(stats.cpu, 0)
        XCTAssertNil(stats.memory)
        XCTAssertNil(stats.disk)
        XCTAssertNil(stats.thermalPressure)
        XCTAssertNil(stats.cpuTemperature)
        XCTAssertNil(ShellHomelabSampler.parse(Data("omniwm-stats nan 0 - - -".utf8)))
        XCTAssertNil(ShellHomelabSampler.parse(Data("unexpected stdout".utf8)))
    }

    func testOnlyAcceptsSSHHostnamesAndAliases() {
        for host in ["homelab", "homelab.local", "apple_silicon", "192.168.0.2"] {
            XCTAssertTrue(ShellHomelabSampler.validHost(host), host)
        }
        for host in ["", "-oProxyCommand", "me@homelab", "homelab.local\nother", "host; command"] {
            XCTAssertFalse(ShellHomelabSampler.validHost(host), host)
        }
    }
}
