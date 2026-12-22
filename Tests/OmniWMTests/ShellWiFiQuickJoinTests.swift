// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import OmniWMScriptHost
import Synchronization
import XCTest

@MainActor
final class ShellWiFiQuickJoinTests: XCTestCase {
    func testJoinRevalidatesOnlyTheExactSSIDInCachedScanResults() {
        let target = WiFiCandidate(ssid: "MWireless", rssi: -68, security: .enterprise)
        let stronger = WiFiCandidate(ssid: "MWireless", rssi: -45, security: .enterprise)
        let other = WiFiCandidate(ssid: "eduroam", rssi: -32, security: .enterprise)
        let guest = WiFiCandidate(ssid: "Guest", rssi: -25, security: .open)
        let mismatch = WiFiCandidate(ssid: "MWireless", rssi: -80, security: .open)
        func select(_ results: [WiFiCandidate]) -> WiFiCandidate? {
            target.matchingRadio(in: results) { (Data($0.ssid.utf8), $0.security, $0.rssi) }
        }
        XCTAssertEqual(select([other, target, guest, stronger]), stronger)
        XCTAssertNil(select([guest, other]))
        XCTAssertNil(select([stronger, mismatch, target]))
        XCTAssertNil(select([WiFiCandidate(ssid: "mwireless", rssi: -35, security: .enterprise)]))
    }

    func testLinkConfirmedWhileAwaitingJoinDoesNotShowAnError() async throws {
        let (changes, changed) = boundedChanges()
        let (completion, finish) = AsyncStream<Void>.makeStream()
        let current = Mutex("eduroam")
        let target = WiFiCandidate(ssid: "MWireless", rssi: -50, security: .enterprise)
        let monitor = WiFiMonitor(
            read: { _ in
                ShellWiFi(power: true, connected: true, ssid: current.withLock { $0 }, location: "authorized")
            },
            scan: { [target] },
            join: { _ in
                for await _ in completion { break }
                return false
            }
        )
        monitor.onChange = { _ in changed.yield() }
        monitor.setQuickJoinVisible(true)
        monitor.setListening(true)
        defer { monitor.setListening(false) }
        await changes.wait { monitor.value?.quickJoin?.networks.first?.id == target.id }
        monitor.perform(.joinSuggestion(target.id))
        current.withLock { $0 = target.ssid }
        monitor.setListening(false)
        monitor.setListening(true)
        await changes.wait { monitor.value?.ssid == target.ssid }
        XCTAssertEqual(monitor.value?.quickJoin?.joining, target.id)
        finish.finish()
        await changes.wait { monitor.value?.quickJoin?.joining == nil && monitor.value?.quickJoin?.scanning == false }
        XCTAssertNil(monitor.value?.quickJoin?.failure)
    }

    func testPreferredNetworksWinAndDuplicateRadiosCollapse() {
        let home = WiFiCandidate(ssid: "Bigshot", rssi: -55, security: .personal)
        let campus = WiFiCandidate(ssid: "MWireless", rssi: -65, security: .enterprise)
        let roam = WiFiCandidate(ssid: "eduroam", rssi: -44, security: .enterprise)
        let open = WiFiCandidate(ssid: "Guest", rssi: -35, security: .open)
        let scan = [roam, open, campus, home, WiFiCandidate(ssid: "Bigshot", rssi: -78, security: .personal)]
        XCTAssertEqual(WiFiCandidate.suggestions(scan, current: nil), [home, campus, roam])
        XCTAssertEqual(WiFiCandidate.suggestions(scan, current: campus.ssid), [home, roam])
        XCTAssertEqual(WiFiCandidate.suggestions([home, open], current: home.ssid), [])
        XCTAssertEqual(WiFiCandidate.suggestions([campus, roam], current: campus.ssid), [roam])
        let other = WiFiCandidate(ssid: "bigshot3", rssi: -65, security: .personal)
        XCTAssertEqual(WiFiCandidate.suggestions([home, other, open], current: home.ssid), [])
        XCTAssertEqual(WiFiCandidate.suggestions([other, open], current: "iPhone"), [other])
    }

