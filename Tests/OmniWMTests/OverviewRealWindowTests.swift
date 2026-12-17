// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Testing
@testable import OmniWM

@MainActor
struct OverviewRealWindowTests {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let workspace = UUID()

    private func item(_ id: Int, _ frame: CGRect, matches: Bool = true) -> OverviewWindowItem {
        OverviewWindowItem(handle: WindowHandle(id: .init(pid: 42, windowId: id)),
                           windowId: id, workspaceId: workspace, title: "", appName: "Editor", appIcon: nil,
                           originalFrame: bounds, overviewFrame: frame, matchesSearch: matches, isTiled: true)
    }

    private func layout(_ windows: [OverviewWindowItem], ribbon: CGRect) -> OverviewLayout {
        var layout = OverviewLayout()
        layout.replaceWorkspaceSections([
            OverviewWorkspaceSection(workspaceId: workspace, name: "1", windows: windows,
                                     sectionFrame: ribbon, labelFrame: .zero, gridFrame: ribbon, isActive: true,
                                     visibleFrame: ribbon, ribbonFrame: ribbon)
        ])
        return layout
    }

    @Test func clippedCurrentWorkspaceMatchesHitTestingAfterScroll() throws {
        let card = item(1, CGRect(x: -180, y: -530, width: 460, height: 400))
        let ribbon = CGRect(x: 20, y: -550, width: 760, height: 500)
        var layout = layout([card], ribbon: ribbon)
        #expect(layout.realWindowTiles(in: bounds).isEmpty)
        layout.scrollOffset = -470
        let preview = try #require(layout.realWindowTiles(in: bounds).first)
        let (handle, tile) = (preview.handle, preview.clip)
        #expect(handle === card.handle)
        #expect(bounds.contains(tile))
        #expect(ribbon.offsetBy(dx: 0, dy: 470).contains(tile))
        #expect(layout.windowAt(point: tile.center)?.handle === handle)
        #expect(!tile.intersects(card.closeButtonFrame.offsetBy(dx: 0, dy: 470)))
    }

    @Test func floatingAndFilteredCardsProtectTheirWholeArea() throws {
        let back = item(1, bounds)
        var front = item(2, CGRect(x: 200, y: 200, width: 400, height: 300), matches: false)
        front.isTiled = false
        var layout = layout([back, front], ribbon: bounds)
        layout.searchBarFrame = CGRect(x: 200, y: 540, width: 400, height: 42)
        let tiles = layout.realWindowTiles(in: bounds)
        #expect(tiles.count == 1)
        let preview = try #require(tiles.first)
        let (handle, tile) = (preview.handle, preview.clip)
        #expect(handle === back.handle)
        #expect(!tile.intersects(front.overviewFrame))
        #expect(!tile.intersects(layout.searchBarFrame))
        #expect(tile.minY > 40)
    }

    @Test func onlyFrontmostDisplayedWindowCanShowInAStack() throws {
        let back = item(1, bounds)
        var front = item(2, bounds)
        let shown = layout([back, front], ribbon: bounds).realWindowTiles(in: bounds)
        #expect(shown.count == 1)
        #expect(shown.first?.handle === front.handle)
        front.isNativeFullscreen = true
        #expect(layout([back, front], ribbon: bounds).realWindowTiles(in: bounds).isEmpty)
        front.isDisplayed = false
        #expect(layout([back, front], ribbon: bounds).realWindowTiles(in: bounds).first?.handle === back.handle)
    }

    @Test func scrollingClipsTheApertureWithoutRescalingTheWindow() throws {
        let card = item(1, CGRect(x: 40, y: 90, width: 420, height: 400))
        var layout = layout([card], ribbon: bounds)
        layout.searchBarFrame = CGRect(x: 200, y: 510, width: 400, height: 44)
        let original = try #require(layout.realWindowTiles(in: bounds).first)
        #expect(original.frame == original.clip)
        for offset: CGFloat in [-100, -200, -300, 230, 340] {
            layout.scrollOffset = offset
            let tile = try #require(layout.realWindowTiles(in: bounds).first)
            #expect(tile.frame == original.frame.offsetBy(dx: 0, dy: -offset))
            #expect(tile.clip.height < tile.frame.height)
            #expect(tile.clip.maxY <= layout.searchBarFrame.minY)
            #expect(tile.clip.minY >= bounds.minY)
        }
    }

