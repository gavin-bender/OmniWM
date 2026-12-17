// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreWLAN
import Foundation

struct WiFiCandidate: Equatable, Sendable, ShellValueWritable {
    enum Security: Sendable {
        case personal, enterprise, open, other
    }

    let id = UUID()
    let ssid: String
    let rssi: Int
    let security: Security
    var saved = false

    private static let preferred: [String: (priority: Int, security: Security)] = [
        "bigshot": (0, .personal), "bigshot3": (0, .personal),
        "mwireless": (1, .enterprise), "eduroam": (2, .enterprise)
    ]

    private var priority: Int? {
        guard let match = Self.preferred[ssid.lowercased()], match.security == security else { return nil }
        return match.priority
    }

    private var publicPriority: Int? {
        guard security == .open, rssi >= -70, rssi < 0 else { return nil }
        let name = ssid.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let excluded = ["printer", "direct-", "setup", "chromecast", "roku", "smarttv", "iot"]
        guard !excluded.contains(where: name.contains), !Self.preferred.keys.contains(where: name.contains) else {
            return nil
        }
        if saved { return 0 }
        let venues = ["guest", "public", "free", "cafe", "coffee", "library", "airport", "hotel", "lobby", "wifi"]
        return venues.contains(where: name.contains) ? 1 : 2
    }

    static func suggestions(_ scan: [Self], current: String?) -> [Self] {
        // The two home SSIDs share a single destination. Stay quiet once either is connected.
        let currentPreference = current.flatMap { Self.preferred[$0.lowercased()] }
        if currentPreference?.security == .personal { return [] }
        // SSIDs are byte identifiers. Keep the strongest radio and reject ambiguous security.
        let groups = Dictionary(grouping: scan) { Data($0.ssid.utf8) }
        let unique = groups.values.compactMap { group -> Self? in
            guard let best = group.max(by: { $0.rssi < $1.rssi }),
                  group.allSatisfy({ $0.security == best.security }),
                  best.ssid != current, !best.ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  best.ssid.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return best
        }
        let hasPreferred = unique.contains { $0.priority != nil }
        if !hasPreferred, currentPreference != nil { return [] }
        let ranked = unique.compactMap { network -> (network: Self, rank: Int)? in
            guard let rank = hasPreferred ? network.priority : network.publicPriority else { return nil }
            return (network, rank)
        }
        return ranked.sorted {
            ($0.rank, -$0.network.rssi, $0.network.ssid) < ($1.rank, -$1.network.rssi, $1.network.ssid)
        }.prefix(3).map(\.network)
    }

    // A throttled, SSID-specific scan can return the entire previous scan on macOS.
    // Ignore unrelated radios, but reject a security mismatch on any radio with this SSID.
    func matchingRadio<Radio>(
        in results: some Sequence<Radio>,
        describe: (Radio) -> (ssid: Data?, security: Security, rssi: Int)
    ) -> Radio? {
        let target = Data(ssid.utf8)
        var best: Radio?
        var strongest = Int.min
        for radio in results {
            let info = describe(radio)
            guard info.ssid == target else { continue }
            guard info.security == security else { return nil }
            if info.rssi > strongest {
                best = radio
                strongest = info.rssi
            }
        }
        return best
    }

    func write(into writer: inout ShellValueWriter) {
        writer.map(4)
        writer.key("id")
        writer.string(id.uuidString)
        writer.key("ssid")
        writer.string(ssid)
        writer.key("rssi")
        writer.number(Double(rssi))
        writer.key("open")
        writer.bool(security == .open)
    }
}

struct WiFiQuickJoin: Equatable, Sendable, ShellValueWritable {
    var networks: [WiFiCandidate] = []
    var scanning = false
    var joining: UUID?
    var failure: String?