    func testPublicRankingRejectsImitationsWeakDevicesAndAmbiguousSecurity() {
        let scan = [
            "Café",
            "Library",
            "Corner",
            "Park",
            "DIRECT-Printer",
            "MSetup",
            "IoT network",
            "bigshot",
            "eduroam",
            "MWireless",
            "Bad\nSSID",
            " ",
            "Mixed"
        ]
        .map { WiFiCandidate(ssid: $0, rssi: -52, security: .open) } + [
            WiFiCandidate(ssid: "Mixed", rssi: -60, security: .personal),
            WiFiCandidate(ssid: "Public", rssi: -85, security: .open),
            WiFiCandidate(ssid: "Regular", rssi: -65, security: .open, saved: true)
        ]
        XCTAssertEqual(WiFiCandidate.suggestions(scan, current: nil).map(\.ssid), ["Regular", "Café", "Library"])
        XCTAssertEqual(WiFiCandidate.suggestions(Array(scan.dropFirst(4)), current: "Regular"), [])
    }

    func testOnlyCurrentScanIDsCanJoinAndClosingClearsResults() async throws {
        let (changes, changed) = boundedChanges()
        let monitor = WiFiMonitor(
            read: { _ in ShellWiFi(power: true, location: "authorized") },
            scan: { [WiFiCandidate(ssid: "eduroam", rssi: -55, security: .enterprise)] },
            join: { _ in false }
        )
        monitor.onChange = { _ in changed.yield() }
        monitor.setListening(true)
        defer { monitor.setListening(false) }
        await changes.wait { monitor.value != nil }
        XCTAssertNil(monitor.value?.quickJoin)
        monitor.setQuickJoinVisible(true)
        await changes.wait { monitor.value?.quickJoin?.networks.count == 1 }
        let old = try XCTUnwrap(monitor.value?.quickJoin?.networks.first?.id)
        monitor.perform(.scan)
        XCTAssertTrue(monitor.value?.quickJoin?.scanning == true)
        await changes.wait { monitor.value?.quickJoin?.networks.count == 1 }
        let id = try XCTUnwrap(monitor.value?.quickJoin?.networks.first?.id)
        XCTAssertNotEqual(id, old)
        monitor.perform(.joinSuggestion(old))
        XCTAssertNil(monitor.value?.quickJoin?.joining)
        monitor.perform(.joinSuggestion(id))
        XCTAssertEqual(monitor.value?.quickJoin?.joining, id)
        monitor.perform(.scan)
        XCTAssertFalse(monitor.value?.quickJoin?.scanning == true)
        await changes.wait { monitor.value?.quickJoin?.failure == "join" }
        monitor.setQuickJoinVisible(false)
        XCTAssertNil(monitor.value?.quickJoin)
        monitor.perform(.joinSuggestion(id))
        XCTAssertNil(monitor.value?.quickJoin)
    }

    func testPowerAndPermissionAreRequired() async {
        for link in [ShellWiFi(power: true, location: "denied"), ShellWiFi(location: "authorized")] {
            let (changes, changed) = boundedChanges()
            let monitor = WiFiMonitor(read: { _ in link }, scan: {
                XCTFail("Unexpected scan")
                return nil
            })
            monitor.onChange = { _ in changed.yield() }
            monitor.setQuickJoinVisible(true)
            monitor.setListening(true)
            await changes.wait { monitor.value != nil }
            monitor.perform(.scan)
            XCTAssertNil(monitor.value?.quickJoin)
            monitor.setListening(false)
        }
    }

