// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreLocation
import CoreWLAN

enum ShellWiFiCommand: Equatable, Sendable {
    case authorize
    case scan
    case join(String)
    case joinSuggestion(UUID)
    case signIn

    init?(words: [String]) {
        switch words {
        case ["authorize"]: self = .authorize
        case ["scan"]: self = .scan
        case ["sign-in"]: self = .signIn
        default:
            guard words.count == 2, words[0] == "join" else { return nil }
            if let id = UUID(uuidString: words[1]) {
                self = .joinSuggestion(id)
            } else if ShellWiFiNetwork.ssidData(id: words[1]) != nil {
                self = .join(words[1])
            } else {
                return nil
            }
        }
    }
}

struct ShellWiFi: Equatable, Sendable, ShellValueWritable {
    var power = false
    var connected = false
    var ssid: String?
    var rssi: Int?
    var band: String?
    var channel: Int?
    var security: String?
    var location = "notDetermined"
    var quickJoin: WiFiQuickJoin?

    func write(into writer: inout ShellValueWriter) {
        writer.map(quickJoin == nil ? 8 : 9)
        writer.key("power")
        writer.bool(power)
        writer.key("connected")
        writer.bool(connected)
        writer.key("ssid")
        ssid.map { writer.string($0) } ?? writer.null()
        writer.key("rssi")
        rssi.map { writer.number(Double($0)) } ?? writer.null()
        writer.key("band")
        band.map { writer.string($0) } ?? writer.null()
        writer.key("channel")
        channel.map { writer.number(Double($0)) } ?? writer.null()
        writer.key("security")
        security.map { writer.string($0) } ?? writer.null()
        writer.key("location")
        writer.string(location)
        if let quickJoin {
            writer.key("quickJoin")
            quickJoin.write(into: &writer)
        }
    }

    static func band(_ band: CWChannelBand) -> String? {
        switch band {
        case .band2GHz: "2.4 GHz"
        case .band5GHz: "5 GHz"
        case .band6GHz: "6 GHz"
        default: nil
        }
    }

    static func security(_ security: CWSecurity) -> String? {
        switch security {
        case .none: "Open"
        case .WEP,
             .dynamicWEP: "WEP"
        case .wpaPersonal: "WPA Personal"
        case .wpaPersonalMixed: "WPA/WPA2 Personal"
        case .wpa2Personal: "WPA2 Personal"
        case .personal: "Personal"
        case .wpaEnterprise: "WPA Enterprise"
        case .wpaEnterpriseMixed: "WPA/WPA2 Enterprise"
        case .wpa2Enterprise: "WPA2 Enterprise"
        case .enterprise: "Enterprise"
        case .wpa3Personal: "WPA3 Personal"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .wpa3Transition: "WPA2/WPA3 Personal"
        case .OWE: "Enhanced Open"
        case .oweTransition: "Enhanced Open Transition"
        default: nil
        }
    }

    static func location(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .authorizedAlways,
             .authorizedWhenInUse: "authorized"
        case .denied: "denied"
        case .restricted: "restricted"
        default: "notDetermined"
        }
    }
}

private final class WiFiEvents: NSObject, CWEventDelegate, Sendable {
    private let changed: @Sendable () -> Void

    init(_ changed: @escaping @Sendable () -> Void) {
        self.changed = changed
    }

    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        changed()
    }

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        changed()
    }

    func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        changed()
    }

    func linkQualityDidChangeForWiFiInterface(withName interfaceName: String, rssi: Int, transmitRate: Double) {
        changed()
    }
}

@MainActor
final class WiFiMonitor: NSObject, ShellDeviceSource, CLLocationManagerDelegate {
    private static let reader = DispatchQueue(label: "com.barut.OmniWM.shell.wifi", qos: .utility)
    private static let events: [CWEventType] = [.powerDidChange, .ssidDidChange, .linkDidChange, .linkQualityDidChange]

    private(set) var value: ShellWiFi?
    var onChange: ((ShellWiFi?) -> Void)?
    private var client: CWWiFiClient?
    private var delegate: WiFiEvents?
    private var generation = 0
    private lazy var location = CLLocationManager()
    private let read: @Sendable (String) -> ShellWiFi?
    private let scan: @Sendable () async -> [WiFiCandidate]?
    private let join: @Sendable (WiFiCandidate) async -> Bool
    private var panelVisible = false
    private var scanTask: Task<Void, Never>?
    private var joining: UUID?

    init(
        read: @escaping @Sendable (String) -> ShellWiFi? = WiFiMonitor.readInterface,
        scan: @escaping @Sendable () async -> [WiFiCandidate]? = WiFiRadio.scan,
        join: @escaping @Sendable (WiFiCandidate) async -> Bool = WiFiRadio.join
    ) {
        self.read = read
        self.scan = scan
        self.join = join
    }

    var isListening: Bool {
        client != nil
    }

