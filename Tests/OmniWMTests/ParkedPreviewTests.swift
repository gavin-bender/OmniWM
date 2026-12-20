// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Testing
@testable import OmniWM

@MainActor
struct ParkedPreviewTests {
    @MainActor private final class Fixture {
        let suite = "ParkedPreviewTests-\(UUID())"
        let token = WindowToken(pid: 41, windowId: 10)
        var base = CGRect(x: -700, y: 300, width: 601, height: 397)
        let tile = CGRect(x: 20, y: 70, width: 140, height: 100)
        var owner = NativeParkedWindows.Owner(pid: 41, launchDate: Date(timeIntervalSince1970: 10))
        var visible = true
        var batch = false
        var reject = false
        var loseReply = false
        var skipApply = false
        var resetFailures = 0
        var operations: [String] = []
        var identityReads = 0
        var matrix: CGAffineTransform

        init() { matrix = .init(translationX: -base.minX, y: -base.minY) }

        func manager() throws -> NativeParkedWindows {
            let defaults = try #require(UserDefaults(suiteName: suite))
            let parks = NativeParkedWindows(defaults: defaults, owner: { _ in
                self.identityReads += 1
                return self.owner
            },
                orderedIn: { _ in self.visible }, order: { _, show in
                    self.operations.append(show ? "restore" : "hide")
                    self.visible = show
                    return true
                }, available: { true })
            parks.previewTransport = ParkedPreviewTransport(batchAvailable: { self.batch }, show: { _ in
                self.visible = true
                self.operations.append("front")
                return true
            }, geometry: { _ in .init(base: self.base, matrix: self.matrix) },
            eligible: { _, _ in !self.reject }, submit: { records, reset in
                guard let record = records[10] else { return false }
                if !reset, self.skipApply { return false }
                if reset, self.resetFailures > 0 {
                    self.resetFailures -= 1
                    return false
                }
                let rect = reset ? record.base : record.target
                self.matrix = CGAffineTransform(scaleX: record.base.width / rect.width,
                                                y: record.base.height / rect.height)
                    .translatedBy(x: -rect.minX, y: -rect.minY)
                self.operations.append(reset ? "reset" : "scale")
                return reset || !self.loseReply
            })
            parks.start()
            return parks
        }

        func clean() { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    @Test func policySeparatesPermissionFromMode() {
        #expect(!PreviewCaptureMode.never.allowsCapture)
        #expect(!PreviewCaptureMode.limited.allowsCapture)
        #expect(PreviewCaptureMode.continuous.allowsCapture)
        var captures = 0
        let cache = WallpaperSample()
        for mode: PreviewCaptureMode in [.never, .continuous, .limited] {
            cache.refresh(mode: mode, authorized: { true }, capture: { _ in captures += 1; return nil })
        }
        cache.refresh(mode: .limited, authorized: { false }, capture: { _ in captures += 1; return nil })
        for _ in 0 ..< 5 { _ = cache.image(for: CGDisplayBounds(CGMainDisplayID())) }
        #expect(captures == 1)
    }

    @Test func captureSourcesFailClosedBeforeBootstrap() async throws {
        try #require(PreviewCaptureMode.current == .never)
        #expect(!ScreenCapturePermissionMonitor.shared.refresh())
        let probe = await SystemAPIProbes.captureProbe()
        #expect(probe.detail == "Capture disabled by preference")
        let token = WindowToken(pid: getpid(), windowId: 1)
        let picture = try await SkyLight.shared.windowPictureDeferred(for: token)
        #expect(picture == nil)
        let frame = CGDisplayBounds(CGMainDisplayID())
        #expect(SkyLight.shared.captureWallpaper(in: frame, oneTimeSample: true) == nil)
        #expect(OverviewWallpaperCache().captureWallpaper(frame) == nil)
    }

    @Test func perMacPreferenceAndOptionalPermission() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = RuntimeStateStore(directory: directory, deferSaves: false)
        #expect(state.previewCaptureMode == .limited)
        state.previewCaptureMode = .never
        #expect(RuntimeStateStore(directory: directory).previewCaptureMode == .never)
        var prompts = 0
        let environment = LaunchPermissionEnvironment(
            accessibilityGranted: { true }, requestAccessibility: {},
            inputMonitoringGranted: { true }, requestInputMonitoring: {},
            screenRecordingGranted: { false }, requestScreenRecording: { prompts += 1 }
        )
        let model = LaunchPermissionsModel(environment: environment, runtimeState: state,
                                           showsRecordingPermission: false)
        #expect(!model.needsPrompt)
        model.request(.screenRecording)
        #expect(prompts == 0)
        #expect(model.confirmStart())
        let live = LaunchPermissionsModel(environment: environment, runtimeState: state,
                                          showsRecordingPermission: true)
        #expect(live.needsPrompt)
        live.request(.screenRecording)
        #expect(prompts == 1)
    }