    @Test func motionChecksUseTheSharedAreaOnlyForSmallSteps() {
        let prior = CGRect(x: 150, y: 120, width: 320, height: 200)
        let next = prior.offsetBy(dx: 0, dy: 16)
        let jump = prior.offsetBy(dx: 0, dy: 140)
        #expect(ParkedPreviewPresenter.motionSample(from: nil, to: next) == next)
        #expect(ParkedPreviewPresenter.motionSample(from: prior, to: next) == prior.intersection(next))
        #expect(ParkedPreviewPresenter.motionSample(from: prior, to: jump) == jump)
        #expect(ParkedPreviewPresenter.motionSample(from: next, to: next) == next)
    }

    @Test func presentationFollowsDrawsInsteadOfInputEvents() {
        _ = NSApplication.shared
        let view = OverviewView(frame: bounds)
        var draws = 0
        view.onPresentationUpdated = { draws += 1 }
        var layout = OverviewLayout()
        for offset in 1 ... 5 {
            layout.scrollOffset = CGFloat(offset)
            view.updateLayout(layout, state: .open, searchQuery: "", selectedWindowHandle: nil, update: .immediate)
        }
        #expect(draws == 0)
        view.updateLayer()
        #expect(draws == 1)
        #expect(view.layerRenderer.content.frame.minY == -5)
    }

    @Test func scrollOnlyMovesContentAndRevealsNewRows() throws {
        _ = NSApplication.shared
        let view = OverviewView(frame: bounds)
        let card = item(1, CGRect(x: 140, y: -360, width: 480, height: 300))
        let ribbon = CGRect(x: 10, y: -380, width: 780, height: 340)
        let initial = layout([card], ribbon: ribbon)
        #expect(!view.applyVerticalScroll(-300))
        view.updateLayout(initial, state: .open, searchQuery: "", selectedWindowHandle: nil)
        view.updateLayer()
        view.needsDisplay = false
        let layer = try #require(view.layerRenderer.windowLayers[card.handle]?.root)
        #expect(layer.isHidden)
        let original = layer.frame
        for offset in [-110, -220, -330] {
            #expect(view.applyVerticalScroll(CGFloat(offset)))
        }
        view.updateLayer()
        #expect(view.layerRenderer.content.frame.minY == 330)
        #expect(view.layerRenderer.windowLayers[card.handle]?.root === layer)
        #expect(!layer.isHidden)
        #expect(layer.frame == original)
        #expect(view.layout.windowAt(point: CGPoint(x: 300, y: 140))?.handle === card.handle)
        view.needsDisplay = false
        #expect(view.applyVerticalScroll(0))
        view.updateLayer()
        #expect(layer.isHidden)
    }

    @Test func edgeColumnsRequireCoverageOnlyOnPhysicalDisplays() {
        let edge = CGRect(x: 770, y: 30, width: 430, height: 510)
        let next = bounds.offsetBy(dx: bounds.width, dy: 0)
        #expect(ParkedPreview.canCover(edge, with: bounds, displays: [bounds]))
        #expect(!ParkedPreview.canCover(edge, with: bounds, displays: [bounds, next]))
        #expect(ParkedPreview.canCover(bounds, with: bounds, displays: [bounds, next]))
        #expect(!ParkedPreview.canCover(edge, with: bounds, displays: []))
        #expect(!ParkedPreview.canCover(edge, with: edge, displays: [bounds]))
    }

    @Test func quakeRestoresItsLevelOnlyAfterTheLastPreviewSession() {
        _ = NSApplication.shared
        let window = QuakeTerminalWindow()
        defer { window.close() }
        window.level = .floating
        let first = UUID()
        let second = UUID()
        window.lowerForPreviews(first)
        window.lowerForPreviews(second)
        #expect(window.level.rawValue < NSWindow.Level.normal.rawValue)
        window.restoreAfterPreviews(first)
        #expect(window.level.rawValue < NSWindow.Level.normal.rawValue)
        window.restoreAfterPreviews(second)
        #expect(window.level == .floating)
        window.lowerForPreviews(first)
        window.level = .popUpMenu
        window.restoreAfterPreviews(first)
        #expect(window.level == .popUpMenu)
    }

    @Test func shieldIsOpaqueWithoutAnAvailableWallpaper() throws {
        let palette = WindowSwitcherPalette(theme: .native, dark: true)
        let shield = WindowSwitcherWallpaper().backdrop(in: bounds, display: nil, palette: palette)
        let gradient = try #require(shield as? CAGradientLayer)
        let colors = try #require(gradient.colors as? [CGColor])
        #expect(gradient.frame == bounds)
        #expect(!colors.isEmpty)
        #expect(colors.allSatisfy { $0.alpha == 1 })
    }
}
