// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ShellHomelabStats: Equatable, Sendable, ShellValueWritable {
    enum Status: String, Sendable {
        case connecting, available, unavailable
    }

    var status: Status
    var cpu: Double?
    var memory: Double?
    var disk: Double?
    var thermalPressure: String?
    var gpu: Double?
    var cpuTemperature: Double?
    var gpuTemperature: Double?
    var sustainedCPUSeconds: Double?

    func write(into writer: inout ShellValueWriter) {
        writer.map(9)
        writer.key("status")
        writer.string(status.rawValue)
        writer.key("thermalPressure")
        thermalPressure.map { writer.string($0) } ?? writer.null()
        for (key, value) in [
            ("cpu", cpu), ("memory", memory), ("disk", disk), ("gpu", gpu),
            ("cpuTemperature", cpuTemperature), ("gpuTemperature", gpuTemperature),
            ("sustainedCPUSeconds", sustainedCPUSeconds)
        ] {
            writer.key(key)
            value.map { writer.number($0) } ?? writer.null()
        }
    }
}

struct ShellHomelabCPULoad {
    private static let threshold = 0.90
    private static let minimumDuration = Duration.seconds(120)
    private var startedAt: ContinuousClock.Instant?

    mutating func update(_ cpu: Double?, at now: ContinuousClock.Instant) -> Double? {
        guard let cpu, cpu >= Self.threshold else {
            startedAt = nil
            return nil
        }
        guard let startedAt else {
            startedAt = now
            return nil
        }
        let elapsed = now - startedAt
        guard elapsed >= Self.minimumDuration else { return nil }
        return Double(elapsed.components.seconds / 60 * 60)
    }
}

enum ShellHomelabSampler {
    static func validHost(_ host: String) -> Bool {
        guard let first = host.utf8.first, isHostLetterOrDigit(first), host.utf8.count <= 253 else { return false }
        return host.utf8.allSatisfy { isHostLetterOrDigit($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    private static func isHostLetterOrDigit(_ byte: UInt8) -> Bool {
        (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
    }

    static func sample(host: String) async -> ShellHomelabStats {
        guard validHost(host) else { return .init(status: .unavailable) }
        let command = "/bin/sh -c '" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let output = await BoundedProcessOutput.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            arguments: [
                "-nT", "-o", "BatchMode=yes", "-o", "ConnectTimeout=4",
                "-o", "StrictHostKeyChecking=yes", "-o", "ClearAllForwardings=yes",
                "-o", "ForwardAgent=no", "--", host, command
            ],
            timeout: .seconds(8)
        )
        return output.flatMap(parse) ?? .init(status: .unavailable)
    }

    // The first top sample has no interval delta. Read the second sample for CPU use.
    private static let script = #"""
    [ "$(/usr/bin/uname -s)" = Darwin ] || exit 1
    export LC_ALL=C
    export PATH="/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:$PATH"
    set -- $(/usr/bin/top -l 2 -s 1 -n 0 | /usr/bin/awk '
        /^CPU usage:/ && $7 ~ /^[0-9]+([.][0-9]+)?%$/ { cpu = 100 - $7; seenCPU = 1 }
        /^PhysMem:/ {
            unit = substr($2, length($2), 1)
            exponent = index("BKMGT", unit) - 1
            if (exponent >= 0) memory = $2 * 1024 ^ exponent
        }
        END { if (seenCPU) printf "%.2f %.0f", cpu, memory }
    ')
    [ "$#" = 2 ] || exit 1
    total=$(/usr/sbin/sysctl -n hw.memsize)
    disk=$(/bin/df -Pk /System/Volumes/Data 2>/dev/null | /usr/bin/awk 'NR == 2 { print $5 + 0 }')
    pressure=$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSProcessInfo.processInfo.thermalState' 2>/dev/null)
    printf 'omniwm-stats %s %s %s %s %s\n' "$1" "$2" "${total:--}" "${disk:--}" "${pressure:--}"
    if command -v macmon >/dev/null 2>&1; then
        macmon pipe -s 1 -i 500 || :
    fi
    """#

    static func parse(_ output: Data) -> ShellHomelabStats? {
        let lines = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let index = lines.firstIndex(where: { $0.hasPrefix("omniwm-stats ") }) else { return nil }
        let fields = lines[index].split(separator: " ")
        guard fields.count == 6, let cpu = Double(fields[1]), (0 ... 100.01).contains(cpu) else { return nil }
        var result = ShellHomelabStats(status: .available, cpu: min(cpu / 100, 1))
        if let used = Double(fields[2]), let total = Double(fields[3]), total.isFinite,
           used > 0, total > 0, used <= total
        {
            result.memory = used / total
        }
        if let disk = Double(fields[4]), (0 ... 100).contains(disk) {
            result.disk = disk / 100
        }
        let pressure = ["nominal", "fair", "serious", "critical"]
        if let level = Int(fields[5]), pressure.indices.contains(level) {
            result.thermalPressure = pressure[level]
        }
        if let json = lines.dropFirst(index + 1).first(where: { $0.hasPrefix("{") }),
           let metrics = try? JSONDecoder().decode(MacmonMetrics.self, from: Data(json.utf8))
        {
            result.cpuTemperature = temperature(metrics.temp?.cpu_temp_avg)
            result.gpuTemperature = temperature(metrics.temp?.gpu_temp_avg)
            if let gpu = metrics.gpu_active_ratio, (0 ... 1).contains(gpu) {
                result.gpu = gpu
            }
        }
        return result
    }

    private static func temperature(_ value: Double?) -> Double? {
        value.flatMap { (1 ... 150).contains($0) ? $0 : nil }
    }

    private struct MacmonMetrics: Decodable {
        struct Temperatures: Decodable {
            let cpu_temp_avg: Double?
            let gpu_temp_avg: Double?
        }

        let temp: Temperatures?
        let gpu_active_ratio: Double?
    }
}