    @Test(arguments: [true, false])
    func ambiguousSubmissionAtBaseline(batch: Bool) throws {
        let f = Fixture()
        defer { f.clean() }
        f.batch = batch
        f.skipApply = true
        let parks = try f.manager()
        parks.hide(f.token)
        #expect(parks.stagePreviews([f.token: f.tile], session: UUID()).isEmpty)
        #expect(f.operations == (batch ? ["hide", "hide", "reset"] : ["hide", "hide"]))
        #expect(parks.canPreview(f.token))
    }

    @Test(arguments: [true, false])
    func retryRespectsLatestVisibilityRequest(hideAgain: Bool) async throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        parks.hide(f.token)
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key)
        #expect(parks.showPreview(10, session: key))
        f.resetFailures = 1
        parks.reveal(f.token)
        #expect(!f.visible)
        parks.endPreviews(key)
        if hideAgain { parks.hide(f.token) }
        for _ in 0 ..< 50 where !f.operations.contains("reset") {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(f.operations.filter { $0 == "reset" }.count == 1)
        #expect(f.visible == !hideAgain)
        #expect(parks.owns(f.token) == hideAgain)
    }

    @Test(arguments: [true, false])
    func onlyParkedWindowsAreBorrowed(batch: Bool) throws {
        let f = Fixture()
        defer { f.clean() }
        f.batch = batch
        let parks = try f.manager()
        let key = UUID()
        #expect(!parks.canPreview(f.token))
        parks.hide(f.token)
        let targets = [f.token: f.tile]
        let staged = parks.stagePreviews(targets, session: key)
        let record = try #require(staged[10])
        #expect(record.batch == batch)
        #expect(f.tile.contains(record.target))
        #expect(parks.stagePreviews(targets, session: UUID()).isEmpty)
        #expect(parks.showPreview(10, session: key))
        #expect(parks.previewMatches(10, session: key, visible: true))
        parks.endPreviews(UUID())
        #expect(f.visible)
        parks.endPreviews(key)
        parks.endPreviews(key)
        #expect(parks.owns(f.token))
        #expect(!f.visible)
        parks.reveal(f.token)
        #expect(!parks.owns(f.token))
        #expect(f.operations == ["hide", "scale", "front", "hide", "reset", "restore"])
    }

    @Test(arguments: [true, false])
    func displayDisconnectRestoresAtTheNewNativePosition(batch: Bool) async throws {
        let f = Fixture()
        defer { f.clean() }
        f.batch = batch
        let parks = try f.manager()
        let key = UUID()
        let records = parks.stagePreviews([f.token: f.tile], session: key, coveredSources: [f.token: f.base])
        #expect(records[10]?.borrowedVisible == true)
        #expect(parks.showPreview(10, session: key))
        f.base = f.base.offsetBy(dx: 900, dy: -150)
        f.resetFailures = 1
        parks.endPreviews(key)
        #expect(parks.hasPreviews(in: key))
        await parks.waitForPreviewRestoration(in: key)
        #expect(!parks.hasPreviews(in: key))
        #expect(parks.visibleSource(f.token) == f.base)
        #expect(f.operations == ["scale", "reset"])
    }