    func write(into writer: inout ShellValueWriter) {
        writer.map(4)
        writer.key("networks")
        writer.array(networks.count)
        for network in networks { network.write(into: &writer) }
        writer.key("scanning")
        writer.bool(scanning)
        writer.key("joining")
        joining.map { writer.string($0.uuidString) } ?? writer.null()
        writer.key("failure")
        failure.map { writer.string($0) } ?? writer.null()
    }
}

enum WiFiRadio {
    // CoreWLAN blocks during scans and association. Keep link monitoring responsive meanwhile.
    private static let queue = DispatchQueue(label: "com.barut.OmniWM.shell.wifi.join", qos: .userInitiated)

    private static func security(_ network: CWNetwork) -> WiFiCandidate.Security {
        if network.supportsSecurity(.wpa3Enterprise) || network.supportsSecurity(.wpa2Enterprise)
            || network.supportsSecurity(.wpaEnterpriseMixed)
        {
            return .enterprise
        }
        if network.supportsSecurity(.wpa3Personal) || network.supportsSecurity(.wpa2Personal)
            || network.supportsSecurity(.wpa3Transition) || network.supportsSecurity(.wpaPersonalMixed)
        {
            return .personal
        }
        return network.supportsSecurity(.none) ? .open : .other
    }

    static func scan() async -> [WiFiCandidate]? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let interface = CWWiFiClient.shared().interface(), interface.powerOn(),
                      let results = try? interface.scanForNetworks(withName: nil)
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let profiles = interface.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []
                let saved = Set(profiles.compactMap(\.ssidData))
                let secured = Set(profiles.filter { $0.security != .none }.compactMap(\.ssidData))
                let networks = results.compactMap { network -> WiFiCandidate? in
                    guard let data = network.ssidData,
                          let ssid = String(data: data, encoding: .utf8) else { return nil }
                    let kind = security(network)
                    // An open radio with the name of a saved secure network is not a public suggestion.
                    guard kind != .open || !secured.contains(data) else { return nil }
                    return WiFiCandidate(
                        ssid: ssid, rssi: network.rssiValue, security: kind, saved: saved.contains(data)
                    )
                }
                continuation.resume(returning: networks)
            }
        }
    }

    static func join(_ candidate: WiFiCandidate) async -> Bool {
        let ssid = Data(candidate.ssid.utf8)
        // Revalidate against the radio, never interpret a widget-supplied string as an SSID.
        let device: String? = await withCheckedContinuation { continuation in
            queue.async {
                guard let interface = CWWiFiClient.shared().interface(), interface.powerOn(),
                      let results = try? interface.scanForNetworks(withSSID: ssid),
                      let network = candidate.matchingRadio(in: results, describe: {
                          ($0.ssidData, security($0), $0.rssiValue)
                      })
                else {
                    Log.shell.error("Wi-Fi Quick Join could not revalidate the selected network")
                    continuation.resume(returning: nil)
                    return
                }
                if candidate.security == .open {
                    do {
                        try interface.associate(to: network, password: nil)
                    } catch {
                        Log.shell.error("Wi-Fi Quick Join association failed (code \((error as NSError).code))")
                        continuation.resume(returning: nil)
                        return
                    }
                }
                continuation.resume(returning: interface.interfaceName)
            }
        }
        guard let device else { return false }
        if candidate.security != .open {
            // Let macOS use existing credentials and enterprise profiles. No password lookup or shell.
            // networksetup performs its own scan, which can take over 15s before authentication starts.
            let output = await BoundedProcessOutput.run(
                executableURL: URL(fileURLWithPath: "/usr/sbin/networksetup"),
                arguments: ["-setairportnetwork", device, candidate.ssid],
                timeout: .seconds(45)
            )
            if output == nil { Log.shell.error("Wi-Fi Quick Join command failed or timed out") }
        }
        // networksetup can exit successfully even when association failed.
        for _ in 0 ..< 30 {
            if CWWiFiClient.shared().interface(withName: device)?.ssidData() == ssid { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        Log.shell.error("Wi-Fi Quick Join could not confirm the requested network on the interface")
        return false
    }
}
