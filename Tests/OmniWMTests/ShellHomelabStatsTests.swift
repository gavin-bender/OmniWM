// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

final class ShellHomelabStatsTests: XCTestCase {
    func testBadgeShowsOnFirstHighSampleAndClearsOnSecondLowSample() {
        var load = ShellHomelabCPULoad()
        XCTAssertFalse(load.update(0.89))
        XCTAssertTrue(load.update(0.90))
        XCTAssertTrue(load.update(0.79))
        XCTAssertFalse(load.update(0.79))
        XCTAssertFalse(load.update(0.85))
        XCTAssertTrue(load.update(0.96))
    }

    func testBadgeNeedsConsecutiveLowSamplesToClear() {
        var load = ShellHomelabCPULoad()
        XCTAssertTrue(load.update(0.95))
        XCTAssertTrue(load.update(0.79))
        XCTAssertTrue(load.update(0.80))
        XCTAssertTrue(load.update(0.79))
        XCTAssertTrue(load.update(nil))
        XCTAssertTrue(load.update(0.79))
        XCTAssertFalse(load.update(0.79))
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