    @Test(arguments: [true, false])
    func coveredOriginalNeverChangesOrder(batch: Bool) throws {
        let f = Fixture()
        defer { f.clean() }
        f.batch = batch
        let parks = try f.manager()
        let key = UUID()
        let request = [f.token: f.tile]
        #expect(parks.visibleSource(f.token) == f.base)
        #expect(parks.stagePreviews(request, session: key).isEmpty)
        #expect(parks.stagePreviews(request, session: key, coveredSources: request).isEmpty)
        let staged = parks.stagePreviews(request, session: key, coveredSources: [f.token: f.base])
        #expect(staged[10]?.borrowedVisible == true)
        #expect(parks.showPreview(10, session: key))
        #expect(!parks.owns(f.token))
        #expect(parks.visibleSource(f.token) == nil)
        parks.endPreviews(key)
        parks.endPreviews(key)
        #expect(f.operations == ["scale", "reset"])
        #expect(f.visible)
        #expect(parks.visibleSource(f.token) == f.base)
    }

    @Test(arguments: [true, false], [true, false])
    func scrollingKeepsTheSameWindowOnScreen(batch: Bool, parked: Bool) throws {
        let f = Fixture()
        defer { f.clean() }
        f.batch = batch
        let parks = try f.manager()
        let key = UUID()
        if parked { parks.hide(f.token) }
        let sources = parked ? [:] : [f.token: f.base]
        _ = parks.stagePreviews([f.token: f.tile], session: key, coveredSources: sources)
        try #require(parks.showPreview(10, session: key))
        f.operations.removeAll()
        #expect(parks.movePreviews([10: f.tile], session: UUID()).isEmpty)
        var previous = try #require(parks.movePreviews([10: f.tile], session: key)[10])
        #expect(f.operations.isEmpty)
        for offset in 1 ... 40 {
            let tile = f.tile.offsetBy(dx: 0, dy: CGFloat(offset) * 1.25)
            let moved = try #require(parks.movePreviews([10: tile], session: key)[10])
            #expect(parks.movedPreviewMatches(10, session: key))
            #expect(!parks.movedPreviewMatches(10, session: UUID()))
            #expect(moved.previousTarget == previous.target)
            #expect(moved.target.midY == previous.target.midY + 1.25)
            #expect(f.visible)
            #expect(parks.previewMatches(10, session: key, visible: true))
            previous = moved
        }
        #expect(f.operations == Array(repeating: "scale", count: 40))
        parks.endPreviews(key)
        #expect(f.visible == !parked)
        #expect(parks.owns(f.token) == parked)
        #expect(parks.previewTransport.geometry(10)?.atBase == true)
    }

