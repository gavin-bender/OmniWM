// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class AppVisibilityDiagnosticsTests: XCTestCase {
    func testReportComparesWorldAXAndWindowVisibilityState() throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        controller.enableNiriLayout()
        controller.enableDwindleLayout()
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        let token = addWindow(pid: 881_001, windowId: 881_101, workspaceId: workspaceId, controller: controller)
        let hiddenState = HiddenState(
            proportionalPosition: CGPoint(x: 0.5, y: 0.5),
            referenceMonitorId: nil,
            reason: .scratchpad
        )
        controller.workspaceManager.setHiddenState(hiddenState, for: token)
        controller.workspaceManager.setLayoutReason(.nativeFullscreen, for: token)
        controller.workspaceManager.setAppHidden(true, pid: token.pid, source: .service)
        controller.axManager.setMacOSAppHidden(
            true,
            pid: token.pid,
            entries: [(pid: token.pid, windowId: token.windowId)]
        )
        let handle = try XCTUnwrap(controller.workspaceManager.handle(for: token))
        let reveal = controller.intentLedger.beginAppRevealFocus(
            token: token,
            workspaceId: workspaceId,
            handleIdentity: ObjectIdentifier(handle),
            pendingApps: [
                token.pid: controller.workspaceManager.appVisibilityGeneration(for: token.pid)
            ],
            focusFingerprint: AppRevealFocusFingerprint(
                selectedManagedToken: nil,
                pendingFocusedToken: nil,
                pendingFocusedWorkspaceId: nil,
                nativeFocusOwner: .none,
                interactionMonitorId: nil,
                activeWorkspaceIdsByMonitor: [:]
            ),
            destination: .scratchpad(index: 1, monitorId: nil)
        )
        defer {
            controller.axManager.setMacOSAppHidden(
                false,
                pid: token.pid,
                entries: [(pid: token.pid, windowId: token.windowId)]
            )
        }

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 10)

        XCTAssertTrue(report.contains("== macOS App Visibility State =="))
        XCTAssertTrue(report.contains("mainThreadWindowServerSpanMinimumUs=1000"))
        XCTAssertTrue(report.contains("pid=\(token.pid) worldHidden=true generation=1"))
        XCTAssertTrue(report.contains("axManagerHidden=true appAXHidden=true"))
        XCTAssertTrue(report.contains("windows=1 workspaces=1 activeWorkspaces=1"))
        XCTAssertTrue(report.contains("pendingReveal=id:\(reveal.id),win:\(token.windowId)"))
        XCTAssertTrue(report.contains("destination:scratchpad"))
        XCTAssertTrue(
            report
                .contains("hidden=scratchpad minimized=false nativeWithdrawn=false layout=nativeFullscreen")
        )
        XCTAssertTrue(report.contains("sync=unverified-os"))
        XCTAssertTrue(report.contains("projection workspace=\(workspaceId.uuidString) expectedExcluded=1"))
        XCTAssertTrue(report.contains("niri=excluded:1,missing:0,unexpected:0,match:true"), report)
        XCTAssertTrue(report.contains("dwindle=excluded:1,missing:0,unexpected:0,match:true"), report)
    }

    func testHiddenWindowPhysicalSectionNamesTheLogicalLayoutEdge() throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let edges: [AxisHideEdge] = [.minimum, .maximum]
        let tokens = edges.indices.map {
            addWindow(pid: 881_201, windowId: 881_301 + $0, workspaceId: workspaceId, controller: controller)
        }
        for (token, edge) in zip(tokens, edges) {
            controller.workspaceManager.setHiddenState(
                HiddenState(
                    proportionalPosition: CGPoint(x: 0.5, y: 0.5),
                    referenceMonitorId: nil,
                    reason: .layoutTransient(edge.encodedHideSide)
                ),
                for: token
            )
        }

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 10)

        for (token, edge) in zip(tokens, edges) {
            XCTAssertTrue(report.contains("win=\(token.windowId) layoutEdge=\(edge) physical="), report)
        }
    }

    func testReportSurfacesVisibilityFenceDesynchronization() throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let token = addWindow(pid: 881_002, windowId: 881_102, workspaceId: workspaceId, controller: controller)

        controller.workspaceManager.setAppHidden(true, pid: token.pid, source: .service)

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 10)

        XCTAssertTrue(report.contains("pid=\(token.pid) worldHidden=true"))
        XCTAssertTrue(report.contains("axManagerHidden=false appAXHidden=false"))
        XCTAssertTrue(report.contains("sync=DESYNC"))
    }

    func testReportIdentifiesDistinctWindowsWithinEachProcessFromCachedMetadata() throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let windows: [(pid: pid_t, windowId: Int, bundleId: String, title: String?)] = [
            (881_006, 881_106, "com.mitchellh.ghostty", "OmniWM\n\"build\""),
            (881_006, 881_107, "com.mitchellh.ghostty", String(repeating: "x", count: 300)),
            (881_007, 881_108, "com.apple.finder", nil)
        ]
        for window in windows {
            let token = addWindow(
                pid: window.pid,
                windowId: window.windowId,
                workspaceId: workspaceId,
                controller: controller
            )
            controller.workspaceManager.setManagedReplacementMetadata(
                ManagedReplacementMetadata(
                    bundleId: window.bundleId,
                    workspaceId: workspaceId,
                    mode: .tiling,
                    role: kAXWindowRole as String,
                    subrole: kAXStandardWindowSubrole as String,
                    title: window.title,
                    windowLevel: nil,
                    parentWindowId: nil,
                    frame: nil
                ),
                for: token
            )
        }

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 10)
        let lines = report.components(separatedBy: "\n")
        let ghostty = try XCTUnwrap(lines.first { $0.hasPrefix("pid=881006 ") })
        let finder = try XCTUnwrap(lines.first { $0.hasPrefix("pid=881007 ") })
        XCTAssertTrue(ghostty.contains("windows=2 workspaces=1"), ghostty)
        XCTAssertTrue(ghostty.contains("bundleId=\"com.mitchellh.ghostty\""), ghostty)
        XCTAssertTrue(finder.contains("windows=1 workspaces=1"), finder)
        XCTAssertTrue(finder.contains("bundleId=\"com.apple.finder\""), finder)
        XCTAssertEqual(lines.filter { $0.contains(" token=881006:") }.count, 2)
        XCTAssertEqual(lines.filter { $0.contains(" token=881007:") }.count, 1)
        XCTAssertTrue(report.contains("token=881006:881106 cachedTitle=\"OmniWM\\n\\\"build\\\"\""))
        XCTAssertTrue(report.contains("token=881006:881107 cachedTitle=\"\(String(repeating: "x", count: 256))\""))
        XCTAssertFalse(report.contains(String(repeating: "x", count: 257)))
        XCTAssertTrue(report.contains("token=881007:881108 cachedTitle=unknown"))
    }

    func testReportSurfacesStaleProjectionExclusionsWithoutManagedWindows() throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        controller.enableNiriLayout()
        controller.enableDwindleLayout()
        let staleToken = WindowToken(pid: 881_005, windowId: 881_105)
        controller.workspaceManager.withEngineMutationScope(in: workspaceId) {
            controller.workspaceManager.niriEngine?.setProjectionExclusions(
                [staleToken],
                in: workspaceId
            )
            controller.workspaceManager.dwindleEngine?.setExcludedTokens(
                [staleToken],
                in: workspaceId
            )
        }

        let report = RuntimeDiagnosticsReport.build(controller, traceLimit: 10)

        XCTAssertTrue(report.contains("projection workspace=\(workspaceId.uuidString) expectedExcluded=0"))
        XCTAssertTrue(report.contains("niri=excluded:1,missing:0,unexpected:1,match:false"), report)
        XCTAssertTrue(report.contains("dwindle=excluded:1,missing:0,unexpected:1,match:false"), report)
    }

    func testParkAuditExcludesEachAppHiddenAuthority() async throws {
        for worldHidden in [true, false] {
            let controller = makeController()
            let workspaceId = try XCTUnwrap(
                controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
            )
            let token = addWindow(
                pid: worldHidden ? 881_003 : 881_004,
                windowId: worldHidden ? 881_103 : 881_104,
                workspaceId: workspaceId,
                controller: controller
            )
            if worldHidden {
                controller.workspaceManager.setAppHidden(true, pid: token.pid, source: .service)
            } else {
                controller.axManager.setMacOSAppHidden(
                    true, pid: token.pid, entries: [(pid: token.pid, windowId: token.windowId)]
                )
            }
            defer {
                if worldHidden {
                    controller.workspaceManager.setAppHidden(false, pid: token.pid, source: .service)
                } else {
                    controller.axManager.setMacOSAppHidden(
                        false, pid: token.pid, entries: [(pid: token.pid, windowId: token.windowId)]
                    )
                }
            }
            beginParkCapture(generation: 1)
            defer { endParkCapture() }

            let layout = controller.layoutRefreshController
            layout.auditParkVisibility(displayId: 1) { _ in
                XCTFail("App-hidden windows should not be queried")
                return nil
            }
            let audit = try XCTUnwrap(layout.layoutState.parkAuditTask)
            await audit.value

            let dump = ParkVisibilityAudit.shared.dump()
            XCTAssertTrue(dump.contains("visible=[]"))
            XCTAssertTrue(dump.contains("strays=none"))
            XCTAssertTrue(dump.contains("parked=0 appHidden=1"))
        }
    }

    func testParkAuditBatchesEligibleBoundsAndKeepsSingleFlight() async throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let hidden = addWindow(pid: 881_301, windowId: 881_401, workspaceId: workspaceId, controller: controller)
        let missing = addWindow(pid: 881_301, windowId: 881_402, workspaceId: workspaceId, controller: controller)
        let tiled = addWindow(pid: 881_301, windowId: 881_403, workspaceId: workspaceId, controller: controller)
        let floating = addWindow(pid: 881_301, windowId: 881_404, workspaceId: workspaceId, controller: controller)
        let hiddenState = HiddenState(proportionalPosition: .zero, referenceMonitorId: nil, reason: .scratchpad)
        controller.workspaceManager.setHiddenState(hiddenState, for: hidden)
        controller.workspaceManager.setHiddenState(hiddenState, for: missing)
        XCTAssertTrue(controller.workspaceManager.setWindowMode(.floating, for: floating))

        FrameApplyTrace.shared.beginCapture()
        beginParkCapture(generation: 1)
        defer {
            endParkCapture()
            FrameApplyTrace.shared.endCapture()
        }
        let layout = controller.layoutRefreshController
        var queries: [Set<UInt32>] = []
        layout.auditParkVisibility(displayId: 1) { ids in
            queries.append(ids)
            await Task.yield()
            XCTAssertEqual(ParkVisibilityAudit.shared.dump(), "none")
            layout.layoutState.lastParkAuditTime = 0 // Make the competing tick eligible for the time gate.
            layout.auditParkVisibility(displayId: 2) { _ in
                XCTFail("Another audit must not start while the batch is pending")
                return nil
            }
            XCTAssertEqual(layout.layoutState.lastParkAuditTime, 0)
            controller.workspaceManager.setHiddenState(hiddenState, for: tiled)
            return .init(bounds: [881_401: .zero, 881_403: .zero], startedNs: 10, sampledNs: 20)
        }
        XCTAssertTrue(queries.isEmpty)
        let audit = try XCTUnwrap(layout.layoutState.parkAuditTask)
        await audit.value

        XCTAssertEqual(queries, [Set([881_401, 881_402, 881_403])])
        XCTAssertNil(layout.layoutState.parkAuditTask)
        let dump = ParkVisibilityAudit.shared.dump()
        XCTAssertTrue(dump.contains("disp=1 laggards=none strays=881403:"), dump)
        XCTAssertTrue(dump.contains("visible=[881403,881404] parked=1 appHidden=0"), dump)
        let samples = FrameApplyTrace.shared.dump().split(separator: "\n").filter {
            $0.contains("event=outcome=hidden-park-sample")
        }
        XCTAssertEqual(samples.count, 2)
        XCTAssertTrue(samples.contains { $0.contains("win=881402") && $0.contains("observed=nil") })
        XCTAssertTrue(samples.allSatisfy { $0.contains("t_ns=20") && $0.contains("read_start_ns=10") })
    }

    func testParkAuditDiscardsPendingBatchOnResetOrCaptureRestart() async throws {
        for reset in [true, false] {
            let controller = makeController()
            let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
            _ = addWindow(pid: 881_302, windowId: 881_405, workspaceId: workspaceId, controller: controller)
            beginParkCapture(generation: 1)
            defer { endParkCapture() }

            let layout = controller.layoutRefreshController
            layout.auditParkVisibility(displayId: 1) { _ in
                await Task.yield()
                if reset {
                    layout.resetState()
                    XCTAssertTrue(Task.isCancelled)
                } else {
                    self.endParkCapture()
                    self.beginParkCapture(generation: 2)
                }
                layout.layoutState.lastParkAuditTime = 0
                layout.auditParkVisibility(displayId: 2) { _ in
                    XCTFail("Invalidating the audit must not free its slot before the read returns")
                    return nil
                }
                XCTAssertEqual(layout.layoutState.lastParkAuditTime, 0)
                return .init(bounds: [:], startedNs: 10, sampledNs: 20)
            }
            let pending = try XCTUnwrap(layout.layoutState.parkAuditTask)
            await pending.value
            XCTAssertEqual(ParkVisibilityAudit.shared.dump(), "none")
            XCTAssertNil(layout.layoutState.parkAuditTask)

            layout.auditParkVisibility(displayId: 3) { _ in
                .init(bounds: [:], startedNs: 30, sampledNs: 40)
            }
            let fresh = try XCTUnwrap(layout.layoutState.parkAuditTask)
            await fresh.value
            XCTAssertTrue(ParkVisibilityAudit.shared.dump().contains("disp=3"))
        }
    }

    private func beginParkCapture(generation: UInt64) {
        ParkVisibilityAudit.shared.beginCapture()
        FrameEffectTraceContext.beginCapture(generation: generation)
    }

    private func endParkCapture() {
        FrameEffectTraceContext.endCapture()
        ParkVisibilityAudit.shared.endCapture()
    }

    func testParkAuditReadsAllItsWindowsInOneQuery() async throws {
        let controller = makeController()
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let shown = addWindow(pid: 881_005, windowId: 881_105, workspaceId: workspaceId, controller: controller)
        let parked = addWindow(pid: 881_006, windowId: 881_106, workspaceId: workspaceId, controller: controller)
        controller.workspaceManager.setHiddenState(
            HiddenState(proportionalPosition: .zero, referenceMonitorId: nil, reason: .layoutTransient(.right)),
            for: parked
        )
        var queries: [Set<UInt32>] = []
        beginParkCapture(generation: 1)
        defer { endParkCapture() }
        let layout = controller.layoutRefreshController
        layout.auditParkVisibility(displayId: 1) { ids in
            queries.append(ids)
            return .init(
                bounds: [
                    UInt32(shown.windowId): CGRect(x: 0, y: 0, width: 400, height: 300),
                    UInt32(parked.windowId): CGRect(x: -100_000, y: -100_000, width: 400, height: 300)
                ],
                startedNs: 10, sampledNs: 20
            )
        }
        let pending = try XCTUnwrap(layout.layoutState.parkAuditTask)
        await pending.value

        XCTAssertEqual(queries.count, 1)
        XCTAssertEqual(Set(queries.first ?? []), [UInt32(shown.windowId), UInt32(parked.windowId)])
        let dump = ParkVisibilityAudit.shared.dump()
        XCTAssertTrue(dump.contains("visible=[\(shown.windowId)]"), dump)
        XCTAssertTrue(dump.contains("parked=1"), dump)
    }

    private func makeController() -> WMController {
        let root = TestTemporaryDirectory.make(prefix: "OmniWMAppVisibilityDiagnosticsTests")
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        return WMController(settings: settings)
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> WindowToken {
        controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
    }
}
