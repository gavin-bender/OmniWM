// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Carbon
import Testing
@testable import OmniWM

struct WindowSwitcherStageTests {
    @Test func pageGeometry() {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 600),
                     CGSize(width: 1080, height: 1920), CGSize(width: 3440, height: 1440)] {
            for count in 0 ... 38 {
                let selected = max(count - 1, 0)
                let layout = WindowSwitcherStageLayout(size: size, count: count, selected: selected, footer: true)
                #expect(layout.page.count <= 12)
                #expect(layout.page.count == layout.frames.count)
                #expect(count == 0 || layout.page.contains(selected))
                for (i, frame) in layout.frames.enumerated() {
                    #expect(frame.minY > layout.footerY)
                    #expect(frame.maxY < layout.headerY)
                    #expect(frame.height > layout.caption + 24)
                    #expect(CGRect(origin: .zero, size: size).contains(frame))
                    #expect(!layout.frames.prefix(i).contains { $0.intersects(frame) })
                }
            }
        }
    }

    @Test func bothChordsNavigateAndCancel() {
        for flags: CGEventFlags in [.maskCommand, .maskAlternate] {
            var input = WindowSwitcherInput()
            let begin = input.handle(type: .keyDown, keyCode: kVK_Tab, flags: flags, isRepeat: false, canBegin: true)
            let scope: WindowSwitcherScope = flags == .maskCommand ? .activeWorkspace : .allWorkspaces
            #expect(begin.action == .begin(reverse: false, scope: scope))
            let cancel = input.handle(type: .keyDown, keyCode: kVK_Escape, flags: flags, isRepeat: false, canBegin: true)
            #expect(cancel.action == .cancel)
            let release = input.handle(type: .flagsChanged, keyCode: 0, flags: [], isRepeat: false, canBegin: true)
            #expect(release.action == nil)
        }
    }

    @MainActor @Test func interruptionCompletesSelectionOnce() async throws {
        _ = NSApplication.shared
        let registry = OwnedWindowRegistry()
        let presenter = ParkedPreviewPresenter(parks: NativeParkedWindows()) { _ in false }
        let stage = WindowSwitcherStage(registry: registry, presenter: presenter)
        defer { stage.hide(); stage.close() }
        let items = (1 ... 4).map { index in
            WindowSwitcherItem(handle: WindowHandle(id: .init(pid: 1001, windowId: index)),
                               title: "Document", appName: "Editor", icon: nil, workspaceName: "1", isMinimized: false)
        }
        let screen = CGRect(x: 32, y: 40, width: 720, height: 480)
        let layout = WindowSwitcherStageLayout(size: screen.size, count: 4, selected: 1, footer: true)
        let content = WindowSwitcherPanel.Content(items: items, selected: items[1].handle.id,
                                                   scope: .allWorkspaces, hasCaptureAccess: false)
        stage.display(content, screen: screen, layout: layout)
        try await Task.sleep(for: .milliseconds(140))
        #expect(stage.isVisible)
        #expect(stage.frame == screen)
        #expect(stage.contentView?.bounds.size == screen.size)
        #expect(stage.contentView?.subviews.compactMap { $0 as? WindowSwitcherStageCard }.count == 4)
        var activations = 0
        stage.exit { activations += 1 }
        stage.hide(commitPending: true)
        stage.display(content, screen: screen, layout: layout)
        try await Task.sleep(for: .milliseconds(245))
        #expect(activations == 1)
        #expect(stage.isVisible)
        stage.exit { activations += 1 }
        try await Task.sleep(for: .milliseconds(270))
        #expect(!stage.isVisible)
        #expect(activations == 2)
        #expect(registry.visibleWindows().isEmpty)
    }
}
