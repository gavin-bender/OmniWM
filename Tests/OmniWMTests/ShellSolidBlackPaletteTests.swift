// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import OmniWMShellCore
import XCTest

@MainActor
final class ShellSolidBlackPaletteTests: XCTestCase {
    func testSolidBlackBarsDrawWithTheDarkPaletteAndFollowTheSettingLive() throws {
        let source = SolidBlackBarSource()
        let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false))
        let host = ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: resources,
            world: { ShellWorldData() }, vars: { [:] }, bars: { source.bars }, onLayoutChange: {},
            onCommand: { _, _ in }, onMenu: { _ in }, onPreview: { _ in }, onDrag: { _ in },
            onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
        host.config.trailing = ["clock"]
        let key = ShellBarKey(monitor: Monitor.ID(displayId: 92201))
        let clock = ShellWidgetHost.WidgetState(name: "clock", sourceURL: URL(fileURLWithPath: "/tmp/clock/init.luau"))
        clock.instances = [key: ShellWidgetHost.InstanceState()]
        host.widgets = [clock.name: clock]

        source.bars = [key: bar(solidBlack: true)]
        host.updateBars()
        XCTAssertNotNil(host.surfaceView(widget: clock.name, key: key, scale: 1))
        let surface = try XCTUnwrap(clock.instances[key]?.surface)
        XCTAssertTrue(surface.palette === resources.darkPalette)

        source.bars = [key: bar(solidBlack: false)]
        host.updateBars()
        XCTAssertTrue(clock.instances[key]?.surface === surface)
        XCTAssertTrue(surface.palette === resources.palette)

        source.bars[key]?.style.transparent = true
        host.updateBars()
        host.setWallpaperContrast([key: false])
        XCTAssertTrue(surface.palette === resources.lightPalette)
        host.setWallpaperContrast([key: true])
        XCTAssertTrue(surface.palette === resources.darkPalette)
        host.setWallpaperContrast([:])
        XCTAssertTrue(surface.palette === resources.palette)

        host.config.themeName = "everforest"
        host.config.desktopThemeName = "everforest"
        for dark in [false, true] {
            host.setWallpaperContrast([key: dark])
            XCTAssertEqual(surface.palette.barContrast, dark ? .dark : .light)
        }
        host.config.themeName = ShellWallpaperPalette.themeName
        host.config.desktopThemeName = nil
        host.setWallpaperContrast([key: false])
        XCTAssertTrue(surface.palette === resources.lightPalette)

        source.bars = [key: bar(solidBlack: true)]
        host.updateBars()
        XCTAssertTrue(surface.palette === resources.darkPalette)
    }

    func testBarsUnderADarkMenuBarDrawWithTheDarkPalette() {
        let host = ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)),
            world: { ShellWorldData() }, vars: { [:] }, bars: { [:] }, onLayoutChange: {},
            onCommand: { _, _ in }, onMenu: { _ in }, onPreview: { _ in }, onDrag: { _ in },
            onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
        let key = ShellBarKey(monitor: Monitor.ID(displayId: 92203))
        var data = ShellBarData()
        host.bars = [key: data]
        XCTAssertTrue(host.palette(for: key) === host.resources.palette)

        data.style.dark = true
        host.bars = [key: data]
        XCTAssertTrue(host.palette(for: key) === host.resources.darkPalette)
    }

    func testIslandPlacementKeepsTheAppPaletteUnderASolidBlackBar() {
        let host = ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)),
            world: { ShellWorldData() }, vars: { [:] }, bars: { [:] }, onLayoutChange: {},
            onCommand: { _, _ in }, onMenu: { _ in }, onPreview: { _ in }, onDrag: { _ in },
            onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
        let island = ShellBarKey(monitor: Monitor.ID(displayId: 92202), placement: .island)
        host.bars = [island: bar(solidBlack: true)]
        XCTAssertTrue(host.palette(for: island) === host.resources.palette)
    }

    func testLightAppearanceChoosesOppositeInksForForestAndSkyOnOneDisplay() throws {
        let previous = NSApplication.shared.appearance
        NSApplication.shared.appearance = ShellPalette.lightAppearance
        defer { NSApplication.shared.appearance = previous }
        let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false))
        let host = ShellWidgetHost(
            configDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            resources: resources, world: { ShellWorldData() }, vars: { [:] }, bars: { [:] }, onLayoutChange: {},
            onCommand: { _, _ in }, onMenu: { _ in }, onPreview: { _ in }, onDrag: { _ in },
            onPopoutChange: {}, onTitleDemandChange: { _ in }
        )
        host.config = ShellConfig().previewPalette(named: "everforest")
        host.config.desktopThemeName = "everforest"
        resources.refreshPalettes(theme: host.config.theme)
        let shared = resources.transparentBarPalette
        let contrast = try XCTUnwrap(shared.barContrast)
        let key = ShellBarKey(monitor: .init(displayId: 92203))
        host.bars[key] = ShellBarData()
        host.bars[key]?.style.transparent = true
        func surface(_ name: String) throws -> ShellWidgetSurface {
            let widget = ShellWidgetHost.WidgetState(
                name: name,
                sourceURL: URL(fileURLWithPath: "/tmp/\(name)/init.luau")
            )
            widget.instances[key] = ShellWidgetHost.InstanceState()
            host.widgets[name] = widget
            XCTAssertNotNil(host.surfaceView(widget: name, key: key, scale: 1))
            return try XCTUnwrap(widget.instances[key]?.surface)
        }
        let clock = try surface("clock")
        let volume = try surface("volume")

        let forest = ShellRGBA(red: 0.04, green: 0.14, blue: 0.10)
        let sky = ShellRGBA(red: 1, green: 1, blue: 1)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(forest.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(sky.cgColor)
        context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        context.fill(CGRect(x: 24, y: 0, width: 20, height: 100)) // Light through a gap in the leaves.
        let image = try XCTUnwrap(context.makeImage())
        let screen = CGRect(x: -400, y: 10, width: 200, height: 100)
        let bar = CGRect(x: screen.minX, y: screen.maxY - 24, width: 200, height: 24)
        let left = CGRect(x: bar.minX + 8, y: bar.minY + 4, width: 72, height: 16)
        let right = left.offsetBy(dx: 100, dy: 0)
        let samples = WorkspaceBarWallpaperSamples()
        func sample(clock: CGRect, volume: CGRect, opacity: Double) -> WorkspaceBarWallpaperSamples.Sample {
            let layout = WorkspaceBarWallpaperSamples.Layout(
                screen: screen, frame: bar, position: .overlappingMenuBar, contrast: contrast, opacity: opacity,
                widgets: ["clock": clock, "volume": volume]
            )
            return samples.sample(layout, image: image, key: key)
        }
        let normal = sample(clock: left, volume: right, opacity: 0.2)
        XCTAssertEqual(normal.panelDark, true)
        XCTAssertEqual(normal.widgetDark, ["clock": true, "volume": false])
        let strong = sample(clock: left, volume: right, opacity: 1)
        XCTAssertEqual(strong.widgetDark["clock"], true)
        XCTAssertEqual(strong.widgetDark["volume"], true)

        host.setWallpaperContrast([:], widgets: [key: normal.widgetDark])
        let paleInk = ShellRGBA(clock.palette.color(.clear, default: .foreground))
        let darkInk = ShellRGBA(volume.palette.color(.clear, default: .foreground))
        XCTAssertGreaterThan(paleInk.luminance, darkInk.luminance)
        for role in [ShellRole.foreground, .secondaryForeground] {
            let label = ShellRGBA(clock.palette.color(.clear, default: role))
            XCTAssertEqual(label.luminance, 1, accuracy: 0.001)
            XCTAssertEqual(label.alpha, 1)
        }
        let stops = ShellBarContrast.gradientStops(opacity: 0.2)
        XCTAssertEqual(stops.map(\.location), [0, 1])
        XCTAssertEqual(stops[0].color.alpha, 0.2, accuracy: 0.001)
        XCTAssertEqual(stops[1].color.alpha, 0)
        XCTAssertEqual(WorkspaceBarPosition.overlappingMenuBar.gradientStart, .top)
        XCTAssertEqual(WorkspaceBarPosition.overlappingMenuBar.gradientEnd, .bottom)
        let shade = ShellRGBA(stops[0].color)
        let shadedForest = forest.mixed(with: shade, shade.alpha / 2)
        let shadedSky = sky.mixed(with: shade, shade.alpha / 2)
        for role in [ShellRole.foreground, .secondaryForeground] {
            let overForest = ShellRGBA(clock.palette.color(.clear, default: role))
            let overSky = ShellRGBA(volume.palette.color(.clear, default: role))
            XCTAssertGreaterThanOrEqual(overForest.contrast(shadedForest), ShellRGBA.readableTextContrast)
            XCTAssertGreaterThanOrEqual(overSky.contrast(shadedSky), ShellRGBA.readableTextContrast)
        }
        for palette in [clock.palette, volume.palette] {
            XCTAssertEqual(palette.color(.clear, default: .background), shared.color(.clear, default: .background))
            XCTAssertEqual(palette.barContrast, palette === clock.palette ? .dark : .light)
        }

        let moved = sample(clock: right, volume: left, opacity: 0.2)
        host.setWallpaperContrast([:], widgets: [key: moved.widgetDark])
        XCTAssertEqual(ShellRGBA(clock.palette.color(.clear, default: .foreground)), darkInk)
        XCTAssertEqual(ShellRGBA(volume.palette.color(.clear, default: .foreground)), paleInk)
        host.setWallpaperContrast([:])
        XCTAssertEqual(clock.palette.barContrast, .dark)
        XCTAssertEqual(volume.palette.barContrast, .dark)
    }

    func testDarkPaletteForegroundIsReadableOnBlackWhileTheAppIsLight() throws {
        let previous = NSApplication.shared.appearance
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        defer { NSApplication.shared.appearance = previous }
        let resources = ShellResources(motion: MotionPolicy(animationsEnabled: false))
        let black = ShellRGBA(CGColor(gray: 0, alpha: 1))
        for role in [ShellRole.foreground, .secondaryForeground] {
            let color = ShellRGBA(resources.darkPalette.color(Color(packed: 0), default: role))
            XCTAssertGreaterThanOrEqual(color.contrast(black), ShellRGBA.readableTextContrast, "\(role)")
        }
    }

    func testTransparentBarInksRemainReadableOnTheThemeGroundAndUseBlackGlyphShadows() throws {
        let sources = try ShellStyleFixture.themes()
        XCTAssertTrue(sources.contains { $0.source.lastPathComponent == "everforest.luau" })
        let roles: [ShellRole] = [
            .foreground, .secondaryForeground, .mutedForeground, .accent, .success, .warning, .error
        ]
        for (_, source) in sources {
            let name = source.deletingPathExtension().lastPathComponent
            guard case let .record(values) = try ShellLuauDocument.load(at: source).value else {
                XCTFail("Expected a theme table in \(source.lastPathComponent)")
                continue
            }
            var problems: [String] = []
            let theme = ShellTheme(values: values, name: name, problems: &problems)
            XCTAssertEqual(problems, [], name)
            for appearance in [ShellPalette.lightAppearance, ShellPalette.darkAppearance] {
                let palette = ShellPalette(theme: theme, appearance: appearance, forTransparentBar: true)
                let contrast = try XCTUnwrap(palette.barContrast)
                let ground = ShellRGBA(palette.color(.clear, default: .background))
                let shadow = ShellRGBA(ShellBarContrast.glyphShadow)
                XCTAssertEqual(shadow.luminance, 0)
                XCTAssertGreaterThan(shadow.alpha, 0)
                for role in roles {
                    let ink = ShellRGBA(palette.color(.clear, default: role))
                    let painted = ground.mixed(with: ink, ink.alpha)
                    XCTAssertGreaterThanOrEqual(
                        painted.contrast(ground), ShellRGBA.readableTextContrast, "\(name) \(appearance.name) \(role)"
                    )
                    if contrast == .dark {
                        XCTAssertGreaterThanOrEqual(painted.contrast(shadow), ShellRGBA.readableTextContrast)
                    }
                }
                let accent = ShellRGBA(palette.color(.clear, default: .accent))
                let selectedLabel = ShellRGBA(palette.color(.clear, default: .accentForeground))
                XCTAssertGreaterThanOrEqual(
                    accent.mixed(with: selectedLabel, selectedLabel.alpha).contrast(accent),
                    ShellRGBA.readableTextContrast, "\(name) \(appearance.name) selected workspace"
                )
            }
        }
    }

    func testTransparentBarCastsShadowsFromTextAndSymbolsOnly() throws {
        let theme = ShellConfig().previewPalette(named: "everforest").theme
        for (appearance, expectsShadow) in [(ShellPalette.lightAppearance, false), (
            ShellPalette.darkAppearance,
            true
        )] {
            let widget = try ShellRenderedWidget(name: "contrast", source: """
            function render()
                return ui.row{ ui.symbol{ name = "speaker.wave.2.fill", size = 16 },
                    ui.text{ text = "56%", color = "secondaryForeground" } }
            end
            """)
            widget.surface.palette = ShellPalette(
                theme: theme,
                appearance: appearance,
                forTransparentBar: true
            )
            widget.render(ShellBarData())
            let layout = widget.surface.layout
            let root = layout.core.rootHandle
            let glyphs = layout.core.elements { _ in true }
                .filter { [.label, .symbol].contains(layout.core.kind(of: $0)) }
            XCTAssertEqual(glyphs.count, 2)
            let scene = widget.surface.scene
            try ShellLayerScene.engineQueue.sync {
                XCTAssertEqual(try XCTUnwrap(scene.layers[root.slot]).shadowOpacity, 0)
                for handle in glyphs {
                    let layer = try XCTUnwrap(scene.layers[handle.slot])
                    if expectsShadow {
                        XCTAssertEqual(layer.shadowRadius, ShellBarContrast.shadowRadius)
                        XCTAssertGreaterThan(layer.shadowOpacity, 0)
                        XCTAssertEqual(ShellRGBA(try XCTUnwrap(layer.shadowColor)).luminance, 0)
                        XCTAssertEqual(layer.shadowOffset, .zero)
                    } else {
                        XCTAssertEqual(layer.shadowOpacity, 0)
                    }
                }
            }
        }
    }

    func testMidtonePrefersLightInkButBrightCreamNeedsNoGradient() throws {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 24)
        let samples = WorkspaceBarWallpaperSamples()
        for (background, dark) in [
            (ShellRGBA(red: 0.60, green: 0.52, blue: 0.68), true),
            (ShellRGBA(red: 1, green: 0.98, blue: 0.92), false)
        ] {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 100, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(background.cgColor)
            context.fill(frame)
            let sample = samples.sample(
                .init(
                    screen: frame,
                    frame: frame,
                    position: .overlappingMenuBar,
                    contrast: .light,
                    opacity: 1,
                    widgets: ["clock": frame]
                ),
                image: try XCTUnwrap(context.makeImage()), key: ShellBarKey(monitor: .init(displayId: 92204))
            )
            XCTAssertEqual(sample.panelDark, dark)
            XCTAssertEqual(sample.widgetDark["clock"], dark)
        }
    }

    func testWallpaperSamplesTheBarOnAnOffsetDisplay() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 90, width: 50, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let screen = CGRect(x: -200, y: 30, width: 200, height: 200)
        let left = CGRect(x: -200, y: 210, width: 100, height: 20)
        XCTAssertEqual(WorkspaceBarManager.wallpaperIsDark(image, behind: left, on: screen), false)
        XCTAssertEqual(
            WorkspaceBarManager.wallpaperIsDark(image, behind: left.offsetBy(dx: 100, dy: 0), on: screen), true
        )
        XCTAssertNil(WorkspaceBarManager.wallpaperIsDark(image, behind: left.offsetBy(dx: 200, dy: 0), on: screen))
    }

    private func bar(solidBlack: Bool) -> ShellBarData {
        var data = ShellBarData()
        data.style.solidBlack = solidBlack
        return data
    }
}

@MainActor
private final class SolidBlackBarSource {
    var bars: [ShellBarKey: ShellBarData] = [:]
}