    func setListening(_ listening: Bool) {
        guard listening != isListening else { return }
        generation += 1
        guard listening else {
            do {
                try client?.stopMonitoringAllEvents()
            } catch {
                Log.shell.error("Wi-Fi monitoring did not stop: \(error.localizedDescription)")
            }
            client?.delegate = nil
            client = nil
            delegate = nil
            location.delegate = nil
            scanTask?.cancel()
            scanTask = nil
            value = nil
            return
        }
        let client = CWWiFiClient()
        let delegate = WiFiEvents { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        client.delegate = delegate
        for event in Self.events {
            do {
                try client.startMonitoringEvent(with: event)
            } catch {
                Log.shell.error("Wi-Fi event \(event.rawValue) is not monitored: \(error.localizedDescription)")
            }
        }
        self.client = client
        self.delegate = delegate
        location.delegate = self
        refresh()
    }

    func perform(_ command: ShellWiFiCommand) {
        switch command {
        case .join:
            break
        case .scan:
            startScan()
        case let .joinSuggestion(id):
            guard joining == nil, let candidate = value?.quickJoin?.networks.first(where: { $0.id == id }),
                  candidate.ssid != value?.ssid else { return }
            joining = id
            value?.quickJoin?.joining = id
            value?.quickJoin?.failure = nil
            onChange?(value)
            Task { [weak self, join] in
                let confirmed = await join(candidate)
                guard let self else { return }
                let connected = value?.connected == true && value?.ssid?.utf8.elementsEqual(candidate.ssid.utf8) == true
                let success = confirmed || connected
                joining = nil
                if var panel = value?.quickJoin {
                    panel.joining = nil
                    if success {
                        panel.networks.removeAll { $0.id == id }
                    } else {
                        panel.failure = "join"
                    }
                    value?.quickJoin = panel
                    // A link event may already have cleared the list during association.
                    if connected { startScan() }
                    else { onChange?(value) }
                }
                if isListening { refresh() }
            }
        case .signIn:
            guard value?.quickJoin != nil, value?.security == "Open",
                  let url = URL(string: "http://captive.apple.com/hotspot-detect.html") else { return }
            NSWorkspace.shared.open(url)
        case .authorize:
            authorize()
        }
    }

    func authorize() {
        if location.authorizationStatus == .notDetermined {
            location.requestWhenInUseAuthorization()
        } else if let url = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices"
        ) {
            NSWorkspace.shared.open(url)
        }
    }

    func setQuickJoinVisible(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        updateQuickJoin()
    }

    private func updateQuickJoin() {
        scanTask?.cancel()
        scanTask = nil
        let enabled = panelVisible && value?.power == true && value?.location == "authorized"
        let failedJoin = value?.quickJoin?.failure == "join" && value?.connected == false
        value?.quickJoin = enabled ? WiFiQuickJoin(joining: joining) : nil
        if enabled, joining == nil {
            startScan(keepJoinFailure: failedJoin)
        } else {
            onChange?(value)
        }
    }

    private func startScan(keepJoinFailure: Bool = false) {
        guard scanTask == nil, joining == nil, value?.quickJoin != nil else { return }
        let failure = keepJoinFailure ? "join" : nil
        value?.quickJoin = WiFiQuickJoin(scanning: true, failure: failure)
        onChange?(value)
        scanTask = Task { [weak self, scan] in
            guard !Task.isCancelled else { return }
            let results = await scan()
            guard !Task.isCancelled, let self else { return }
            scanTask = nil
            let networks = WiFiCandidate.suggestions(results ?? [], current: value?.ssid)
            value?.quickJoin = WiFiQuickJoin(
                networks: networks,
                failure: results == nil ? "scan" : failure
            )
            onChange?(value)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            refresh()
        }
    }

    private func refresh() {
        guard isListening else { return }
        let generation = generation
        let location = ShellWiFi.location(location.authorizationStatus)
        let read = read
        Self.reader.async { [weak self] in
            let wifi = read(location)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.publish(wifi, generation: generation)
                }
            }
        }
    }

    private func publish(_ wifi: ShellWiFi?, generation: Int) {
        guard generation == self.generation, isListening else { return }
        var next = wifi
        next?.quickJoin = value?.quickJoin
        guard next != value else { return }
        let changed = next?.power != value?.power || next?.location != value?.location
            || next?.ssid != value?.ssid || next?.connected != value?.connected
        value = next
        if panelVisible, changed { updateQuickJoin() }
        else { onChange?(value) }
    }

    private nonisolated static func readInterface(location: String) -> ShellWiFi? {
        guard let interface = CWWiFiClient.shared().interface() else { return nil }
        var wifi = ShellWiFi(power: interface.powerOn(), location: location)
        let rssi = interface.rssiValue()
        guard wifi.power, rssi != 0 || interface.interfaceMode() == .station else { return wifi }
        let channel = interface.wlanChannel()
        wifi.connected = true
        wifi.ssid = interface.ssid()
        wifi.rssi = rssi == 0 ? nil : rssi
        wifi.band = channel.flatMap { ShellWiFi.band($0.channelBand) }
        wifi.channel = channel?.channelNumber
        wifi.security = ShellWiFi.security(interface.security())
        return wifi
    }
}
