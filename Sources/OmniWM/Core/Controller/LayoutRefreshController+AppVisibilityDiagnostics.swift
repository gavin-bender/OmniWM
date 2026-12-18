// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Dispatch
import Foundation
import QuartzCore

extension LayoutRefreshController.ScheduledRefresh {
    var visibilityTraceVisibility: AppVisibilityTrace.Visibility? {
        let resolvedReason = kind == .visibilityRefresh ? reason : visibilityReason
        let visibility: AppVisibilityTrace.Visibility? = switch resolvedReason {
        case .appHidden:
            .hidden
        case .appUnhidden:
            .visible
        default:
            nil
        }
        return visibility
    }
}

extension LayoutRefreshController {
    func recordVisibilityRefresh(
        _ refresh: ScheduledRefresh,
        outcome: AppVisibilityTrace.Outcome,
        reason: AppVisibilityTrace.Reason? = nil
    ) {
        guard let visibility = refresh.visibilityTraceVisibility,
              AppVisibilityTrace.isActive
        else {
            return
        }
        AppVisibilityTrace.record(
            .refresh,
            visibility: visibility,
            outcome: outcome,
            affectedWorkspaceCount: refresh.affectedWorkspaceIds.count,
            reason: reason,
            source: .layoutRefresh
        )
    }

    func auditParkVisibility(
        displayId: CGDirectDisplayID,
        queryBounds: @escaping @MainActor (Set<UInt32>) async throws -> SkyLight.WindowBoundsSample? = {
            try await SkyLight.shared.queryWindowBoundsDeferred(windowIds: $0)
        }
    ) {
        guard ParkVisibilityAudit.shared.isActive, layoutState.parkAuditTask == nil else { return }
        let now = CACurrentMediaTime()
        guard now - layoutState.lastParkAuditTime >= 0.1 else { return }
        // Both traces run in the same problem capture. Retain its identity across the deferred read.
        let captureId = FrameEffectTraceContext.originForSubmission().effectId
        guard FrameEffectTraceContext.isCurrentCapture(identifier: captureId) else { return }
        layoutState.lastParkAuditTime = now
        layoutState.parkAuditTask = Task { @MainActor [weak self] in
            defer { self?.layoutState.parkAuditTask = nil }
            guard !Task.isCancelled, ParkVisibilityAudit.shared.isActive,
                  FrameEffectTraceContext.isCurrentCapture(identifier: captureId),
                  let snapshot = self?.parkAuditSnapshot()
            else { return }

            let startedNs = DispatchTime.now().uptimeNanoseconds
            let sample: SkyLight.WindowBoundsSample? = if snapshot.windowIds.isEmpty {
                nil
            } else {
                try? await queryBounds(snapshot.windowIds)
            }
            guard !Task.isCancelled, self?.controller != nil, ParkVisibilityAudit.shared.isActive,
                  FrameEffectTraceContext.isCurrentCapture(identifier: captureId)
            else { return }

            snapshot.record(
                mediaTime: now, displayId: displayId, bounds: sample?.bounds ?? [:],
                startedNs: sample?.startedNs ?? startedNs,
                sampledNs: sample?.sampledNs ?? DispatchTime.now().uptimeNanoseconds
            )
        }
    }

    private func parkAuditSnapshot() -> ParkAuditSnapshot? {
        guard let controller else { return nil }
        let workspaceManager = controller.workspaceManager
        let axManager = controller.axManager
        let traceFrames = FrameApplyTrace.shared.isActive
        var snapshot = ParkAuditSnapshot(monitorFrames: workspaceManager.monitors.map(\.frame))
        for entry in workspaceManager.allEntries() {
            if workspaceManager.isAppHidden(pid: entry.pid) || axManager.macOSHiddenAppPIDs.contains(entry.pid) {
                snapshot.appHiddenCount += 1
                continue
            }
            guard let windowId = UInt32(exactly: entry.windowId) else { continue }
            if let hidden = workspaceManager.hiddenState(for: entry.token) {
                let trace: ParkAuditSnapshot.HiddenFrameTrace? = if traceFrames {
                    ParkAuditSnapshot.HiddenFrameTrace(entry: entry, hidden: hidden, controller: controller)
                } else {
                    nil
                }
                snapshot.hidden.append((windowId, trace))
                snapshot.windowIds.insert(windowId)
            } else {
                snapshot.visible.append(entry.windowId)
                guard entry.mode == .tiling else { continue }
                let expectations = [
                    axManager.lastAppliedFrame(for: entry.windowId)?.origin,
                    axManager.pendingFrameWrite(for: entry.windowId)?.origin,
                    axManager.skyLightLivePosition(for: entry.windowId)
                ].compactMap(\.self)
                snapshot.tiled.append((windowId, expectations))
                snapshot.windowIds.insert(windowId)
            }
        }
        return snapshot
    }
}