    func testScanRetryAndSuccessfulJoinUpdateTheCurrentNetwork() async throws {
        let (changes, changed) = boundedChanges()
        let current = Mutex<String?>(nil)
        let firstScan = Mutex(true)
        let monitor = WiFiMonitor(
            read: { _ in
                let name = current.withLock { $0 }
                return ShellWiFi(power: true, connected: name != nil, ssid: name, location: "authorized")
            },
            scan: {
                let shouldFail = firstScan.withLock { first in
                    defer { first = false }
                    return first
                }
                if shouldFail { return nil }
                return [WiFiCandidate(ssid: "bigshot3", rssi: -48, security: .personal)]
            },
            join: { network in
                current.withLock { $0 = network.ssid }
                return true
            }
        )
        monitor.onChange = { _ in changed.yield() }
        monitor.setQuickJoinVisible(true)
        monitor.setListening(true)
        defer { monitor.setListening(false) }
        await changes.wait { monitor.value?.quickJoin?.failure == "scan" }
        monitor.perform(.scan)
        await changes.wait { monitor.value?.quickJoin?.networks.count == 1 }
        let id = try XCTUnwrap(monitor.value?.quickJoin?.networks.first?.id)
        monitor.perform(.joinSuggestion(id))
        await changes.wait {
            monitor.value?.ssid == "bigshot3" && monitor.value?.quickJoin?.scanning == false
        }
        XCTAssertEqual(monitor.value?.quickJoin?.networks, [])
        XCTAssertNil(monitor.value?.quickJoin?.failure)
        XCTAssertNil(monitor.value?.quickJoin?.joining)
    }

    func testOpenNetworkRequiresConfirmationAndNeverUsesSSIDInCommand() throws {
        let widget = try ShellRenderedWidget("battery-wifi")
        let guest = WiFiCandidate(ssid: "Café & Guest", rssi: -62, security: .open)
        let command = "wifi join \(guest.id.uuidString)"
        widget.set("wifi") {
            ShellWiFi(power: true, location: "authorized", quickJoin: WiFiQuickJoin(networks: [guest])).write(into: &$0)
        }
        widget.render(ShellBarData())
        let initial = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Nearby"))
        XCTAssertFalse(initial.contains { widget.text.string($0.content.action) == command })
        let button = try XCTUnwrap(initial.first { widget.text.string($0.content.help) == guest.ssid })
        XCTAssertTrue(widget.invoke(button.content.action, view: OMNI_VIEW_POPOUT).isEmpty)
        let confirmed = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Join Network"))
        XCTAssertTrue(confirmed.contains { widget.text.string($0.content.action) == command })
        XCTAssertEqual(ShellAction(command), .wifi(.joinSuggestion(guest.id)))
        XCTAssertNil(ShellAction("wifi join \(guest.ssid)"))
        XCTAssertNil(ShellAction(command + " extra"))
        widget.layoutPopout()
    }

    func testKnownNetworksAndExpandableDetails() throws {
        let widget = try ShellRenderedWidget("battery-wifi")
        let um = WiFiCandidate(ssid: "MWireless", rssi: -45, security: .enterprise)
        widget.set("battery") { $0.number(76) }
        widget.set("power") { ShellPower(source: "battery", mode: .automatic).write(into: &$0) }
        widget.set("wifi") {
            ShellWiFi(
                power: true, connected: true, ssid: "eduroam", rssi: -65, security: "WPA2 Enterprise",
                location: "authorized", quickJoin: WiFiQuickJoin(networks: [um])
            ).write(into: &$0)
        }
        widget.render(ShellBarData())
        let nodes = widget.renderPopout()
        let actions = nodes.map { widget.text.string($0.content.action) }
        XCTAssertTrue(actions.contains("wifi scan"))
        XCTAssertTrue(actions.contains("wifi join \(um.id.uuidString)"))
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Quick Join"))
        XCTAssertFalse(actions.contains("battery mode low"))
        XCTAssertFalse(widget.strings(OMNI_VIEW_POPOUT).contains("WPA2 Enterprise"))
        let toggle = try XCTUnwrap(nodes.first { $0.content.action & OMNI_ACTION_HANDLER != 0 })
        widget.invoke(toggle.content.action, view: OMNI_VIEW_POPOUT)
        let expanded = widget.renderPopout()
        XCTAssertTrue(expanded.contains { widget.text.string($0.content.action) == "battery mode low" })
        let details = try XCTUnwrap(expanded.last { $0.content.action & OMNI_ACTION_HANDLER != 0 })
        widget.invoke(details.content.action, view: OMNI_VIEW_POPOUT)
        widget.layoutPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("WPA2 Enterprise"))
    }
}