    @Test(arguments: [true, false])
    func interruptedScrollRecoversEitherPosition(applied: Bool) throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key, coveredSources: [f.token: f.base])
        f.loseReply = true
        f.skipApply = !applied
        _ = parks.movePreviews([10: f.tile.offsetBy(dx: 0, dy: 90)], session: key)
        #expect(parks.previewMatches(10, session: key, visible: true) == applied)
        let recovered = try f.manager()
        #expect(recovered.visibleSource(f.token) == f.base)
        #expect(f.operations.last == "reset")
    }

    @Test func scrollingUsesOneInventoryReadAndRejectsOwnerChanges() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key, coveredSources: [f.token: f.base])
        let reads = f.identityReads
        var queries = 0
        parks.visiblePreviewOwners = { ids in
            queries += 1
            #expect(ids == [10])
            return [10: f.owner]
        }
        let destination = f.tile.offsetBy(dx: 0, dy: 40)
        #expect(parks.movePreviews([10: destination], session: key).count == 1)
        #expect(queries == 1)
        #expect(f.identityReads == reads)
        parks.visiblePreviewOwners = { _ in [10: .init(pid: 41, launchDate: Date(timeIntervalSince1970: 90))] }
        #expect(parks.movePreviews([10: f.tile], session: key).isEmpty)
        #expect(f.operations == ["scale", "scale"])
        parks.visiblePreviewOwners = { _ in [:] }
        #expect(parks.movePreviews([10: f.tile], session: key).count == 1)
        #expect(f.identityReads == reads + 1)
        parks.endPreviews(key)
        #expect(parks.visibleSource(f.token) == f.base)
    }

    @Test func scrollingDoesNotMoveReusedWindowIds() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key, coveredSources: [f.token: f.base])
        f.owner = .init(pid: 51, launchDate: Date(timeIntervalSince1970: 40))
        #expect(parks.movePreviews([10: f.tile.offsetBy(dx: 5, dy: 10)], session: key).isEmpty)
        parks.endPreviews(key)
        #expect(f.operations == ["scale"])
    }

    @Test func coveredRecoveryAndInterruptedParking() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        let key = UUID()
        let request = [f.token: f.tile]
        _ = parks.stagePreviews(request, session: key, coveredSources: [f.token: f.base])
        let recovered = try f.manager()
        #expect(f.operations == ["scale", "reset"])
        _ = recovered.stagePreviews(request, session: key, coveredSources: [f.token: f.base])
        recovered.hide(f.token)
        recovered.endPreviews(key)
        #expect(f.operations.suffix(3) == ["scale", "reset", "hide"])
        #expect(!f.visible)
        recovered.stop()
        #expect(f.visible)
    }

    @Test func coveredWindowLostReplyAndReusedID() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        f.loseReply = true
        let request = [f.token: f.tile]
        let key = UUID()
        #expect(parks.stagePreviews(request, session: key, coveredSources: [f.token: f.base]).isEmpty)
        #expect(f.operations == ["scale", "reset"])
        f.loseReply = false
        _ = parks.stagePreviews(request, session: key, coveredSources: [f.token: f.base])
        f.owner = .init(pid: f.token.pid, launchDate: Date(timeIntervalSince1970: 20))
        parks.endPreviews(key)
        #expect(f.operations == ["scale", "reset", "scale"])
    }

    @Test func selectionDuringPreviewResetsBeforeReveal() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        parks.hide(f.token)
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key)
        #expect(parks.showPreview(10, session: key))
        parks.reveal(f.token)
        parks.endPreviews(key)
        #expect(f.visible)
        #expect(f.operations.suffix(3) == ["hide", "reset", "restore"])
    }

    @Test func interruptedPreviewRestoresOnRestart() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        parks.hide(f.token)
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key)
        #expect(parks.showPreview(10, session: key))
        let recovered = try f.manager()
        #expect(!recovered.owns(f.token))
        #expect(f.visible)
        #expect(f.operations.suffix(3) == ["hide", "reset", "restore"])
    }

    @Test func unsafeRequestsAndLostReplies() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        parks.hide(f.token)
        f.reject = true
        #expect(parks.stagePreviews([f.token: f.tile], session: UUID()).isEmpty)
        f.reject = false
        #expect(parks.stagePreviews([f.token: .zero], session: UUID()).isEmpty)
        #expect(f.operations == ["hide"])
        f.loseReply = true
        #expect(parks.stagePreviews([f.token: f.tile], session: UUID()).isEmpty)
        #expect(f.operations == ["hide", "scale", "hide", "reset"])
        #expect(parks.canPreview(f.token))
    }

    @Test func neverTouchesReusedWindowID() throws {
        let f = Fixture()
        defer { f.clean() }
        let parks = try f.manager()
        parks.hide(f.token)
        let key = UUID()
        _ = parks.stagePreviews([f.token: f.tile], session: key)
        f.owner = .init(pid: f.owner.pid, launchDate: .now)
        #expect(!parks.showPreview(10, session: key))
        parks.reveal(f.token)
        #expect(f.operations == ["hide", "scale"])
    }

    /// Opt in with the path to the disposable benchmark app. It exits
    /// independently after six seconds even if the test runner crashes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OMNIWM_PARKED_HELPER"] != nil))
    func disposablePanelThroughProductionPresenter() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let helper = try #require(ProcessInfo.processInfo.environment["OMNIWM_PARKED_HELPER"])
        let url = URL(fileURLWithPath: helper)
        try #require(Bundle(url: url)?.bundleIdentifier == "org.omniwm.ParkedPreviewFixture")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["panel-source", "1"]
        let child = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        defer { child.terminate() }
        var panelID: UInt32?
        for _ in 0 ..< 40 {
            try await Task.sleep(for: .milliseconds(50))
            let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
            panelID = rows?.first {
                $0[kCGWindowOwnerPID as String] as? pid_t == child.processIdentifier &&
                    $0[kCGWindowLayer as String] as? Int == 0
            }?[kCGWindowNumber as String] as? UInt32
            if panelID != nil { break }
        }
        let id = try #require(panelID)
        let token = WindowToken(pid: child.processIdentifier, windowId: Int(id))
        try #require(NativeParkedWindows.windowPID(id) == token.pid)
        try #require(child.launchDate != nil)
        try #require(NativeParkedWindows.windowOwner(id)?.pid == token.pid)
        let handle = WindowHandle(id: token)
        let fixture = Fixture()
        defer { fixture.clean() }
        let parks = NativeParkedWindows(defaults: try #require(UserDefaults(suiteName: fixture.suite)))
        parks.start()
        defer { parks.stop() }
        let geometry = try #require(parks.previewTransport.geometry(id))
        try #require(geometry.atBase)
        let target = CGRect(x: geometry.base.minX + 280, y: geometry.base.minY + 20, width: 120, height: 60)
        let tile = ScreenCoordinateSpace.toAppKit(rect: target)
        let shield = NSPanel(contentRect: tile.insetBy(dx: -10, dy: -10),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        shield.level = .popUpMenu
        shield.hidesOnDeactivate = false
        shield.isOpaque = false
        shield.backgroundColor = .clear
        let view = NSVisualEffectView()
        view.wantsLayer = true
        view.blendingMode = .withinWindow
        view.state = .active
        shield.contentView = view
        shield.orderFrontRegardless()
        defer { shield.orderOut(nil) }
        parks.hide(token)
        try await Task.sleep(for: .milliseconds(60))
        try #require(parks.canPreview(token))
        let sky = SkyLight.shared
        let info = try #require(sky.queryWindowInfo(id))
        #expect(info.level == 0)
        #expect(info.parentId == 0)
        #expect(!info.hasModalTag)
        #expect(sky.spacesForWindow(id).count == 1)
        try #require(parks.previewTransport.eligible(id, target))
        let presenter = ParkedPreviewPresenter(parks: parks) { $0 === handle }
        defer { presenter.stop() }
        presenter.present(in: shield, tiles: [(handle, tile.insetBy(dx: -2, dy: -2))])
        try await Task.sleep(for: .milliseconds(410))
        #expect(view.layer?.mask != nil)
        #expect(parks.previewTransport.geometry(id)?.matches(target) == true)
        #expect(NSWindow.windowNumber(at: tile.center, belowWindowWithWindowNumber: 0) == shield.windowNumber)
        #expect(NSWindow.windowNumber(at: tile.center, belowWindowWithWindowNumber: shield.windowNumber) == Int(id))
        presenter.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.layer?.mask == nil)
        #expect(parks.canPreview(token))
        #expect(parks.previewTransport.geometry(id)?.atBase == true)
        shield.orderOut(nil)

        // Exercise a real surface with a scrolling grid, visual effect and
        // rounded corners. This also checks a non-half-scale destination.
        let switcher = WindowSwitcherPanel(ownedWindowRegistry: .shared)
        switcher.parked = presenter
        let item = WindowSwitcherItem(handle: handle, title: "Temporary test panel", appName: "Preview fixture",
                                      icon: nil, workspaceName: "1", isMinimized: false)
        let content = WindowSwitcherPanel.Content(items: [item], selected: token, scope: .allWorkspaces,
                                                  hasCaptureAccess: false)
        let room = CGRect(x: tile.minX - 80, y: tile.minY - 25, width: 400, height: 340)
        switcher.prepare(content: content, screenFrame: room)
        switcher.present()
        try await Task.sleep(for: .milliseconds(420))
        #expect(switcher.contentView?.layer?.mask != nil)
        #expect(parks.previewTransport.geometry(id)?.atBase == false)
        #expect(sky.isWindowOrderedIn(id) == true)
        switcher.hide()
        try await Task.sleep(for: .milliseconds(100))
        #expect(parks.canPreview(token))
        #expect(parks.previewTransport.geometry(id)?.atBase == true)
        parks.reveal(token)
        #expect(!parks.owns(token))
    }
}
