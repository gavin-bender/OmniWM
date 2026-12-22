// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    static let handoffTimeout: Duration = .milliseconds(250)

    @MainActor
    final class Handoff {
        let incoming: [UInt32: CGRect]
        let outgoing: [UInt32: CGRect]
        private let checksWindowOrder: Bool
        var readback: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var reportedWaiting = false

        var windowIds: Set<UInt32> {
            Set(incoming.keys).union(outgoing.keys)
        }

        init(flight: Flight, checksWindowOrder: Bool = false) {
            self.checksWindowOrder = checksWindowOrder
            let incoming = Self.frames(of: flight.destination.items)
            self.incoming = incoming
            let visibleArea = flight.preparation.frame
            outgoing = Self.frames(of: flight.preparation.source.items).filter {
                incoming[$0.key] == nil && Self.coverage(of: $0.value, by: visibleArea) >= 0.5
            }
        }

        func shortfalls(
            in windows: [UInt32: WindowServerInfo], expectsIncoming: (UInt32) -> Bool = { _ in true }
        ) -> [TrackpadScrollTrace.Event] {
            shortfalls(incoming, in: windows, incoming: true, expectsWindow: expectsIncoming)
                + shortfalls(outgoing, in: windows, incoming: false, expectsWindow: { _ in true })
        }

        func cancel() {
            readback?.cancel()
            deadline?.cancel()
        }

        private static func frames(of items: [WorkspaceSwipePreview.Item]) -> [UInt32: CGRect] {
            Dictionary(items.map { (UInt32($0.token.windowId), $0.frame) }, uniquingKeysWith: { first, _ in first })
        }

        private func shortfalls(
            _ expectations: [UInt32: CGRect],
            in windows: [UInt32: WindowServerInfo],
            incoming: Bool,
            expectsWindow: (UInt32) -> Bool
        ) -> [TrackpadScrollTrace.Event] {
            expectations.compactMap { id, expected in
                guard !checksWindowOrder || expectsWindow(id) else { return nil }
                let observed: CGRect
                let coverage: Double
                if let window = windows[id] {
                    observed = ScreenCoordinateSpace.toAppKit(rect: window.frame)
                    // An ordered-out window can retain a frame inside the viewport.
                    let hidden = incoming ? window.isOrderedIn != true : window.isOrderedIn == false
                    coverage = checksWindowOrder && hidden ? 0 : Self.coverage(of: expected, by: observed)
                } else {
                    guard checksWindowOrder, incoming else { return nil }
                    observed = .null
                    coverage = 0
                }
                guard (coverage >= 0.5) != incoming else { return nil }
                return .workspaceHandoff(
                    windowId: id, incoming: incoming, coverage: coverage, expected: expected, observed: observed
                )
            }
        }

        private static func coverage(of expected: CGRect, by observed: CGRect) -> Double {
            let overlap = observed.intersection(expected)
            guard !overlap.isNull, expected.width > 0, expected.height > 0 else { return 0 }
            return overlap.width * overlap.height / (expected.width * expected.height)
        }
    }

    func confirmHandoff(_ flight: Flight) {
        guard flight.handoff == nil else { return }
        let handoff = Handoff(flight: flight, checksWindowOrder: flight.liveSlide?.usesBatchTransforms == true)
        guard !handoff.windowIds.isEmpty else {
            finishHandoff(flight, confirmed: true)
            return
        }
        flight.handoff = handoff
        handoff.deadline = Task { [weak self, weak flight] in
            do { try await self?.handoffSleep(Self.handoffTimeout) } catch { return }
            guard let self, let flight else { return }
            finishHandoff(flight, confirmed: false)
        }
        readHandoffGeometry(flight)
    }

    func windowFrameChanged(_ windowId: UInt32) {
        if retiredSlideWindows.keys.contains(where: { $0.windowId == Int(windowId) }) { scheduleSlideAudit() }
        // Live handoffs already have a read in flight or a retry scheduled.
        for flight in flights.values where !flight.captureFree && flight.handoff?.windowIds.contains(windowId) == true {
            readHandoffGeometry(flight)
        }
    }

    private func readHandoffGeometry(_ flight: Flight) {
        guard let handoff = flight.handoff else { return }
        // Dock moves can publish after placement without an AX notification. Keep
        // one read loop per live handoff, bounded by the existing handoff deadline.
        handoff.readback?.cancel()
        let ids = handoff.windowIds
        handoff.readback = Task { [weak self, weak flight] in
            var delay = Duration.milliseconds(8)
            while !Task.isCancelled {
                let windows = try? await self?.handoffWindowInfo(ids)
                guard !Task.isCancelled, let self, let flight, isCurrent(flight) else { return }
                guard let windows else {
                    finishHandoff(flight, confirmed: false)
                    return
                }
                let shortfalls = handoff.shortfalls(in: windows) { id in
                    guard let token = flight.destination.items.first(where: { $0.token.windowId == Int(id) })?.token else {
                        return false
                    }
                    return controller?.workspaceManager.entry(for: token)?.workspaceId == flight.destination.id
                }
                guard !shortfalls.isEmpty else {
                    finishHandoff(flight, confirmed: true)
                    return
                }
                if !handoff.reportedWaiting {
                    handoff.reportedWaiting = true
                    trace("handoff-waiting", progress: flight.progress)
                }
                if TrackpadScrollTrace.shared.isActive {
                    for shortfall in shortfalls { TrackpadScrollTrace.record(shortfall) }
                }
                guard flight.captureFree else { return }
                do { try await Task.sleep(for: delay) } catch { return }
                delay = min(delay * 2, .milliseconds(32))
            }
        }
    }

    func finishHandoff(_ flight: Flight, confirmed: Bool) {
        guard isCurrent(flight) else { return }
        if flight.animatesAfterCommit, !flight.motionFinished {
            if confirmed || flight.deferredHandoffConfirmation == nil {
                flight.deferredHandoffConfirmation = confirmed
            }
            return
        }
        let failed = flight.settlement?.failed == true
        if confirmed, !failed, previews[flight.preparation.monitor.id]?.isVisible == true {
            controller?.surfaceReconciler.fadeFocusBorder(afterSwitchTo: flight.destination.id)
        }
        let reason = failed ? "placement-failed" : confirmed ? "completed" : "handoff-unconfirmed"
        cancel(flight, reason: reason)
        runPendingSwitches(after: flight)
    }
}
