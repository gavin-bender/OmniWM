// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ImageIO
@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import UniformTypeIdentifiers
import XCTest

@MainActor
final class ShellBundledWidgetTests: XCTestCase {
    private nonisolated static let styleShell = FileManager.default.temporaryDirectory
        .appendingPathComponent("ShellBundledWidgetTests-\(UUID().uuidString)", isDirectory: true)

    override class func setUp() {
        super.setUp()
        XCTAssertEqual(try ShellStyleFixture.prepare(into: styleShell), [])
    }

    override class func tearDown() {
        XCTAssertNoThrow(try FileManager.default.removeItem(at: styleShell))
        super.tearDown()
    }

    private static let names = [
        "clock", "battery", "volume", "weather", "stats", "workspaces", "scratchpads", "omniwm", "system-stats",
        "hidden-bar", "media", "calendar", "launcher", "active-window", "input-source", "wifi", "wifi-networks",
        "bluetooth", "battery-wifi", "battery-details", "world-clock", "privacy", "control-center"
    ]

    private static let essentials = [
        "clock", "date", "seconds", "cpu", "memory", "charging", "bar", "workspace", "app", "bundle", "title"
    ]

    func value(_ write: (inout ShellValueWriter) -> Void) -> [UInt8] {
        var writer = ShellValueWriter()
        write(&writer)
        return writer.bytes
    }

    func fullData(
        island: WorkspaceBarIslandSlice = .all,
        vertical: Bool = false,
        capsule: Bool = false,
        configureBar: (inout ShellBarData) -> Void = { _ in }
    ) throws -> [(String, [UInt8])] {
        let weather = ShellWeather(
            temp: 21.4, feels: 20, high: 24, low: 13, rain: 30, wind: 9.5, humidity: 64, sunrise: 1_791_370_800,
            sunset: 1_791_411_000, code: 61, day: true, unit: "°C",
            place: "Toronto", stale: true,
            hours: (0 ..< 24).map { ShellWeatherHour(
                time: Double($0),
                label: "\($0)",
                temp: 20,
                code: 3,
                day: true,
                rain: 10
            ) },
            days: (0 ..< 7).map { ShellWeatherDay(
                time: Double($0),
                label: "D\($0)",
                high: 25,
                low: 12,
                code: 61,
                rain: nil
            ) }
        )
        let window = ShellBarWindow(id: "ow_a", title: "A", focused: true, hidden: false)
        let item = { (id: String, count: Int, hidden: Int, floating: Bool) in
            ShellBarItem(
                id: id, bundle: "com.apple.finder", name: "Finder", focused: id == "ow_a", count: count,
                hidden: hidden, badge: "3", floating: floating, windows: Array(repeating: window, count: count)
            )
        }
        var bar = ShellBarData(island: island, badges: "text")
        bar.style.statsButton = true
        bar.style.vertical = vertical
        bar.style.position = vertical ? "left" : "belowMenuBar"
        bar.style.transparent = capsule
        bar.workspaces = [
            ShellBarWorkspace(
                id: "1",
                name: "1",
                focused: true,
                windows: [item("ow_a", 1, 0, false), item("ow_b", 2, 2, true)]
            ),
            ShellBarWorkspace(id: "web", name: "Web", focused: false, windows: [item("ow_c", 3, 1, false)])
        ]
        bar.scratchpads = [
            ShellBarScratchpad(
                id: 1,
                name: "Notes",
                focused: true,
                revealed: true,
                visible: true,
                windows: (0 ..< 5).map { item("ow_s\($0)", 1, 0, false) }
            ),
            ShellBarScratchpad(
                id: 2,
                name: "Mail",
                focused: false,
                revealed: false,
                visible: false,
                windows: [item("ow_m", 1, 0, false)],
                compact: true
            )
        ]
        bar.drag = ShellBarDrag(
            sources: ["ow_a"],
            workspaces: ["web"],
            icons: ["ow_c"],
            gaps: [ShellBarDrag.Gap(workspace: "1", before: 1)]
        )
        configureBar(&bar)
        return [
            ("clock", value { $0.string("9:41 AM") }),
            ("date", value { $0.string("Tue 6 Oct") }),
            ("cpu", value { $0.number(42) }),
            ("memory", value { $0.number(91) }),
            ("battery", value { $0.number(15) }),
            ("charging", value { $0.bool(false) }),
            ("gpu", value { $0.number(12) }),
            ("disk", value { $0.number(55) }),
            ("network", value { writer in
                writer.map(2)
                writer.key("down")
                writer.number(1_250_000)
                writer.key("up")
                writer.number(20000)
            }),
            ("volume", value { $0.number(40) }),
            ("seconds", value { $0.number(1_000_030) }),
            ("calendar", value { writer in
                ShellCalendar(
                    access: "full",
                    events: [ShellCalendarEvent(
                        id: "e@1", title: "Standup", calendar: "Work", color: "#FF9500", start: 1_000_600,
                        end: 1_002_400, allDay: false, location: "Room", time: "9:30", day: "Today"
                    )],
                    month: ShellCalendarMonth(
                        title: "October 2026", year: 2026, month: 10, days: 31, offset: 4, today: 8,
                        weekdays: ["S", "M", "T", "W", "T", "F", "S"], marked: [8]
                    )
                ).write(into: &writer)
            }),
            ("media", value { writer in
                var media = ShellMedia()
                media.title = "Song"
                media.artist = "Artist"
                media.bundle = "com.apple.Music"
                media.playing = true
                media.duration = 200
                media.elapsed = 20
                media.rate = 1
                media.sampledAt = 1_000_000
                media.artwork = "media/abc"
                media.shuffle = true
                media.repeatMode = .all
                media.write(into: &writer)
            }),
            ("outputs", value { writer in
                writer.array(2)
                ShellAudioOutput(id: 42, name: "Speakers", transport: "builtin", isDefault: true).write(into: &writer)
                ShellAudioOutput(id: 7, name: "Display", transport: "hdmi", isDefault: false).write(into: &writer)
            }),
            ("muted", value { $0.bool(false) }),
            ("weather", value { weather.write(into: &$0) }),
            ("bar", value { bar.write(to: &$0) }),
            ("workspace", value { $0.string("1") }),
            ("app", value { $0.string("Finder") }),
            ("bundle", value { $0.string("com.apple.finder") }),
            ("title", value { $0.string("Documents") }),
            ("power", value { ShellPower(source: "battery", remaining: 252, lowPower: true).write(into: &$0) }),
            ("inputSource", value { writer in
                let abc = ShellInputSourceEntry(id: "com.apple.keylayout.ABC", name: "ABC", short: "ABC")
                let german = ShellInputSourceEntry(id: "com.apple.keylayout.German", name: "German", short: "DE")
                ShellInputSource(current: abc, sources: [abc, german]).write(into: &writer)
            }),
            ("privacy", value { ShellPrivacy(microphone: true, camera: true).write(into: &$0) }),
            ("wifi", value {
                ShellWiFi(
                    power: true, connected: true, ssid: "Harbourfront", rssi: -58, band: "5 GHz", channel: 149,
                    security: "WPA3 Personal", location: "authorized"
                ).write(into: &$0)
            }),
            ("wifiNetworks", value {
                let id = { (ssid: String) in ShellWiFiNetwork.id(Data(ssid.utf8)) }
                ShellWiFiNetworks(
                    known: [ShellWiFiNetwork(
                        id: id("Office"),
                        ssid: "Office",
                        rssi: -64,
                        security: "WPA2 Personal",
                        secured: true,
                        known: true
                    )],
                    other: [
                        ShellWiFiNetwork(id: id("Café"), ssid: "Café", rssi: -77, security: "Open"),
                        ShellWiFiNetwork(
                            id: id("Corp"),
                            ssid: "Corp",
                            rssi: -70,
                            security: "WPA2 Enterprise",
                            secured: true,
                            enterprise: true
                        )
                    ],
                    joining: id("Office"),
                    failure: ShellWiFiFailure(id: id("Café"), message: "The operation couldn’t be completed.")
                ).write(into: &$0)
            }),
            ("bluetooth", value { writer in
                ShellBluetooth(power: true, access: "granted", devices: [
                    ShellBluetoothDevice(
                        id: "a1", name: "AirPods Pro", kind: "headphones", connected: true, battery: 82, left: 82,
                        right: 90, caseLevel: 40
                    ),
                    ShellBluetoothDevice(id: "m1", name: "MX Master", kind: "mouse", connected: false)
                ]).write(into: &writer)
            }),
            ("system", value { writer in
                var system = ShellSystemData(
                    host: SystemStatsHostInfo(
                        chip: "Apple M5",
                        modelIdentifier: "Mac17,1",
                        osVersion: "27.2",
                        hostname: "studio"
                    ),
                    displays: []
                )
                system.memoryUsed = 12 << 30
                system.memoryTotal = 32 << 30
                system.diskUsed = 400 << 30
                system.diskTotal = 1000 << 30
                system.uptime = 200_000
                system.write(into: &writer)
            }),
            ("user", value { ShellUser(name: "Ada Lovelace", account: "ada").write(into: &$0) }),
            ("thermal", value { ShellThermal(cpu: 61.5, gpu: 48, gpuName: "Apple M5").write(into: &$0) }),
            ("networkHistory", value {
                ShellNetworkHistory(
                    down: (0 ..< 31).map { Double($0 * 40000) },
                    up: (0 ..< 31).map { Double(($0 % 7) * 9000) },
                    received: 8 << 30,
                    sent: 1 << 30
                ).write(into: &$0)
            }),
            ("appearance", value { ShellAppearance(dark: true).write(into: &$0) }),
            ("lyrics", value {
                ShellLyrics(status: .synced, lines: (0 ..< 24).map {
                    ShellLyrics.Line(time: Double($0 * 5), text: "Line \($0 + 1) of the song")
                }).write(into: &$0)
            }),
            ("spectrum", value {
                ShellSpectrum(access: .granted, bars: (0 ..< 60).map { Float($0 % 10) / 10 }, bpm: 120)
                    .write(into: &$0)
            }),
            ("tempo", value { $0.number(120) }),
            ("hiddenBar", value { writer in
                ShellHiddenBarData(enabled: true, available: true, items: [
                    ShellHiddenBarItem(id: "com.example.a#0", name: "A", image: "hidden-bar/1", width: 22, height: 16),
                    ShellHiddenBarItem(id: "com.example.b#0", name: "B", image: nil, width: 16, height: 16)
                ]).write(into: &writer)
            })
        ]
    }