@MainActor
private struct ParkAuditSnapshot {
    struct HiddenFrameTrace {
        let token: WindowToken
        let outcome: String
        let target: CGRect?
        let confirmed: CGRect?
        let requestId: AXFrameRequestId
        let traceRequestId: UInt64

        @MainActor
        init(entry: WindowState, hidden: HiddenState, controller: WMController) {
            let axManager = controller.axManager
            let handle = controller.workspaceManager.handle(for: entry.token).map(ObjectIdentifier.init)
            let request = axManager.pendingParkFrameRequest(for: entry.windowId)
            token = entry.token
            outcome = "outcome=hidden-park-sample reason=\(hidden.reason) handle=\(String(describing: handle))"
                + " pending=\(axManager.pendingParkWindowIds.contains(entry.windowId))"
            target = axManager.parkTargetFrame(for: entry.windowId)
            confirmed = axManager.verifiedParkFrame(for: entry.windowId)
            requestId = request?.requestId ?? 0
            traceRequestId = request?.traceRequestId ?? 0
        }

        func record(frame: CGRect?, startedNs: UInt64, sampledNs: UInt64) {
            FrameApplyTrace.recordEvent(
                pid: token.pid, windowId: token.windowId, outcome: outcome,
                target: target, observed: frame, confirmed: confirmed,
                requestId: requestId, traceRequestId: traceRequestId,
                lane: .park, uptimeNs: sampledNs, readStartedNs: startedNs
            )
        }
    }

    let monitorFrames: [CGRect]
    var windowIds: Set<UInt32> = []
    var hidden: [(id: UInt32, trace: HiddenFrameTrace?)] = []
    var tiled: [(id: UInt32, expectations: [CGPoint])] = []
    var visible: [Int] = []
    var appHiddenCount = 0

    func record(
        mediaTime: CFTimeInterval, displayId: CGDirectDisplayID, bounds: [UInt32: CGRect],
        startedNs: UInt64, sampledNs: UInt64
    ) {
        var laggards: [String] = []
        var parkedCount = 0
        for (id, trace) in hidden {
            let frame = bounds[id].map { ScreenCoordinateSpace.toAppKit(rect: $0) }
            trace?.record(frame: frame, startedNs: startedNs, sampledNs: sampledNs)
            guard let frame else { continue }
            let overlap = monitorFrames
                .map { $0.intersection(frame) }
                .filter { !$0.isNull && !$0.isEmpty }
                .max { $0.width * $0.height < $1.width * $1.height }
            if let overlap, overlap.width > 16, overlap.height > 16 {
                laggards.append("\(id):\(Int(overlap.width))x\(Int(overlap.height))@\(TraceFormat.point(frame.origin))")
            } else {
                parkedCount += 1
            }
        }
        var strays: [String] = []
        let strayEpsilon: CGFloat = 32
        for (id, expectations) in tiled {
            guard let bounds = bounds[id] else { continue }
            let origin = ScreenCoordinateSpace.toAppKit(rect: bounds).origin
            let matchesExpectation = expectations.contains {
                abs($0.x - origin.x) <= strayEpsilon && abs($0.y - origin.y) <= strayEpsilon
            }
            if !matchesExpectation {
                let expected = expectations.first.map { TraceFormat.point($0) } ?? "none"
                strays.append("\(id):\(TraceFormat.point(origin))→\(expected)")
            }
        }
        ParkVisibilityAudit.shared.record(ParkVisibilityAudit.Record(
            mediaTime: mediaTime, displayId: displayId, laggards: laggards, strays: strays,
            visible: visible.sorted(), parkedCount: parkedCount, appHiddenCount: appHiddenCount
        ))
    }
}