    private func message(_ error: [CChar]) -> String {
        String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func render(_ name: String, data: [(String, [UInt8])]) throws {
        try renderStyle("default", widget: name, data: data)
    }

    private func render(
        _ name: String,
        source: String,
        chunk: String,
        modules: [(path: String, source: String)] = [],
        data: [(String, [UInt8])],
        capture: ((omni_view, [UInt8], ShellTextStore) throws -> Void)? = nil,
        inspect: ((omni_view, [omni_wire_node], ShellTextStore) throws -> Void)? = nil
    ) throws {
        let vm = try XCTUnwrap(ShellVM.make(memoryLimit: 8 << 20))
        defer { _ = omni_vm_destroy(vm) }
        for module in modules {
            XCTAssertEqual(
                omni_vm_add_module(vm, module.path, module.path.utf8.count, module.source, module.source.utf8.count),
                OMNI_OK
            )
        }
        var error = [CChar](repeating: 0, count: 512)
        XCTAssertEqual(
            omni_vm_load(vm, chunk, source, source.utf8.count, 1_000_000_000, &error, error.count),
            OMNI_OK,
            "\(name): \(message(error))"
        )
        let instance = try XCTUnwrap(omni_instance_create(vm))
        defer { omni_instance_destroy(instance) }
        for (key, bytes) in data {
            _ = bytes.withUnsafeBufferPointer { omni_instance_set_value(instance, key, $0.baseAddress, $0.count) }
        }
        var views = [OMNI_VIEW_BAR]
        if source.contains("function popout") {
            views.append(OMNI_VIEW_POPOUT)
        }
        let text = ShellTextStore()
        for view in views {
            var stats = omni_render_stats()
            XCTAssertEqual(
                omni_instance_render(instance, view, 1_000_000_000, &stats, &error, error.count),
                OMNI_OK,
                "\(name) \(view): \(message(error))"
            )
            if inspect != nil || capture != nil {
                var size = 0
                let output = try XCTUnwrap(omni_instance_output(instance, view, &size))
                let bytes = Array(UnsafeBufferPointer(start: output, count: size))
                text.ingest(wire: bytes)
                let nodes = bytes.withUnsafeBytes { buffer in
                    let header = buffer.loadUnaligned(as: omni_wire_header.self)
                    return (0 ..< Int(header.node_count)).map { index in
                        buffer.loadUnaligned(
                            fromByteOffset: MemoryLayout<omni_wire_header>.stride
                                + index * MemoryLayout<omni_wire_node>.stride,
                            as: omni_wire_node.self
                        )
                    }
                }
                try inspect?(view, nodes, text)
                try capture?(view, bytes, text)
            }
        }
    }

    func renderStyle(
        _ style: String,
        widget: String,
        data: [(String, [UInt8])],
        capture: ((omni_view, [UInt8], ShellTextStore) throws -> Void)? = nil,
        inspect: ((omni_view, [omni_wire_node], ShellTextStore) throws -> Void)? = nil
    ) throws {
        let shell = Self.styleShell
        var problems: [String] = []
        let config = try XCTUnwrap(ShellConfig.load(profile: style, shellDirectory: shell, problems: &problems))
        XCTAssertEqual(problems, [])
        let path = "\(style)/widgets/\(widget)/init.luau"
        let sourceURL = try XCTUnwrap(config.widget(widget) ?? ShellConfig.bundledWidget(widget))
        let source = try ShellWidgetSourceLoader.build(.init(
            name: widget, shellDirectory: shell, sourceURL: sourceURL,
            directories: config.directories, profile: config.profile
        ))
        try render(
            path, source: source.main, chunk: source.chunk,
            modules: source.modules.map { ($0.path, $0.source) }, data: data, capture: capture, inspect: inspect
        )
    }

    func testProductivityShowsNotionBeforeTimerAndKasetWithoutAConnection() throws {
        try renderStyle("default", widget: "productivity", data: fullData(), inspect: { view, nodes, text in
            guard view == OMNI_VIEW_POPOUT else { return }
            let labels = nodes.map { text.string($0.text) }
            let tasks = try XCTUnwrap(labels.firstIndex(of: "Today in Notion"))
            let timer = try XCTUnwrap(labels.firstIndex(of: "25:00"))
            let total = try XCTUnwrap(labels.firstIndex(of: "Completed Pomodoros · 0"))
            let radio = try XCTUnwrap(labels.firstIndex(of: "Lofi hip hop radio"))
            XCTAssertTrue(labels.contains("Notion Settings"))
            XCTAssertEqual(ShellAction("shell settings widget"), .widgetSettings(.widget))
            XCTAssertEqual(ShellAction("shell settings permissions"), .widgetSettings(.permissions))
            XCTAssertLessThan(tasks, timer)
            XCTAssertLessThan(timer, total)
            XCTAssertLessThan(total, radio)
            XCTAssertTrue(labels.contains("Start"))
        })
    }

    func testProductivityCompletionRingRequiresAllTasksAndANonemptyList() throws {
        let source = try ShellRenderedWidget.bundledSource("productivity")
        for (rows, count, complete) in [
            ("{}", "0/0", false),
            ("{{checked=true},{checked=false}}", "1/2", false),
            ("{{checked=true},{checked=true}}", "2/2", true)
        ] {
            let modules = source.modules.map { module in
                module.path.hasSuffix("/productivity/notion.luau")
                    ? ShellWidgetSource.Module(
                        path: module.path,
                        source: "return {snapshot=function() return \(rows) end}"
                    )
                    : module
            }
            let widget = try ShellRenderedWidget(
                name: "productivity",
                source: source.main,
                modules: modules,
                chunk: source.chunk
            )
            widget.render(ShellBarData())
            XCTAssertEqual(widget.strings().contains(count), !complete)
            XCTAssertEqual(widget.strings().contains("checkmark"), complete)
        }
    }

    func testProductivityTracksDailyEmailProgressAndOpensInboxZero() throws {
        let widget = try ShellRenderedWidget("productivity")
        let bundle = "com.getinboxzero.desktop"
        let firstDay = 1_796_295_600.0
        let nextDay = firstDay + 86_400
        for (badge, day, progress, unread) in [
            ("", firstDay, "0 / 0 done", "0 unread"),
            ("6", firstDay, "0 / 6 done", "6 unread"),
            ("5", firstDay, "1 / 6 done", "5 unread"),
            ("7", firstDay, "1 / 8 done", "7 unread"),
            ("!", firstDay, "Unread count unavailable", nil),
            (nil, firstDay, "Unread count unavailable", nil),
            ("", firstDay, "8 / 8 done", "0 unread"),
            ("0", firstDay, "8 / 8 done", "0 unread"),
            ("2", nextDay, "0 / 2 done", "2 unread")
        ] {
            let badges: [String: ShellServiceValue] = badge.map { [bundle: .text($0)] } ?? [:]
            widget.set("badges") { ShellServiceValue.object(badges).write(to: &$0) }
            widget.set("seconds") { $0.number(day) }
            let nodes = widget.renderPopout()
            let labels = nodes.map { widget.text.string($0.content.text) }
            XCTAssertTrue(labels.contains("Today’s Emails"))
            XCTAssertTrue(labels.contains(progress))
            if let unread { XCTAssertTrue(labels.contains(unread)) }
            let button = try XCTUnwrap(nodes.first { widget.text.string($0.content.help) == "Open Mail Client" }, progress)
            let action = widget.text.string(button.content.action)
            XCTAssertEqual(ShellAction(action), .notifications(.open(bundle: bundle)))
            let refresh = try XCTUnwrap(nodes.first { widget.text.string($0.content.help) == "Refresh email count" })
            XCTAssertEqual(ShellAction(widget.text.string(refresh.content.action)), .refreshBadges)
        }
    }

    func testProductivityStartPauseResumeAndModeSwitch() throws {
        let widget = try ShellRenderedWidget("productivity")
        let bar = ShellBarData()
        widget.render(bar)
        func click(_ title: String) throws {
            let node = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == title })
            widget.invoke(node.content.action, view: OMNI_VIEW_POPOUT)
        }
        try click("Start")
        try click("Pause")
        widget.render(bar)
        XCTAssertTrue(widget.strings().contains("pause.fill"))
        try click("Resume")
        try click("Timer")
        let duration = try XCTUnwrap(widget.renderPopout().first { $0.kind == .input })
        XCTAssertEqual(widget.text.string(duration.content.text), "10")
        widget.render(bar)
        XCTAssertFalse(widget.strings().contains("pause.fill"))
    }

    func testProductivityEditsCountdownDurationBeforeStarting() throws {
        let widget = try ShellRenderedWidget("productivity")
        widget.set("settings") { ShellServiceValue.object(["minutes": .number(12)]).write(to: &$0) }
        widget.render(ShellBarData())
        func click(_ title: String) throws {
            let node = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == title })
            widget.invoke(node.content.action, view: OMNI_VIEW_POPOUT)
        }
        func labels() -> [String] {
            _ = widget.renderPopout()
            return widget.strings(OMNI_VIEW_POPOUT)
        }
        func input() throws -> TreeNode {
            try XCTUnwrap(widget.renderPopout().first { $0.kind == .input })
        }
        func assertDuration(_ minutes: String) throws {
            XCTAssertEqual(widget.text.string(try input().content.text), minutes)
        }
        func enter(_ duration: String, commit: Bool = false) throws {
            let input = try input()
            var event = ShellEvent()
            event.text = duration
            let action = commit ? input.content.inputCommitAction : input.content.action
            widget.invoke(action, view: OMNI_VIEW_POPOUT, event: event)
        }

        try click("Timer")
        try assertDuration("12")
        try click("Increase duration")
        try assertDuration("13")
        try click("Decrease duration")
        try assertDuration("12")
        try enter("181")
        try click("Start")
        XCTAssertTrue(labels().contains("Enter a whole number from 1 to 180."))
        widget.invoke(try input().content.inputCancelAction, view: OMNI_VIEW_POPOUT)
        try assertDuration("12")
        try enter("180", commit: true)
        try click("Increase duration")
        try assertDuration("180")
        try enter("47")
        try click("Start")
        XCTAssertFalse(widget.renderPopout().contains { $0.kind == .input })
        XCTAssertFalse(labels().contains("Cancel"))
        try click("Pause")
        XCTAssertFalse(widget.renderPopout().contains { $0.kind == .input })
        XCTAssertTrue(labels().contains("Resume"))
        try click("Cancel")
        try assertDuration("47")
        XCTAssertTrue(labels().contains("Start"))
        XCTAssertFalse(labels().contains("Cancel"))
        widget.render(ShellBarData())
        XCTAssertFalse(widget.strings().contains("pause.fill"))
        try click("Pomodoro")
        XCTAssertTrue(labels().contains("25:00"))
        try click("Timer")
        try assertDuration("47")
        try click("Use default duration")
        try assertDuration("12")
    }

    func testProductivityCancelsRunningAndPausedPomodoros() throws {
        let widget = try ShellRenderedWidget("productivity")
        let bar = ShellBarData()
        widget.render(bar)
        func click(_ label: String) throws -> [String] {
            let button = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == label })
            return widget.invoke(button.content.action, view: OMNI_VIEW_POPOUT)
        }

        for paused in [false, true] {
            _ = widget.renderPopout()
            XCTAssertFalse(widget.strings(OMNI_VIEW_POPOUT).contains("Cancel"))
            _ = try click("Start")
            if paused { _ = try click("Pause") }
            XCTAssertEqual(try click("Cancel"), ["pomodoro-reminder cancel"])
            _ = widget.renderPopout()
            let labels = widget.strings(OMNI_VIEW_POPOUT)
            XCTAssertTrue(labels.contains("25:00"))
            XCTAssertTrue(labels.contains("Start"))
            XCTAssertTrue(labels.contains("Completed Pomodoros · 0"))
            XCTAssertFalse(labels.contains("Cancel"))
            widget.render(bar)
            XCTAssertFalse(widget.strings().contains("pause.fill"))
            XCTAssertFalse(widget.strings().contains("Round 1 of 4"))
        }
    }

    func testProductivityCancelSkipsBreaksAndAdvancesToFocus() throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let source = bundled.main + """

        local controls = popout
        function popout(ctx)
            return ui.column{ controls(ctx), ui.box{ help = "Expire", onClick = function(next)
                timer.read(next).deadline = os.time() - 1
                timer.toggle(next)
            end } }
        end
        """
        let widget = try ShellRenderedWidget(
            name: "productivity",
            source: source,
            modules: bundled.modules,
            chunk: bundled.chunk
        )
        let bar = ShellBarData()
        widget.render(bar)
        @discardableResult func click(_ label: String) throws -> [String] {
            let button = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == label })
            return widget.invoke(button.content.action, view: OMNI_VIEW_POPOUT)
        }

        try click("Start")
        try click("Expire")
        XCTAssertEqual(try click("Cancel"), ["ringtone stop", "pomodoro-reminder cancel"])
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Focus · Round 2 of 4"))

        try click("Start")
        try click("Expire")
        try click("Start")
        XCTAssertEqual(try click("Cancel"), ["pomodoro-reminder cancel"])
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Focus · Round 3 of 4"))

        try click("Next round")
        try click("Start")
        try click("Expire")
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Long break · Round 4 of 4"))
        try click("Start")
        try click("Pause")
        XCTAssertEqual(try click("Cancel"), ["pomodoro-reminder cancel"])
        _ = widget.renderPopout()
        let labels = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(labels.contains("Focus · Round 1 of 4"))
        XCTAssertTrue(labels.contains("25:00"))
        XCTAssertTrue(labels.contains("Start"))
        XCTAssertTrue(labels.contains("Completed Pomodoros · 3"))
        XCTAssertFalse(labels.contains("Cancel"))
        widget.render(bar)
        XCTAssertFalse(widget.strings().contains("cup.and.saucer"))
        XCTAssertFalse(widget.strings().contains("pause.fill"))
    }

    func testProductivityAlarmAndOneClickNextPhase() throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let source = bundled.main + """

        function popout(ctx)
            return ui.box{ onClick = function(next)
                local record = timer.read(next)
                record.deadline = os.time() - 1
                timer.toggle(next)
            end }
        end
        """
        let widget = try ShellRenderedWidget(
            name: "productivity",
            source: source,
            modules: bundled.modules,
            chunk: bundled.chunk
        )
        func expire() throws -> [String] {
            let action = try XCTUnwrap(widget.renderPopout().first { $0.content.action != 0 })
            return widget.invoke(action.content.action, view: OMNI_VIEW_POPOUT)
        }
        func startNext(_ label: String) throws {
            widget.render(ShellBarData())
            let button = try XCTUnwrap(widget.tree().first { widget.text.string($0.content.help) == label })
            let commands = widget.invoke(button.content.action)
            XCTAssertEqual(commands.first, "ringtone stop")
            let schedule = try XCTUnwrap(commands.last.flatMap(ShellAction.init))
            guard case let .pomodoroReminder(.schedule(phase, deadline)) = schedule else {
                return XCTFail("Expected a phone reminder for the next phase")
            }
            XCTAssertEqual(phase, label == "Start break" ? .break : .focus)
            XCTAssertEqual(deadline.timeIntervalSinceNow, phase == .break ? 300 : 1500, accuracy: 3)
            widget.render(ShellBarData())
            XCTAssertFalse(widget.strings().contains(label))
        }
        widget.render(ShellBarData())
        XCTAssertEqual(try expire(), ["ringtone Radar"])
        try startNext("Start break")
        widget.set("settings") { ShellServiceValue.object(["ringtone": .text("Marimba")]).write(to: &$0) }
        widget.render(ShellBarData())
        XCTAssertEqual(try expire(), ["ringtone Marimba"])
        try startNext("Start focus session")
        widget.set("settings") { ShellServiceValue.object(["ringtone": .text("Silent")]).write(to: &$0) }
        widget.render(ShellBarData())
        XCTAssertEqual(try expire(), [])
        try startNext("Start break")
    }

    func testProductivityExpiredBreakBecomesReadyWhenTheOriginalCallbackIsDelayed() throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let source = bundled.main + """

        local controls = popout
        function popout(ctx)
            return ui.column{ controls(ctx), ui.box{ help = "Pass deadline", onClick = function(next)
                timer.read(next).deadline = os.time() - 1
            end } }
        end
        """
        let widget = try ShellRenderedWidget(
            name: "productivity", source: source, modules: bundled.modules, chunk: bundled.chunk
        )
        let bar = ShellBarData()
        widget.render(bar)
        @discardableResult func click(_ label: String) throws -> [String] {
            let button = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == label })
            return widget.invoke(button.content.action, view: OMNI_VIEW_POPOUT)
        }
        func completeDeadlineCheck() {
            var request = omni_service_request()
            while omni_vm_next_service(widget.vm, &request) {
                guard request.kind == OMNI_SERVICE_TIMER, !request.cancelled, request.seconds < 1 else { continue }
                let payload: [UInt8] = [0]
                var handled = false
                var error = [CChar](repeating: 0, count: 512)
                XCTAssertEqual(payload.withUnsafeBufferPointer {
                    omni_vm_complete_service(
                        widget.vm, request.owner, request.id, request.revision,
                        $0.baseAddress, $0.count, 100_000_000, &handled, &error, error.count
                    )
                }, OMNI_OK)
                XCTAssertTrue(handled)
                return
            }
            XCTFail("The widget did not schedule a deadline check")
        }

        try click("Start")
        try click("Pass deadline")
        widget.render(bar)
        completeDeadlineCheck()
        try click("Start")
        try click("Pass deadline")
        widget.render(bar)
        _ = widget.renderPopout()
        completeDeadlineCheck()

        widget.render(bar)
        XCTAssertTrue(widget.strings().contains("Start focus session"))
        _ = widget.renderPopout()
        let labels = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(labels.contains("Focus · Round 2 of 4"))
        XCTAssertTrue(labels.contains("Completed Pomodoros · 1"))
        XCTAssertFalse(labels.contains("Pause"))
        XCTAssertEqual(try click("Start").first, "ringtone stop")
    }

    func testProductivitySelectRoundDuringFocusAndBeforeBreak() throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let source = bundled.main + """

        local controls = popout
        function popout(ctx)
            return ui.column{ controls(ctx), ui.box{ help = "Expire", onClick = function(next)
                timer.read(next).deadline = os.time() - 1
                timer.toggle(next)
            end } }
        end
        """
        let widget = try ShellRenderedWidget(
            name: "productivity",
            source: source,
            modules: bundled.modules,
            chunk: bundled.chunk
        )
        widget.render(ShellBarData())
        @discardableResult func click(_ label: String) throws -> [String] {
            let button = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == label })
            return widget.invoke(button.content.action, view: OMNI_VIEW_POPOUT)
        }
        func assertDots(round: Int) throws {
            widget.render(ShellBarData())
            let nodes = widget.tree()
            let row = try XCTUnwrap(nodes.firstIndex { widget.text.string($0.content.help) == "Round \(round) of 4" })
            let dots = Array(nodes[(row + 1) ..< Int(nodes[row].subtreeEnd)])
            XCTAssertEqual(dots.count, 4)
            for (index, dot) in dots.enumerated() {
                let current = index + 1 == round
                XCTAssertEqual(dot.layout.width / dot.layout.height, current ? 7.0 / 3 : 1, accuracy: 0.01)
                let role: ShellRole = current ? .accent : .secondaryForeground
                XCTAssertEqual(Int(dot.paint.fill.role & 0xFF), role.rawValue + 1)
            }
        }
        try click("Start")
        try assertDots(round: 1)
        XCTAssertTrue(try click("Previous round").isEmpty)
        try assertDots(round: 4)
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Pause"))
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Completed Pomodoros · 0"))
        try click("Expire")
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("15:00"))
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Completed Pomodoros · 1"))
        try click("Next round")
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("5:00"))
        try click("Start")
        try click("Expire")
        try click("Timer")
        _ = widget.renderPopout()
        XCTAssertFalse(widget.strings(OMNI_VIEW_POPOUT).contains("Next round"))
        try click("Start")
        try click("Expire")
        try click("Pomodoro")
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Completed Pomodoros · 1"))
        try click("Start")
        try click("Expire")
        _ = widget.renderPopout()
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("Completed Pomodoros · 2"))
    }

    func testProductivityRestoresAnExpiredFocusSessionExactlyOnce() async throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = """
        assert(omniwm.store.set("timer", { mode = "Pomodoro", phase = "Focus", round = 3, deadline = os.time() - 1 }))
        """
        let restore = """
        local ctx = { select = function() return "Silent" end, data = {} }
        timer.restore(ctx)
        local record = timer.read(ctx)
        assert(record.completedPomodoros == 1 and record.phase == "Break" and record.round == 3)
        """
        let checkSaved = """
        local saved = omniwm.store.get("timer")
        assert(saved.completedPomodoros == 1 and saved.deadline == nil)
        """
        for (generation, script) in [seed, restore, checkSaved + "\n" + restore].enumerated() {
            let package = ShellWidgetPackage(
                name: "productivity", generation: generation, outbox: ShellWidgetOutbox { _ in },
                store: ShellStore(directoryURL: directory)
            )
            let source = ShellWidgetSource(
                chunk: bundled.chunk, main: bundled.main + "\n" + script, modules: bundled.modules
            )
            let failure = await package.load(source)
            XCTAssertNil(failure)
            await package.close()
        }
    }

    func testProductivityPhoneToggleReschedulesAndCancels() throws {
        let widget = try ShellRenderedWidget("productivity")
        widget.render(ShellBarData())
        func click(_ label: String) throws -> ShellAction? {
            let node = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == label })
            return widget.invoke(node.content.action, view: OMNI_VIEW_POPOUT).last.flatMap(ShellAction.init)
        }
        let started = try click("Start")
        guard case .pomodoroReminder(.schedule(.focus, _)) = started
        else { return XCTFail("Expected default-on alert") }
        XCTAssertEqual(try click("Ping my iPhone"), .pomodoroReminder(.cancel))
        XCTAssertEqual(try click("Ping my iPhone"), started)
        XCTAssertEqual(try click("Pause"), .pomodoroReminder(.cancel))
        _ = try click("Ping my iPhone")
        XCTAssertEqual(try click("Resume"), .pomodoroReminder(.cancel))
        _ = try click("Timer")
        _ = try click("Pomodoro")
        XCTAssertEqual(try click("Start"), .pomodoroReminder(.cancel))
    }

    func testProductivityChecklistPaginatesAndCommitsOnlyAcknowledgedEdits() throws {
        let bundled = try ShellRenderedWidget.bundledSource("productivity")
        let notion = try XCTUnwrap(bundled.modules.first { $0.path.hasSuffix("/productivity/notion.luau") })
        let test = """
        local pending, last
        local omniwm = { l10n = function(key) return key end,
            http = function(request, callback) pending, last = callback, request; return {} end }
        local function module()
        \(notion.source)
        end
        local checklist = module()
        local id = "12345678123456781234567812345678"
        local dashed = "12345678-1234-5678-1234-567812345678"
        local input
        local ctx = { select = function() return input end }
        local task = { type = "to_do", id = "task", to_do = { checked = false, rich_text = {{plain_text = "Review"}} } }
        function render()
            for _, link in {id, dashed, "https://www.notion.so/team/Checklist-" .. id .. "?source=copy_link",
                " notion://www.notion.so/" .. dashed .. "/#block ", "https://team.notion.site/Checklist-" .. dashed,
                "https://www.notion.so/database?v=view&p=" .. id} do
                input = link
                checklist.refresh(ctx)
                assert(last.url == "https://api.notion.com/v1/blocks/" .. id .. "/children?page_size=100")
                pending({ok = true, json = {results = {}}})
                last = nil
            end
            for _, link in {"https://other.example/" .. id, "https://notion.so/page?v=" .. id .. "#" .. id} do
                input = link
                checklist.refresh(ctx)
                assert(last == nil and select(2, checklist.snapshot(ctx)))
            end
            input = "https://www.notion.so/Checklist-" .. id
            checklist.refresh(ctx)
            pending({ok = false, error = "notion_keychain_locked"})
            assert(select(4, checklist.snapshot(ctx)) == "widget")
            checklist.refresh(ctx)
            pending({ok = false, error = "network_not_approved"})
            assert(select(4, checklist.snapshot(ctx)) == "permissions")
            checklist.refresh(ctx)
            pending({ok = true, json = {results = {task}, has_more = true, next_cursor = "next"}})
            assert(last.url:find("start_cursor=next", 1, true))
            pending({ok = true, json = {results = {{type = "paragraph"}}, has_more = false}})
            local rows = checklist.snapshot(ctx)
            assert(#rows == 1 and rows[1].title == "Review")
            checklist.toggle(ctx, rows[1])
            assert(last.method == "PATCH" and json.decode(last.body).to_do.checked and not rows[1].checked)
            pending({ok = false, status = 403})
            assert(not rows[1].checked and select(4, checklist.snapshot(ctx)) == "notion")
            checklist.toggle(ctx, rows[1])
            pending({ok = true, json = {}})
            assert(rows[1].checked)

            local viewID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            input = "https://app.notion.com/" .. id .. "?v=" .. viewID
            checklist.refresh(ctx)
            assert(last.url:find("/views/" .. viewID, 1, true))
            pending({ok = true, json = { data_source_id = id, configuration = {date_property_id = "when"} }})
            assert(last.url:find("/data_sources/" .. id, 1, true))
            local schema = {properties = {
                Name = {type = "title"}, Date = {type = "date", id = "other"}, Due = {type = "date", id = "when"},
                Stage = {type = "status", status = {
                    options = {{id = "cancelled", name = "Cancelled"}, {id = "reflecting", name = "Reflecting"},
                        {id = "finished", name = "Done"}, {id = "todo", name = "Not started"}},
                    groups = {{name = "To-do", option_ids = {"todo"}},
                        {name = "Complete", option_ids = {"cancelled", "reflecting", "finished"}}}
                }}
            }}
            pending({ok = true, json = schema})
            assert(last.method == "POST" and json.decode(last.body).filter["and"][1].property == "Due")
            local function card(day, status)
                return {id = id, properties = {Name = {title = {{plain_text = "Calendar card"}}},
                    Due = {date = {start = day}}, Stage = {status = {id = status}}}}
            end
            pending({ok = true, json = {results = {card(os.date("%Y-%m-%d"), "staged"), card("2000-01-01", "todo")},
                has_more = true, next_cursor = "calendar-next"}})
            assert(json.decode(last.body).start_cursor == "calendar-next")
            pending({ok = true, json = {results = {card(os.date("%Y-%m-%d"), "finished")}}})
            rows = checklist.snapshot(ctx)
            assert(#rows == 2 and not rows[1].checked and rows[2].checked)
            checklist.toggle(ctx, rows[1])
            assert(last.method == "PATCH" and last.url:find("/pages/" .. id, 1, true))
            assert(json.decode(last.body).properties.Stage.status.id == "finished")
            pending({ok = true, json = {}})
            checklist.toggle(ctx, rows[1])
            assert(json.decode(last.body).properties.Stage.status.id == "staged")
            pending({ok = true, json = {}})

            local status = schema.properties.Stage.status
            table.insert(status.options, {id = "canceled", name = "Canceled"})
            status.groups[2].option_ids = {"cancelled", "canceled"}
            checklist.refresh(ctx)
            pending({ok = true, json = {data_source_id = id}})
            last = nil
            pending({ok = true, json = schema})
            assert(last == nil and select(4, checklist.snapshot(ctx)) == "notion")
            return ui.text{ text = "Synced" }
        end
        """
        let widget = try ShellRenderedWidget(name: "checklist", source: test)
        widget.render(ShellBarData())
        XCTAssertTrue(widget.strings().contains("Synced"))
    }

    func testStylesKeepWorkspaceInteractionContractAtEveryEdge() throws {
        for style in ["default", "wayline", "nocturne", "celestial"] {
            for edge in ["top", "bottom", "left", "right"] {
                let data = try fullData { bar in
                    bar.style.height = style == "celestial" ? 60 : style == "default" ? 32 : 40
                    bar.style.position = edge
                    bar.style.vertical = edge == "left" || edge == "right"
                }
                try renderStyle(style, widget: "workspaces", data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_BAR else { return }
                    let window = try XCTUnwrap(nodes.first { text.string($0.target) == "window ow_a" })
                    let interaction = OMNI_NODE_MENU | OMNI_NODE_PREVIEW | OMNI_NODE_DRAG
                    XCTAssertEqual(UInt32(window.flags) & interaction, interaction, "\(style) \(edge)")
                    XCTAssertEqual(text.string(window.action), "window focus ow_a")
                    let group = try XCTUnwrap(nodes.first { text.string($0.target) == "window ow_b" })
                    XCTAssertNotEqual(UInt32(group.flags) & OMNI_NODE_OPENS_POPOUT, 0)
                    let workspace = try XCTUnwrap(nodes.first { text.string($0.target) == "workspace 1" })
                    XCTAssertEqual(text.string(workspace.action), "switch-workspace 1")
                    XCTAssertNotEqual(UInt32(workspace.flags) & OMNI_NODE_DROP, 0)
                    let floating = style == "celestial" ? "filter_none" : "rectangle.on.rectangle"
                    XCTAssertTrue(nodes.contains { text.string($0.text) == floating }, style)
                })
                try renderStyle(style, widget: "scratchpads", data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_BAR else { return }
                    let scratchpad = try XCTUnwrap(nodes.first { text.string($0.target) == "scratchpad 1" })
                    XCTAssertEqual(text.string(scratchpad.action), "scratchpad toggle 1")
                    XCTAssertNotEqual(UInt32(scratchpad.flags) & OMNI_NODE_MENU, 0)
                    let visible = nodes.filter {
                        UInt32($0.flags) & OMNI_NODE_ICON_MASK == OMNI_NODE_ICON_WINDOW
                    }.count
                    let overflow = try XCTUnwrap(nodes.lazy.map { text.string($0.text) }.first { $0.hasPrefix("+") })
                    let hidden = try XCTUnwrap(Int(overflow.dropFirst()))
                    XCTAssertGreaterThan(visible, 0)
                    XCTAssertGreaterThan(hidden, 0)
                    XCTAssertEqual(visible + hidden, 5, "\(style) \(edge)")
                })
            }
        }
    }

    func testOmniWMButtonsShowTheKeyboardModeChip() throws {
        let modes = [
            ("paused", "pause.fill", "Paused"),
            ("prefix", "keyboard", "Prefix"),
            ("window", "keyboard", "Window Mode")
        ]
        for style in ["default", "wayline", "nocturne", "celestial", "sakura", "matrix"] {
            for (mode, symbol, label) in modes {
                for vertical in [false, true] {
                    let data = try fullData(vertical: vertical) { bar in
                        bar.style.keyboardMode = mode
                    }
                    try renderStyle(style, widget: "omniwm", data: data, inspect: { view, nodes, text in
                        guard view == OMNI_VIEW_BAR else { return }
                        let strings = nodes.map { text.string($0.text) }
                        XCTAssertTrue(strings.contains(symbol), "\(style) \(mode)")
                        XCTAssertEqual(
                            strings.contains(label),
                            !vertical,
                            "\(style) \(mode)"
                        )
                    })
                }
            }
            try renderStyle(style, widget: "omniwm", data: fullData(), inspect: { view, nodes, text in
                guard view == OMNI_VIEW_BAR else { return }
                let strings = nodes.map { text.string($0.text) }
                XCTAssertFalse(strings.contains("pause.fill") || strings.contains("keyboard"), style)
            })
        }
    }

    func testOmniWMButtonsShowTheBarLayoutInsideTheButton() throws {
        var problems: [String] = []
        let styles = try ["default"] + ShellStyleFixture.names().filter { style in
            let config = try XCTUnwrap(ShellConfig.load(
                profile: style, shellDirectory: Self.styleShell, problems: &problems
            ))
            return (config.leading + config.center + config.trailing).contains("omniwm")
        }
        XCTAssertEqual(problems, [])
        let layouts: [ActiveLayoutKind] = [.niri, .dwindle]
        let states: [(secure: Bool, mode: KeyboardModeKind)] = [(false, .normal), (true, .normal), (false, .paused)]
        for style in styles {
            for vertical in [false, true] {
                for state in states {
                    for layout in [nil] + layouts {
                        let label = "\(style) vertical=\(vertical) secure=\(state.secure) \(state.mode.rawValue) "
                            + (layout?.rawValue ?? "none")
                        let data = try fullData(vertical: vertical) { bar in
                            bar.layout = layout
                            bar.style.secureInput = state.secure
                            bar.style.keyboardMode = state.mode.rawValue
                        }
                        try renderStyle(style, widget: "omniwm", data: data, inspect: { view, nodes, text in
                            guard view == OMNI_VIEW_BAR else { return }
                            let strings = nodes.map { text.string($0.text) }
                            XCTAssertTrue(strings.contains(state.secure ? "lock.fill" : "gearshape.fill"), label)
                            XCTAssertEqual(strings.contains("pause.fill"), state.mode == .paused, label)
                            for other in layouts where other != layout {
                                XCTAssertFalse(strings.contains(StatusBarController.layoutSymbolName(other)), label)
                            }
                            guard let layout else { return }
                            let mark = try XCTUnwrap(
                                strings.firstIndex(of: StatusBarController.layoutSymbolName(layout)), label
                            )
                            XCTAssertEqual(
                                text.string(nodes[mark].help), StatusBarController.layoutDisplayName(layout), label
                            )
                            let button = try XCTUnwrap(
                                nodes.firstIndex { text.string($0.action) == "shell menu" },
                                label
                            )
                            XCTAssertTrue(button < mark && mark < Int(nodes[button].subtree_end), label)
                        })
                    }
                }
            }
        }
    }

    func testStyleHeightScalesClockAndWorkspaceIconsTogether() throws {
        for style in ["wayline", "nocturne", "celestial", "default"] {
            let base = style == "celestial" ? 60.0 : style == "default" ? 32.0 : 40.0
            for scale in [1.0, 1.5] {
                let data = try fullData { $0.style.height = base * scale }
                try renderStyle(style, widget: "clock", data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_BAR else { return }
                    let clock = try XCTUnwrap(nodes.first { text.string($0.text) == "9:41 AM" })
                    let pointSize = style == "celestial" ? 17.6 : style == "default" ? 13.0 : 14.0
                    XCTAssertEqual(Double(clock.text_size) / 100, (pointSize * scale * 100).rounded() / 100, style)
                })
                try renderStyle(style, widget: "workspaces", data: data, inspect: { view, nodes, _ in
                    guard view == OMNI_VIEW_BAR else { return }
                    let icons = nodes.filter { UInt32($0.flags) & OMNI_NODE_ICON_MASK == OMNI_NODE_ICON_WINDOW }
                    XCTAssertFalse(icons.isEmpty)
                    let size = style == "default" ? 18.0 : 24.0
                    for icon in icons {
                        XCTAssertEqual(Double(icon.width), size * scale, style)
                        XCTAssertEqual(Double(icon.height), size * scale, style)
                    }
                })
            }
        }
    }

    func testStylesRespectWorkspaceAppearanceOptions() throws {
        for style in ["wayline", "nocturne", "celestial", "default"] {
            let data = try fullData { bar in
                bar.style.height = style == "celestial" ? 60 : style == "default" ? 32 : 40
                bar.style.backgrounds = false
                bar.style.accents = false
                bar.style.textColor = "#12AB34"
                bar.style.inactive = 0.37
            }
            for widget in ["workspaces", "scratchpads", "system-stats"] {
                try renderStyle(style, widget: widget, data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_BAR else { return }
                    let root = try XCTUnwrap(nodes.first)
                    XCTAssertEqual(root.fill, 0, "\(style)/\(widget)")
                    XCTAssertEqual(root.fill_role, 0, "\(style)/\(widget)")
                    let label = widget == "workspaces" ? "1" : widget == "scratchpads" ? "Notes" : nil
                    if let label {
                        let node = try XCTUnwrap(nodes.first { text.string($0.text) == label })
                        XCTAssertEqual(Int(node.color_role & 0xFF), ShellRole.foreground.rawValue + 1, style)
                    }
                    if widget != "system-stats" {
                        let reference = widget == "workspaces" ? "ow_c" : "ow_s0"
                        let icon = try XCTUnwrap(nodes.first {
                            UInt32($0.flags) & OMNI_NODE_ICON_MASK == OMNI_NODE_ICON_WINDOW
                                && text.string($0.icon_ref) == reference
                        })
                        XCTAssertEqual(icon.opacity, 0.37, style)
                    }
                })
            }
            let hiddenStats = try fullData { $0.style.statsButton = false }
            try renderStyle(style, widget: "system-stats", data: hiddenStats, inspect: { view, nodes, _ in
                guard view == OMNI_VIEW_BAR else { return }
                XCTAssertFalse(nodes.contains { UInt32($0.flags) & OMNI_NODE_OPENS_POPOUT != 0 }, style)
            })
        }
    }

    func testStylesExposeSystemHostAndStorageDetails() throws {
        let data = try fullData()
        for style in ["default", "wayline", "nocturne", "celestial"] {
            try renderStyle(style, widget: "system-stats", data: data, inspect: { view, nodes, text in
                guard view == OMNI_VIEW_POPOUT else { return }
                let contents = nodes.map { text.string($0.text) }.joined(separator: "\n")
                for value in ["studio", "Mac17,1", "27.2", " / "] {
                    XCTAssertTrue(contents.contains(value), "\(style): \(value)")
                }
            })
        }
    }

    func testSystemStatsShowsHomelabReadingsAndSSHFailure() throws {
        let data = try fullData().filter { $0.0 != "settings" } + [("settings", value {
            $0.map(1)
            $0.key("homelabHost")
            $0.string("my-homelab")
        })]
        let reading = ShellHomelabStats(
            status: .available, cpu: 0.25, memory: 0.5, disk: 0.84, thermalPressure: "nominal",
            cpuTemperature: 58
        )
        for style in ["default", "wayline", "nocturne", "celestial"] {
            let remote = ("homelab", value { reading.write(into: &$0) })
            try renderStyle(style, widget: "system-stats", data: data + [remote], inspect: { view, nodes, text in
                let labels = nodes.map { text.string($0.text) }
                if view == OMNI_VIEW_POPOUT {
                    for label in ["Homelab", "my-homelab", "58°C", "Thermal Pressure", "Normal"] {
                        XCTAssertTrue(labels.contains { $0.contains(label) }, "\(style): \(label)")
                    }
                } else {
                    XCTAssertFalse(labels.contains("Homelab"), style)
                }
            })
        }
        let failure = ("homelab", value { ShellHomelabStats(status: .unavailable).write(into: &$0) })
        try renderStyle("default", widget: "system-stats", data: data + [failure], inspect: { view, nodes, text in
            guard view == OMNI_VIEW_POPOUT else { return }
            XCTAssertTrue(nodes.contains { text.string($0.text) == "Unable to read SSH stats" })
        })
    }

    func testHomelabBadgeFitsBelowTheUnmovedGauge() throws {
        let settings = value {
            $0.map(1)
            $0.key("homelabHost")
            $0.string("homelab")
        }
        let states: [(ShellHomelabStats, ShellRole?)] = [
            (.init(status: .available, cpu: 0.95), nil),
            (.init(status: .available, cpu: 0.94, cpuUnderLoad: true), .blue),
            (.init(status: .available, cpu: 0.30, thermalPressure: "critical"), .error),
            (.init(status: .unavailable), .secondaryForeground)
        ]
        for (style, height) in [("default", 32.0), ("wayline", 40), ("nocturne", 40), ("celestial", 60)] {
            let data = try fullData { $0.style.height = height }.filter { $0.0 != "settings" }
                + [("settings", settings)]
            var normalGauge: Rect?
            var normalSize: CGSize?
            for (sample, role) in states {
                let payload = ("homelab", value { sample.write(into: &$0) })
                try renderStyle(style, widget: "system-stats", data: data + [payload], capture: { view, output, text in
                    guard view == OMNI_VIEW_BAR else { return }
                    let layout = ShellWidgetLayout()
                    XCTAssertTrue(layout.apply(output, text: text), style)
                    let gauge = layout.core.absoluteFrame(of: try XCTUnwrap(layout.handle(forKey: "system-stats-gauge")))
                    guard role != nil else {
                        normalGauge = gauge
                        normalSize = layout.size
                        XCTAssertNil(layout.handle(forKey: "homelab-badge"), style)
                        return
                    }
                    XCTAssertEqual(gauge, normalGauge, style)
                    XCTAssertEqual(layout.size, normalSize, style)
                    let badge = layout.core.absoluteFrame(of: try XCTUnwrap(layout.handle(forKey: "homelab-badge")))
                    XCTAssertEqual(badge.x + badge.width / 2, gauge.x + gauge.width / 2, accuracy: 0.5, style)
                    XCTAssertGreaterThan(badge.y, gauge.y + gauge.height / 2, style)
                    XCTAssertLessThanOrEqual(badge.y + badge.height, Float(layout.size.height), style)
                }, inspect: { view, nodes, text in
                    if view == OMNI_VIEW_BAR, let role {
                        let symbol = try XCTUnwrap(nodes.first { text.string($0.text) == "server.rack" }, style)
                        XCTAssertEqual(Int(symbol.color_role & 0xFF), role.rawValue + 1, style)
                    }
                    if view == OMNI_VIEW_POPOUT, sample.cpuUnderLoad {
                        XCTAssertTrue(nodes.contains { text.string($0.text) == "Under load" }, style)
                    }
                })
            }
        }
    }

    func testBundledStyleReadersSkipWindowFocusUpdates() throws {
        var bar = ShellBarData()
        let inputs = try fullData { seed in
            seed.style.hidesMenuBar = true
            seed.workspaces = [workspaceWithFocusedWindow(true)]
            bar = seed
        }
        let resizedHeight = bar.style.height + bar.style.height
        let focusMoved = [workspaceWithFocusedWindow(false)]

        for name in ["apple-menu", "clock", "control-center", "notifications", "volume", "wifi"] {
            let widget = try ShellRenderedWidget(name)
            for (key, bytes) in inputs {
                XCTAssertEqual(bytes.withUnsafeBufferPointer {
                    omni_instance_set_value(widget.instance, key, $0.baseAddress, $0.count)
                }, OMNI_OK, name)
            }
            var initial = omni_render_stats()
            XCTAssertEqual(omni_instance_render(
                widget.instance, OMNI_VIEW_BAR, ShellRenderTestBudget.unlimited, &initial, nil, 0
            ), OMNI_OK, name)

            var changed = bar
            changed.workspaces = focusMoved
            let focus = stepBarUpdate(widget, changed, name: name)
            XCTAssertEqual(focus.kind, OMNI_RENDER_IDLE, name)
            XCTAssertTrue(focus.done, name)

            changed.style.height = resizedHeight
            let style = stepBarUpdate(widget, changed, name: name)
            XCTAssertEqual(style.kind, OMNI_RENDER_ROOT, name)
            XCTAssertEqual(style.unit_status, OMNI_OK, name)
        }
    }

    private func stepBarUpdate(
        _ widget: ShellRenderedWidget, _ bar: ShellBarData, name: String
    ) -> omni_render_step_stats {
        widget.set(ShellDataKey.bar.rawValue) { bar.write(to: &$0) }
        XCTAssertEqual(omni_instance_begin_update(widget.instance, OMNI_VIEW_BAR, ShellDataKey.bar.bit, true), OMNI_OK)
        defer { omni_instance_cancel_update(widget.instance, OMNI_VIEW_BAR) }
        var step = omni_render_step_stats()
        XCTAssertEqual(omni_instance_step_update(
            widget.instance, OMNI_VIEW_BAR, ShellRenderTestBudget.unlimited, &step, nil, 0
        ), OMNI_OK, name)
        return step
    }

    private func workspaceWithFocusedWindow(_ focused: Bool) -> ShellBarWorkspace {
        let window = ShellBarWindow(id: "window", title: "Window", focused: focused, hidden: false)
        let windows = [window]
        let item = ShellBarItem(
            id: window.id, bundle: "", name: window.title, focused: focused,
            count: windows.count, hidden: windows.count(where: \.hidden), windows: windows
        )
        return ShellBarWorkspace(id: "workspace", name: "Workspace", focused: true, windows: [item])
    }

    func testBundledWidgetsRenderWithMissingDataAndIslandLayouts() throws {
        let full = try fullData()
        let essentials = full.filter { Self.essentials.contains($0.0) }
        for name in Self.names {
            try render(name, data: essentials)
        }
        for island in [WorkspaceBarIslandSlice.active, .secondary] {
            for vertical in [false, true] {
                let data = try fullData(island: island, vertical: vertical)
                for name in ["workspaces", "scratchpads", "omniwm", "system-stats", "hidden-bar"] {
                    try render(name, data: data)
                }
            }
        }
    }

    func testWidgetVariantsRenderNativelyAndAsCapsules() throws {
        for capsule in [false, true] {
            for vertical in [false, true] {
                let data = try fullData(vertical: vertical, capsule: capsule)
                for indicator in ["pills", "underline", "dots", "numbers", "minimal"] {
                    try render("workspaces", data: data + [("settings", value { writer in
                        writer.map(1)
                        writer.key("indicator")
                        writer.string(indicator)
                    })])
                }
                for variant in ["meters", "gauge", "graph"] {
                    try render("stats", data: data + [("settings", value { writer in
                        writer.map(1)
                        writer.key("variant")
                        writer.string(variant)
                    })])
                }
                for name in Self.names {
                    try render(name, data: data)
                }
            }
        }
        let unknownZone = try fullData() + [("settings", value { writer in
            writer.map(1)
            writer.key("zones")
            writer.array(1)
            writer.map(2)
            writer.key("label")
            writer.string("Nowhere")
            writer.key("zone")
            writer.string("Mars/Olympus")
        })]
        try render("world-clock", data: unknownZone)
    }

    func testStyleWidgetsRenderAndKeepTheirDefaultsBehaviour() throws {
        let variants = try [fullData(), fullData().filter { (Self.essentials + ["hiddenBar"]).contains($0.0) }]
            + [WorkspaceBarIslandSlice.active, .secondary].flatMap { island in
                try [false, true].map { try fullData(island: island, vertical: $0) }
            }
        for style in try ShellStyleFixture.names() {
            let widgets = try ShellStyleFixture.source(style).appendingPathComponent("widgets")
            guard FileManager.default.fileExists(atPath: widgets.path) else { continue }
            var problems: [String] = []
            let config = try XCTUnwrap(ShellConfig.load(
                profile: style,
                shellDirectory: Self.styleShell,
                problems: &problems
            ))
            XCTAssertEqual(problems, [], style)
            for name in try FileManager.default.contentsOfDirectory(atPath: widgets.path) {
                let folder = widgets.appendingPathComponent(name)
                let entry = folder.appendingPathComponent("init.luau")
                guard FileManager.default.fileExists(atPath: entry.path) else {
                    XCTAssertTrue(
                        FileManager.default
                            .fileExists(atPath: folder.appendingPathComponent("component.luau").path)
                    )
                    continue
                }
                let source = try String(contentsOf: entry, encoding: .utf8)
                if config.island?.root == name {
                    XCTAssertEqual(
                        config.widget(name),
                        Self.styleShell.appendingPathComponent("\(style)/widgets/\(name)/init.luau")
                    )
                    continue
                }
                for data in variants {
                    try renderStyle(style, widget: name, data: data)
                }
                guard let original = ShellConfig.bundledWidget(name) else { continue }
                XCTAssertEqual(
                    Self.declarations(source),
                    try Self.declarations(String(contentsOf: original, encoding: .utf8)),
                    "\(style)/\(name)"
                )
            }
        }
    }

    func testDefaultWidgetsFitTheBarAndRenderEveryPopoutInBothAppearances() throws {
        let defaults = try XCTUnwrap(ShellDefaults.bundled)
        let widgets = try FileManager.default
            .contentsOfDirectory(atPath: defaults.appendingPathComponent("widgets").path)
        let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        for dark in [false, true] {
            let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false), windowIcon: { _ in finder })
            resources.palette.refresh(
                theme: .native,
                appearance: try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            )
            for vertical in [false, true] {
                let data = try fullData(vertical: vertical) {
                    $0.style.height = 32
                    $0.style.backgrounds = false
                    $0.style.position = vertical ? "left" : "belowMenuBar"
                }
                for widget in widgets {
                    try renderStyle("default", widget: widget, data: data, capture: { view, bytes, text in
                        let surface = ShellWidgetSurface(
                            scale: 2,
                            resources: resources,
                            directories: [defaults]
                        )
                        XCTAssertTrue(surface.apply(bytes, text: text), widget)
                        let size = surface.size
                        let kind = view == OMNI_VIEW_BAR ? "bar" : "popout"
                        let direction = vertical ? "vertical" : "horizontal"
                        let name = "default-\(widget)-\(kind)-\(direction)-\(dark ? "dark" : "light")"
                        XCTAssertTrue(size.width.isFinite && size.height.isFinite, name)
                        XCTAssertGreaterThanOrEqual(size.width, 0, name)
                        XCTAssertGreaterThanOrEqual(size.height, 0, name)
                        if view == OMNI_VIEW_BAR {
                            XCTAssertLessThanOrEqual(vertical ? size.width : size.height, 32, name)
                        }
                        if size.width > 0, size.height > 0,
                           let directory = ProcessInfo.processInfo.environment["OMNIWM_SHELL_SNAPSHOTS"]
                        {
                            try Self.writeSnapshot(surface, name: name, dark: dark, directory: directory)
                        }
                    })
                }
            }
        }
    }

    static func writeSnapshot(
        _ surface: ShellWidgetSurface,
        name: String,
        dark: Bool,
        directory: String,
        background: CGColor? = nil
    ) throws {
        ShellLayerScene.engineQueue.sync {}
        let inset: CGFloat = 12
        let size = surface.size
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(ceil((size.width + inset * 2) * 2)),
            height: Int(ceil((size.height + inset * 2) * 2)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(background ?? CGColor(gray: dark ? 0.12 : 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(context.width), height: CGFloat(context.height)))
        context.translateBy(x: inset * 2, y: CGFloat(context.height) - inset * 2)
        context.scaleBy(x: 2, y: -2)
        try XCTUnwrap(surface.view.layer).render(in: context)
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            folder.appendingPathComponent(name + ".png") as CFURL, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination), name)
    }

    func writeAppearanceSnapshots(_ bytes: [UInt8], text: ShellTextStore, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["OMNIWM_SHELL_SNAPSHOTS"] else { return }
        for dark in [false, true] {
            let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false))
            resources.palette.refresh(
                theme: .native,
                appearance: try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            )
            let surface = ShellWidgetSurface(scale: 2, resources: resources, directories: [])
            XCTAssertTrue(surface.apply(bytes, text: text), name)
            try Self.writeSnapshot(
                surface,
                name: "\(name)-\(dark ? "dark" : "light")",
                dark: dark,
                directory: directory
            )
        }
    }

    func testHiddenBarStripLeavesItsSurfaceToTheNativeDrawer() throws {
        let data = try fullData { $0.style.height = 32 }
        for style in [ShellDefaults.profile] + (try ShellStyleFixture.names()) {
            try renderStyle(style, widget: "hidden-bar", data: data, inspect: { view, nodes, text in
                guard view == OMNI_VIEW_POPOUT else { return }
                let actions = ["hidden-bar activate com.example.a#0", "hidden-bar activate com.example.b#0"]
                let icons = nodes.filter { actions.contains(text.string($0.action)) }
                XCTAssertEqual(icons.map { text.string($0.action) }, actions, style)
                XCTAssertEqual(icons.map { text.string($0.secondary_action) }, actions, style)
                let root = try XCTUnwrap(nodes.first, style)
                XCTAssertEqual(root.fill, 0, style)
                XCTAssertEqual(root.fill_role, 0, style)
                XCTAssertFalse(nodes.contains { UInt32($0.flags) & OMNI_NODE_MATERIAL_MASK != 0 }, style)
            })
        }
    }

    func testBatteryWidgetsOfferModesSupportedByTheActiveProfile() throws {
        let base = try fullData().filter { $0.0 != "power" }
        for highPower in [false, true] {
            let power = ShellPower(source: "battery", mode: .low, supportsHighPower: highPower)
            let data = base + [("power", value { power.write(into: &$0) })]
            for widget in ["battery", "battery-details", "battery-wifi"] {
                try renderStyle("default", widget: widget, data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_POPOUT else { return }
                    let commands = nodes.map { text.string($0.action) }
                    XCTAssertTrue(commands.contains("battery mode automatic"))
                    XCTAssertTrue(commands.contains("battery mode low"))
                    XCTAssertEqual(commands.contains("battery mode high"), highPower)
                    for mode in commands where mode.hasPrefix("battery mode ") {
                        XCTAssertNotNil(ShellAction(mode))
                    }
                })
            }
        }
    }

    func testBatteryPowerCurvesSitBehindThePowerControlsAcrossStyles() throws {
        let power = ShellPower(mode: .high, supportsHighPower: true)
        let data = try fullData().filter { $0.0 != "power" } + [("power", value { power.write(into: &$0) })]
        for style in [ShellDefaults.profile] + (try ShellStyleFixture.names()) {
            for widget in ["battery", "battery-wifi"] {
                try renderStyle(style, widget: widget, data: data, inspect: { view, nodes, text in
                    guard view == OMNI_VIEW_POPOUT else { return }
                    let label = style + "/" + widget
                    let curves = try XCTUnwrap(
                        nodes.firstIndex { text.string($0.text) == "battery-power-curves.metal" },
                        label
                    )
                    let controls = try XCTUnwrap(
                        nodes.firstIndex { text.string($0.action) == "battery mode high" },
                        label
                    )
                    XCTAssertLessThan(curves, controls, label)
                })
            }
        }
    }

    func testBatteryWiFiGaugeReflectsPowerAndSignalIndependently() throws {
        let base = try fullData().filter { !["battery", "power", "wifi", "connection"].contains($0.0) }
        let cases: [(Double?, String, ShellWiFi?, Bool, String, ShellRole?, Int)] = [
            (20, "battery", ShellWiFi(power: true, connected: true, rssi: -66), false, "wifi", .error, 3),
            (80, "ac", ShellWiFi(), false, "wifi.slash", .success, 0),
            (54, "battery", ShellWiFi(power: true), false, "wifi", .foreground, 0),
            (nil, "", nil, true, "network", nil, 4)
        ]
        for (level, source, wifi, wired, symbol, ring, dots) in cases {
            var data = base
            if let level {
                data.append(("battery", value { $0.number(level) }))
                data.append(("power", value { ShellPower(source: source).write(into: &$0) }))
            }
            if let wifi { data.append(("wifi", value { wifi.write(into: &$0) })) }
            if wired {
                data.append((
                    "connection",
                    value { ShellConnection(kind: "ethernet", interface: "en0").write(into: &$0) }
                ))
            }
            try renderStyle("default", widget: "battery-wifi", data: data, inspect: { view, nodes, text in
                guard view == OMNI_VIEW_BAR else { return }
                XCTAssertTrue(nodes.contains { text.string($0.text) == symbol })
                let lit = UInt16(ShellRole.foreground.rawValue + 1) | 0xFF00
                XCTAssertEqual(nodes.filter { $0.fill_role == lit }.count, dots)
                let strokes = nodes.filter { $0.stroke_width > 0 && $0.stroke_role >> 8 == 255 }
                XCTAssertEqual(strokes.map { Int($0.stroke_role & 0xFF) - 1 }, ring.map { [$0.rawValue] } ?? [])
            })
        }
    }

    func testBatteryWiFiGaugeUsesCenteredNetworkIconsAndKeepsTheSignalDots() throws {
        let base = try fullData { $0.style.height = 32 }
            .filter { !["battery", "power", "wifi", "connection"].contains($0.0) }
        var paths: [String: String] = [:]
        for ssid in ["eduroam", "MWireless", "627-TKD house", "bigshot3", "Bigshot"] {
            var data = base
            data.append(("battery", value { $0.number(60) }))
            data.append(("wifi", value {
                ShellWiFi(power: true, connected: true, ssid: ssid, rssi: -66).write(into: &$0)
            }))
            data.append(("connection", value {
                ShellConnection(kind: "wifi", interface: "en0", expensive: true).write(into: &$0)
            }))
            try renderStyle("default", widget: "battery-wifi", data: data, inspect: { view, nodes, text in
                guard view == OMNI_VIEW_BAR else { return }
                let icons = nodes.filter {
                    $0.kind == ElementKind.path.rawValue && $0.width < 22
                }
                XCTAssertEqual(icons.count, 1, ssid)
                let icon = try XCTUnwrap(icons.first, ssid)
                XCTAssertEqual(icon.width, 22 * 0.46, accuracy: 0.001, ssid)
                XCTAssertEqual(icon.height, icon.width, accuracy: 0.001, ssid)
                XCTAssertEqual(icon.dx, 0, ssid)
                XCTAssertEqual(icon.dy, 0, ssid)
                let path = text.string(icon.text)
                XCTAssertNotNil(ShellPath.parse(path), ssid)
                paths[ssid] = path

                let lit = UInt16(ShellRole.foreground.rawValue + 1) | 0xFF00
                let dots = nodes.filter { $0.kind == ElementKind.box.rawValue && abs($0.width - 2.2) < 0.001 }
                XCTAssertEqual(dots.count, 4, ssid)
                XCTAssertEqual(dots.filter { $0.fill_role == lit }.count, 3, ssid)
                XCTAssertTrue(dots.allSatisfy { $0.dy < 0 }, ssid)
                XCTAssertFalse(nodes.contains { text.string($0.text) == "wifi" }, ssid)
            })
        }
        XCTAssertEqual(Set(paths.values).count, 4)
        XCTAssertEqual(paths["bigshot3"], paths["Bigshot"])
    }

    func testDefaultPopoutsUseOneNativeGlassSurfaceWithFullAndMissingData() throws {
        let full = try fullData { $0.style.height = 32 }
        let variants = [full, full.filter { (Self.essentials + ["hiddenBar"]).contains($0.0) }]
        let widgets = [
            "battery-wifi", "battery-details", "bluetooth", "calendar", "control-center", "hidden-bar-menu",
            "input-source", "media", "stats", "system-stats", "volume", "weather", "world-clock", "wifi",
            "wifi-networks"
        ]
        for widget in widgets {
            for (index, data) in variants.enumerated() {
                try renderStyle("default", widget: widget, data: data, inspect: { view, nodes, _ in
                    guard view == OMNI_VIEW_POPOUT else { return }
                    let empty = nodes.isEmpty || nodes.count == 1 && nodes[0].width == 0 && nodes[0].height == 0
                    if empty {
                        XCTAssertTrue([
                            "battery-wifi", "battery-details", "bluetooth", "calendar", "input-source", "weather", "wifi", "system-stats",
                            "world-clock"
                        ].contains(widget) || ["media", "wifi-networks"].contains(widget) && index == 1, widget)
                        for node in nodes {
                            XCTAssertEqual(node.text, 0, widget)
                            XCTAssertEqual(node.action, 0, widget)
                            XCTAssertEqual(node.fill, 0, widget)
                            XCTAssertEqual(node.fill_role, 0, widget)
                            XCTAssertEqual(node.flags, 0, widget)
                        }
                        return
                    }
                    let root = try XCTUnwrap(nodes.first, widget)
                    let glass = OMNI_MATERIAL_GLASS << OMNI_NODE_MATERIAL_SHIFT
                    XCTAssertEqual(UInt32(root.flags) & OMNI_NODE_MATERIAL_MASK, glass, widget)
                    XCTAssertEqual(root.fill, 0, widget)
                    XCTAssertEqual(root.fill_role, 0, widget)
                    XCTAssertEqual(
                        nodes.filter { UInt32($0.flags) & OMNI_NODE_MATERIAL_MASK == glass }.count,
                        1,
                        widget
                    )
                })
            }
        }
    }

    func testHotspotIconAppearsInStyledWiFiWidgetsAndControlCenter() throws {
        let data = try fullData().filter { !["connection", "wifi"].contains($0.0) } + [
            ("connection", value { ShellConnection(kind: "wifi", interface: "en0", expensive: true).write(into: &$0) }),
            ("wifi", value { ShellWiFi(power: true, connected: true, rssi: -65).write(into: &$0) })
        ]
        let cases = [
            ("wayline", "wifi", OMNI_VIEW_BAR, "personalhotspot"),
            ("nocturne", "wifi", OMNI_VIEW_BAR, "personalhotspot"),
            ("celestial", "wifi", OMNI_VIEW_BAR, "link"),
            ("celestial", "status", OMNI_VIEW_BAR, "link"),
            ("default", "control-center", OMNI_VIEW_POPOUT, "personalhotspot")
        ]
        for (style, widget, targetView, symbol) in cases {
            try renderStyle(style, widget: widget, data: data, inspect: { view, nodes, text in
                guard view == targetView else { return }
                XCTAssertTrue(nodes.contains { text.string($0.text) == symbol }, "\(style) \(widget)")
            })
        }
    }

    func testWiFiNetworksPopoutScrollsInsteadOfOutgrowingAShortDisplay() throws {
        let networks = { (prefix: String, known: Bool) in
            (1 ... 12).map { index in
                ShellWiFiNetwork(
                    id: ShellWiFiNetwork.id(Data("\(prefix) \(index)".utf8)), ssid: "\(prefix) \(index)",
                    rssi: -40 - index, security: "WPA2 Personal", secured: true, known: known
                )
            }
        }
        let data = try fullData { $0.style.height = 32 }.map { key, bytes in
            key == "wifiNetworks"
                ? (key, value {
                    ShellWiFiNetworks(known: networks("Known", true), other: networks("Other", false))
                        .write(into: &$0)
                })
                : (key, bytes)
        }
        var rendered = false
        try renderStyle("default", widget: "wifi-networks", data: data, inspect: { view, nodes, _ in
            guard view == OMNI_VIEW_POPOUT else { return }
            let root = try XCTUnwrap(nodes.first)
            XCTAssertLessThanOrEqual(root.height, 700)
            XCTAssertTrue(nodes.contains { UInt32($0.flags) & OMNI_NODE_SCROLL != 0 })
            rendered = true
        })
        XCTAssertTrue(rendered)
    }

    func testDefaultControlCenterTabsRenderWithFullAndMissingDataAndUnknownTabsShowOverview() throws {
        let full = try fullData { $0.style.height = 32 }
        let variants = [full, full.filter { Self.essentials.contains($0.0) }]
        let tabs = [
            ("overview", "Control Center"), ("audio", "Audio"), ("displays", "Displays"), ("media", "Media"),
            ("calendar", "Calendar"), ("weather", "Weather"), ("system", "System"), ("apps", "Control Center"), ("unknown", "Control Center")
        ]
        for (index, data) in variants.enumerated() {
            for (tab, title) in tabs {
                let settings = value { writer in
                    writer.map(1)
                    writer.key("tab")
                    writer.string(tab)
                }
                try renderStyle(
                    "default",
                    widget: "control-center",
                    data: data + [("settings", settings)],
                    capture: { view, bytes, text in
                        guard view == OMNI_VIEW_POPOUT else { return }
                        try self.writeAppearanceSnapshots(
                            bytes, text: text,
                            name: "default-control-center-\(tab)-\(index == 0 ? "full" : "missing")"
                        )
                    },
                    inspect: { view, nodes, text in
                        guard view == OMNI_VIEW_POPOUT else { return }
                        let heading = try XCTUnwrap(nodes.first { $0.text != 0 }, tab)
                        XCTAssertEqual(text.string(heading.text), title, tab)
                        let menuBarButton = try XCTUnwrap(nodes.first { text.string($0.action) == "menu-bar show" })
                        XCTAssertEqual(text.string(menuBarButton.help), "Menu Bar Apps")
                        XCTAssertEqual(ShellAction(text.string(menuBarButton.action)), .wm(.showNativeMenuBar))
                        let root = try XCTUnwrap(nodes.first, tab)
                        XCTAssertEqual(
                            UInt32(root.flags) & OMNI_NODE_MATERIAL_MASK,
                            OMNI_MATERIAL_GLASS << OMNI_NODE_MATERIAL_SHIFT,
                            tab
                        )
                    }
                )
            }
        }
    }

    func testControlCenterShowsLogoLightBelowDarkModeWhenAvailable() throws {
        let base = try fullData().filter { Self.essentials.contains($0.0) }
        for enabled in [nil, false, true] as [Bool?] {
            let logoData = enabled.map { enabled in [("logoLight", value { $0.bool(enabled) })] } ?? []
            try renderStyle("default", widget: "control-center", data: base + logoData, inspect: { view, nodes, text in
                guard view == OMNI_VIEW_POPOUT else { return }
                let labels = nodes.map { text.string($0.text) }
                let logo = labels.firstIndex(of: "Apple Logo Light")
                let hasToggle = nodes.contains { text.string($0.action) == "logo-light toggle" }
                XCTAssertEqual(hasToggle, enabled != nil)
                guard let enabled else {
                    XCTAssertNil(logo)
                    return
                }
                let logoIndex = try XCTUnwrap(logo)
                let darkMode = try XCTUnwrap(labels.firstIndex(of: "Dark Mode"))
                XCTAssertLessThan(darkMode, logoIndex)
                let status = labels.dropFirst(logoIndex + 1).first { !$0.isEmpty }
                XCTAssertEqual(status, enabled ? "On" : "Off")
            })
        }
    }

    func testSystemStatsVariantsKeepReadableGaugeTextAndRenderWithMissingData() throws {
        let full = try fullData { $0.style.height = 32 }
        let variants = [full, full.filter { Self.essentials.contains($0.0) }]
        for (index, data) in variants.enumerated() {
            for variant in ["meters", "gauge", "graph"] {
                let settings = value { writer in
                    writer.map(1)
                    writer.key("variant")
                    writer.string(variant)
                }
                try renderStyle(
                    "default", widget: "stats", data: data + [("settings", settings)],
                    capture: { view, bytes, text in
                        let kind = view == OMNI_VIEW_BAR ? "bar" : "popout"
                        try self.writeAppearanceSnapshots(
                            bytes, text: text,
                            name: "default-stats-\(variant)-\(kind)-\(index == 0 ? "full" : "missing")"
                        )
                    },
                    inspect: { view, nodes, text in
                        guard view == OMNI_VIEW_BAR, variant == "gauge" else { return }
                        for value in ["42", "91"] {
                            let reading = try XCTUnwrap(nodes.first { text.string($0.text) == value })
                            XCTAssertEqual(reading.text_size, 1000)
                        }
                    }
                )
            }
        }
    }

    func testCelestialDashboardTabsRenderWithFullAndMissingData() throws {
        let library = ShellStyleFixture.directory.appendingPathComponent("celestial/lib")
        let defaults = try XCTUnwrap(ShellDefaults.bundled).appendingPathComponent("lib")
        var seen: Set<String> = []
        let modules = try [library, defaults].flatMap { directory in
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted().filter {
                $0.hasSuffix(".luau") && seen.insert($0).inserted
            }.map {
                try ("celestial/lib/\($0)", String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8))
            }
        }
        let full = try fullData()
        for pane in ["dash", "mediatab", "performance", "weathertab"] {
            let source = """
            local pane = require("../lib/\(pane)")
            function render(ctx)
                return ui.box{ w = 0, h = 0 }
            end
            function popout(ctx)
                local weather = ctx.data.weather
                if weather and (weather.days[1].code ~= 61 or weather.hours[1].code ~= 3) then
                    error("forecast codes")
                end
                return pane.tab(ctx)
            end
            """
            for data in [full, full.filter { Self.essentials.contains($0.0) }] {
                try render(
                    "celestial/\(pane)",
                    source: source,
                    chunk: "@celestial/widgets/tabs/init.luau",
                    modules: modules,
                    data: data
                )
            }
        }
    }

    func testCelestialLibrariesBuildMorphableShapesAndGeometry() throws {
        let library = ShellStyleFixture.directory.appendingPathComponent("celestial/lib")
        let vm = try XCTUnwrap(ShellVM.make(memoryLimit: 8 << 20))
        defer { _ = omni_vm_destroy(vm) }
        for file in try FileManager.default.contentsOfDirectory(atPath: library.path) {
            let source = try String(contentsOf: library.appendingPathComponent(file), encoding: .utf8)
            let path = "celestial/lib/\(file)"
            XCTAssertEqual(omni_vm_add_module(vm, path, path.utf8.count, source, source.utf8.count), OMNI_OK)
        }
        let source = """
        local shapes = require("../lib/shapes")
        local geometry = require("../lib/geometry")
        local icons = require("../lib/icons")
        local surface = require("../lib/surface")
        local function check(condition, message)
            if not condition then error(message) end
        end
        function render(ctx)
            check(#shapes.names == 35, "35 shapes")
            for _, name in shapes.names do
                for _, rotation in { 0, 37 } do
                    local _, curves = string.gsub(shapes.path(name, rotation), "C ", "")
                    check(curves == 72, name .. " has " .. curves .. " curves")
                end
            end
            check(math.abs(shapes.radius("Circle", 123) - 0.5) < 0.002, "circle radius")
            check(shapes.radius("Cookie12Sided", 0) > shapes.radius("Cookie12Sided", 15), "cookie lobes")
            local gauge = geometry.gauge(100, 8, 0.25, 135, 270)
            check(gauge.value ~= nil and gauge.track ~= nil and gauge.dot ~= nil, "gauge parts")
            check(geometry.gauge(100, 8, 0).value == nil, "empty gauge")
            check(geometry.sparkline({ 1 }, 10, 10, 1) == nil, "one sample")
            check(icons.weather(2, false) == "partly_cloudy_night", "night weather")
            check(icons.wifi(-40, true) == "network_wifi_locked", "wifi")
            check(icons.battery(0.5, true) == "battery_charging_60", "battery")
            check(icons.volume(0, true) == "no_sound", "volume")
            return ui.stack{
                ui.path{ d = shapes.path("Gem"), viewBox = shapes.viewBox, w = 40, h = 40 },
                ui.path{ d = geometry.wavyRing(100, 40, 3, 8), w = 100, h = 100 },
                ui.path{ d = geometry.wavyLine(200, 10, 20, 3), w = 200, h = 10 },
                ui.path{ d = geometry.drawer(400, 300, 20, 28), w = 440, h = 300 },
                ui.path{ d = geometry.sector(50, 50, 50, -90, 120), w = 100, h = 100 },
                ui.path{ d = geometry.sparkline({ 1, 3, 2, 5 }, 100, 40, 5, true), w = 100, h = 40 },
                surface.button("play_arrow", "filled", { onClick = "media toggle" }),
            }
        end
        """
        var error = [CChar](repeating: 0, count: 512)
        XCTAssertEqual(
            omni_vm_load(
                vm,
                "@celestial/widgets/check/init.luau",
                source,
                source.utf8.count,
                100_000_000,
                &error,
                error.count
            ),
            OMNI_OK,
            message(error)
        )
        let instance = try XCTUnwrap(omni_instance_create(vm))
        defer { omni_instance_destroy(instance) }
        var stats = omni_render_stats()
        XCTAssertEqual(
            omni_instance_render(instance, OMNI_VIEW_BAR, 500_000_000, &stats, &error, error.count),
            OMNI_OK,
            message(error)
        )
    }

    private static func declarations(_ source: String) -> [String] {
        source.split(separator: "\n").filter {
            $0.hasPrefix("function popout") || $0.hasPrefix("function trigger") || $0.hasPrefix("spanIslands =")
                || $0.hasPrefix("interval =")
        }.map { $0.hasPrefix("function") ? String($0.prefix { $0 != "(" }) : String($0) }
    }
}
