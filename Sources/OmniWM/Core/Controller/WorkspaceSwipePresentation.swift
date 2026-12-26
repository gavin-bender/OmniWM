// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class WorkspaceSwipePresentation {
    weak var refreshController: LayoutRefreshController?
    var preparation: Preparation?
    private(set) var flights: [Monitor.ID: Flight] = [:]
    private weak var gestureFlight: Flight?
    var pendingSlideResets: [WindowToken: AXWindowRef] = [:]
    var pendingBatchCancelHides: Set<WindowToken> = []
    var pendingPhysicalRestores: [WindowToken: (member: LiveWorkspaceSlide.Member, workspace: WorkspaceDescriptor.ID)] = [:]
    var retiredSlideWindows: [WindowToken: AXWindowRef] = [:]
    var slideAuditTask: Task<Void, Never>?
    private var captureFreeContact: (flight: Flight, canAnimate: Bool)?
    private var pendingPreviewMonitorId: Monitor.ID?
    private var chainMonitorId: Monitor.ID?
    private var latestSerial = 0
    private var latestGestureMonitorId: Monitor.ID?
    private var focusOwed = false
    private var deferredQueueFocus: (serial: Int, intent: IntentID?)?
    var replayingSwitches: (monitorId: Monitor.ID, remaining: ArraySlice<PendingSwitch>)?
    var pendingFlight: Flight? {
        didSet {
            if let oldValue { previews[oldValue.preparation.monitor.id]?.onFrameAvailable = nil }
        }
    }

    var previews: [Monitor.ID: WorkspaceSwipePreview] = [:]
    var unclaimedPreview: WorkspaceSwipePreview?
    let previewFactory: (@MainActor (WMController) -> WorkspaceSwipePreview)?
    let mediaTimeProvider: () -> TimeInterval
    var handoffWindowInfo: @MainActor (Set<UInt32>) async throws -> [UInt32: WindowServerInfo]? = {
        try await SkyLight.shared.queryWindowInfoDeferred(windowIds: $0, includeOrderedIn: true)
    }

    var handoffSleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    init(
        refreshController: LayoutRefreshController,
        previewSurface: WorkspaceSwipePreview? = nil,
        previewFactory: (@MainActor (WMController) -> WorkspaceSwipePreview)? = nil,
        mediaTimeProvider: @escaping () -> TimeInterval = CACurrentMediaTime
    ) {
        self.refreshController = refreshController
        unclaimedPreview = previewSurface
        self.previewFactory = previewFactory
        self.mediaTimeProvider = mediaTimeProvider
    }

    var controller: WMController? {
        refreshController?.controller
    }

    var flight: Flight? {
        gestureFlight.flatMap { isCurrent($0) ? $0 : nil }
    }

    var hasPresentation: Bool {
        !flights.isEmpty || captureFreeContact != nil
    }

    func hasDisplayWork(_ displayId: CGDirectDisplayID) -> Bool {
        flights.values.contains { hasDisplayWork($0, displayId) }
    }

    private func hasDisplayWork(_ flight: Flight, _ displayId: CGDirectDisplayID) -> Bool {
        flight.preparation.monitor.displayId == displayId
            && (!flight.committing || flight.animatesAfterCommit && !flight.motionFinished)
            && (flight.motion.target != nil || flight.carry != nil || flight.liveSlide?.followsDisplayLink == true)
    }

    func prepare(monitorId: Monitor.ID, timestamp: TimeInterval, waitForDirection: Bool = false) -> Bool {
        gestureFlight = nil
        captureFreeContact = nil
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        let mediaTime = mediaTimeProvider()
        pendingFlight = nil
        let existing = flights[monitorId]
        if let existing, existing.committing || existing.motion.target == 1 {
            chainMonitorId = monitorId
            return false
        }
        chainMonitorId = nil
        if let existing, !existing.committing,
           existing.motion.target != nil, existing.motion.catchMotion(
               cumulativeUnits: 0, timestamp: timestamp, animationTime: mediaTime
           )
        {
            existing.progress = existing.motion.progress(at: mediaTime)
            existing.phase = .tracking
            gestureFlight = existing
            trace("caught", progress: existing.progress)
            return true
        }
        if let existing { cancel(existing, reason: "new-contact") }
        preparation = nil
        pendingPreviewMonitorId = monitorId
        if !waitForDirection { preparePreview() }
        return false
    }

    func preparePreview() {
        guard let monitorId = pendingPreviewMonitorId else { return }
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return }
        guard let preparation = makePreparation(monitorId: monitorId) else {
            stopPreparing()
            trace("fallback-geometry")
            return
        }
        self.preparation = preparation
        if controller.settings.usesLiveWorkspaceSwipes { return }
        let surface = previewSurface(controller, for: monitorId)
        surface.captureSource(
            monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
        )
        surface.warm(
            source: preparation.source.items,
            destination: (preparation.previous?.items ?? []) + (preparation.next?.items ?? []),
            monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
        )
    }

    @discardableResult
    func begin(
        axis: WorkspaceSwipeAxis, cumulative: Double, timestamp: TimeInterval,
        recognitionMovement: SwipeEvent? = nil, directTouch: Bool = false
    ) -> Bool {
        pendingFlight = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        preparePreview()
        let (preparation, predecessor) = beginPreparation()
        guard let isNext = TrackpadGestureIntent.isNextWorkspace(
            axis: axis, displacement: cumulative, naturalDirection: controller.settings.gestures.invertDirection
        ) else { return predecessor != nil }
        let projected = preparation.flatMap { (isNext ? $0.next : $0.previous) ?? createdDestination(isNext: isNext, from: $0) }
        guard let preparation, let destination = projected, destination.id != preparation.source.id else {
            guard let predecessor else { return false }
            if predecessor.captureFree {
                // Geometry may be unavailable until the preceding switch lands. Keep
                // measuring the contact and resolve real windows when its turn arrives.
                let monitor = predecessor.preparation.monitor
                let sourceId = predecessor.pendingSwitches.last?.target ?? predecessor.destination.id
                if let target = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                    isNext: isNext, from: sourceId, on: monitor.id, createIfNeeded: true
                ), target.id != sourceId {
                    let source = Workspace(id: sourceId, items: [])
                    let deferred = Preparation(monitor: monitor, frame: monitor.visibleFrame, source: source, previous: nil, next: nil)
                    let flight = Flight(preparation: deferred, destination: Workspace(id: target.id, items: []), axis: axis,
                                        cumulative: cumulative, isNext: isNext, timestamp: timestamp,
                                        recognitionMovement: recognitionMovement, directTouch: directTouch, captureFree: true)
                    captureFreeContact = (flight, true)
                    predecessor.motion.expediteLanding(at: mediaTimeProvider())
                }
                return true
            }
            return refuseOrFallBack(from: predecessor, axis: axis, cumulative: cumulative)
        }
        if controller.settings.usesLiveWorkspaceSwipes {
            let flight = Flight(preparation: preparation, destination: destination, axis: axis, cumulative: cumulative,
                                isNext: isNext, timestamp: timestamp, recognitionMovement: recognitionMovement,
                                directTouch: directTouch, captureFree: true)
            captureFreeContact = (flight, true)
            predecessor?.motion.expediteLanding(at: mediaTimeProvider())
            _ = update(cumulative: cumulative, timestamp: timestamp)
            return true
        }
        let preview = previewSurface(controller, for: preparation.monitor.id)
        if let predecessor,
           let handled = handOff(from: predecessor, into: preparation, toward: destination, using: preview)
        {
            return handled
        }
        if self.preparation == nil {
            self.preparation = preparation
            preview.warm(
                source: preparation.source.items, destination: destination.items,
                monitor: preparation.monitor, workingFrame: preparation.frame, sourceWorkspace: preparation.source.id
            )
        }
        let flight = Flight(
            preparation: preparation,
            destination: destination,
            axis: axis,
            cumulative: cumulative,
            isNext: isNext,
            timestamp: timestamp,
            recognitionMovement: recognitionMovement
        )
        guard participantsAreCurrent(flight) else {
            if predecessor != nil { preview.stop() }
            trace("fallback-participants")
            return false
        }
        guard predecessor != nil || show(preview, for: flight) else {
            awaitPreview(preview, for: flight)
            return false
        }
        startTracking(flight, after: predecessor, controller: controller)
        return true
    }

    func startTracking(_ flight: Flight, after predecessor: Flight?, controller: WMController) {
        install(flight, after: predecessor)
        controller.surfaceReconciler.reconcileWorkspacePresentationNow()
        present(flight, at: mediaTimeProvider())
    }

    @discardableResult
    func update(cumulative: Double, timestamp: TimeInterval) -> Bool {
        if let contact = captureFreeContact {
            let tracked = contact.flight
            tracked.motion.update(cumulativeUnits: cumulative * tracked.inputSign, timestamp: timestamp)
            resumeContact(on: tracked.preparation.monitor.id)
            return true
        }
        if let pendingFlight {
            pendingFlight.motion.update(cumulativeUnits: cumulative * pendingFlight.inputSign, timestamp: timestamp)
            return false
        }
        guard let flight, !flight.committing, flight.motion.target == nil else { return false }
        // Display-paced slides validate membership on the next tick before touching windows.
        if flight.liveSlide?.followsDisplayLink == true {
            flight.motion.update(cumulativeUnits: cumulative * flight.inputSign, timestamp: timestamp)
            return true
        }
        guard participantsAreCurrent(flight), controller?.motionPolicy.animationsEnabled == true else {
            if flight.liveSlide != nil, controller?.motionPolicy.animationsEnabled == true {
                flight.motion.update(cumulativeUnits: cumulative * flight.inputSign, timestamp: timestamp)
                liveRendererInterrupted(flight, reason: "live-participants-changed")
            } else {
                cancel(flight, reason: "invalidated")
            }
            return true
        }
        flight.motion.update(cumulativeUnits: cumulative * flight.inputSign, timestamp: timestamp)
        present(flight, at: mediaTimeProvider())
        return true
    }

    func resumeContact(on monitorId: Monitor.ID, afterPlacement: Bool = false) {
        guard let contact = captureFreeContact, contact.canAnimate, contact.flight.preparation.monitor.id == monitorId,
              flights[monitorId] == nil else { return }
        if afterPlacement {
            // During a preceding switch the projected workspaces may be empty or
            // parked. Resolve them once ownership transfers, preserving finger travel.
            let monitor = contact.flight.preparation.monitor
            guard let source = makeWorkspace(contact.flight.preparation.source.id, monitor: monitor, active: true, liveFrames: false),
                  let destination = makeWorkspace(contact.flight.destination.id, monitor: monitor, active: false) else {
                captureFreeContact = (contact.flight, false)
                return
            }
            contact.flight.refreshGeometry(source: source, destination: destination)
        }
        guard participantsAreCurrent(contact.flight) else { return }
        // Try once per contact. A rejected window set can still commit or cancel on release.
        captureFreeContact = (contact.flight, false)
        if beginLiveSlide(contact.flight) { captureFreeContact = nil }
    }

    @discardableResult
    func release(timestamp: TimeInterval, allowFlick: Bool) -> Bool {
        pendingFlight = nil
        if let contact = captureFreeContact {
            captureFreeContact = nil
            let monitor = contact.flight.preparation.monitor.id
            guard contact.flight.motion.release(timestamp: timestamp, allowFlick: allowFlick,
                                                animationTime: mediaTimeProvider()),
                  contact.flight.motion.target == 1 else { return true }
            if let previous = flights[monitor] {
                enqueue(.init(target: contact.flight.destination.id, isNext: contact.flight.isNext,
                              focusOrigin: .workspaceSlide, focusedWindow: nil, fromSwipe: true), after: previous)
            } else if controller?.workspaceManager.activeWorkspaceOrFirst(on: monitor)?.id == contact.flight.preparation.source.id {
                controller?.workspaceNavigationHandler.switchWorkspaceBySwipe(isNext: contact.flight.isNext, monitorId: monitor)
            }
            scheduleSlideAudit()
            return true
        }
        guard let flight, !flight.committing else { return false }
        guard flight.motion.release(
            timestamp: timestamp, allowFlick: allowFlick, animationTime: mediaTimeProvider(),
            motion: controller?.motionPolicy.snapshot() ?? .enabled, presentedProgress: flight.pacedReleaseProgress
        ) else {
            cancel(flight, reason: "invalid-release")
            return true
        }
        flight.phase = .settling
        if !activateDisplayLink(for: flight) {
            if flight.liveSlide != nil { liveRendererInterrupted(flight, reason: "display-link-unavailable") }
            else { cancel(flight, reason: "display-link-unavailable") }
            return true
        }
        prefetchChainTargets(after: flight)
        return true
    }

    /// Release window ownership independently of the user's decision to switch.
    func liveRendererInterrupted(_ flight: Flight, reason: String) {
        guard isCurrent(flight), let slide = flight.liveSlide, !flight.committing else { return }
        if flight.motion.target == 1 {
            // Restore the interrupted slide before layout performs the committed switch.
            let wasBatch = slide.usesBatchTransforms
            let released = finishLiveSlide(slide)
            flight.liveSlide = nil
            if wasBatch && !released {
                cancel(flight, reason: "batch-transform-release-failed")
                runPendingSwitches(after: flight)
                return
            }
            commit(flight)
        } else {
            let keepContact = self.flight === flight && flight.motion.target == nil
            cancel(flight, reason: reason)
            if keepContact { captureFreeContact = (flight, false) }
        }
    }

    func activateDisplayLink(for flight: Flight) -> Bool {
        if refreshController?
            .displayLinkActivationForTests?(flight.preparation.monitor.displayId) == true { return true }
        guard let link = refreshController?.getOrCreateDisplayLink(for: flight.preparation.monitor.displayId) else {
            return false
        }
        link.add(to: .main, forMode: .common)
        return true
    }

    func otherGestureRecognized(on monitorId: Monitor.ID) {
        noteNewestGesture(on: monitorId)
        guard chainMonitorId == nil else {
            chainMonitorId = nil
            return
        }
        cancel(reason: "other-gesture")
    }

    func noteSwitchWithoutPresentation(on monitorId: Monitor.ID) {
        if pendingFlight?.preparation.monitor.id == monitorId { pendingFlight = nil }
        noteNewestGesture(on: monitorId)
    }

    func forgetNewestGesture(onDisplay displayId: CGDirectDisplayID) {
        guard latestGestureMonitorId?.displayId == displayId else { return }
        let survivor = flights.values.max { $0.serial < $1.serial }
        latestGestureMonitorId = survivor?.preparation.monitor.id
        if let survivor { latestSerial = survivor.serial }
    }

    private func noteNewestGesture(on monitorId: Monitor.ID) {
        latestSerial += 1
        latestGestureMonitorId = monitorId
    }

    func tick(displayId: CGDirectDisplayID, timestamp: TimeInterval, frameDuration: TimeInterval = 0) {
        for flight in flights.values where hasDisplayWork(flight, displayId) {
            guard participantsAreCurrent(flight), controller?.motionPolicy.animationsEnabled == true else {
                if flight.liveSlide != nil, controller?.motionPolicy.animationsEnabled == true {
                    liveRendererInterrupted(flight, reason: "live-participants-changed")
                } else {
                    cancel(flight, reason: "invalidated")
                }
                continue
            }
            // Keep the source stationary until WindowServer observes the last
            // staging move. Keyboard input has no drag position to catch up to.
            if flight.runsWithoutFingers, let slide = flight.liveSlide, slide.isStaging, flight.phase == .settling {
                present(flight, at: timestamp, onDisplayTick: true)
                if isCurrent(flight), flight.liveSlide === slide, !slide.isStaging {
                    revealIncomingWindows(for: flight)
                    focusIncomingWindow(for: flight)
                    let motion = flight.destinationMotion(controller?.motionPolicy.snapshot() ?? .enabled)
                    flight.motion.startDestinationSpring(at: timestamp, motion: motion)
                }
                continue
            }
            // Hand the last few points to the real window placement. The toggle-based
            // compositor would otherwise expose old frames while chasing a subpixel spring.
            if flight.liveSlide?.followsDisplayLink == true, flight.phase == .settling,
               let target = flight.motion.target,
               abs(target - flight.progress) * flight.stride <= 3,
               abs(target - flight.motion.progress(at: timestamp)) * flight.stride <= 3 {
                if target == 1 { commit(flight) } else { cancel(flight, reason: "cancelled") }
                continue
            }
            present(flight, at: timestamp, onDisplayTick: true, frameDuration: frameDuration)
            if isCurrent(flight), flight.motion.target != nil, flight.motion.isComplete(at: timestamp) {
                if flight.committing {
                    finishKeyboardMotion(flight)
                } else if flight.motion.target == 1 {
                    commit(flight)
                } else {
                    cancel(flight, reason: "cancelled")
                }
            }
        }
    }

    func stopPreparing(warm: Bool = false) {
        pendingPreviewMonitorId = nil
        chainMonitorId = nil
        pendingFlight = nil
        guard flight == nil else { return }
        let wasPreparing = preparation != nil
        preparation = nil
        if !warm || wasPreparing {
            for (monitorId, preview) in previews where flights[monitorId] == nil {
                preview.stop()
            }
        }
        if warm {
            refreshController?.collectUnusedWorkspacesIfIdle()
            if wasPreparing { warmPreviews() }
        }
    }
}

extension WorkspaceSwipePresentation {
    private func beginPreparation() -> (Preparation?, predecessor: Flight?) {
        guard let chainMonitorId else { return (currentPreparation(), nil) }
        self.chainMonitorId = nil
        if let existing = flights[chainMonitorId] {
            var source = existing.destination
            if let pending = existing.pendingSwitches.last {
                guard let projected = makeWorkspace(pending.target, monitor: existing.preparation.monitor, active: false)
                else { return (nil, existing) }
                source = projected
            }
            return (makePreparation(monitorId: chainMonitorId, chainedSource: source), existing)
        }
        if controller?.settings.usesLiveWorkspaceSwipes == true {
            return (makePreparation(monitorId: chainMonitorId), nil)
        }
        return (currentPreparation() ?? makePreparation(monitorId: chainMonitorId), nil)
    }

    func show(_ preview: WorkspaceSwipePreview, for flight: Flight) -> Bool {
        let preparation = flight.preparation
        guard preview.begin(
            source: preparation.source.items,
            destination: flight.destination.items,
            monitor: preparation.monitor,
            workingFrame: preparation.frame,
            sourceWorkspace: preparation.source.id,
            sourceImmersive: preparation.source.immersive,
            destinationImmersive: flight.destination.immersive
        ) else { return false }
        preview.startPresentationCaptures()
        return true
    }

    func install(_ flight: Flight, after predecessor: Flight?, tracksGesture: Bool = true) {
        let monitor = flight.preparation.monitor
        // A queued live slide can front its destination inside beginLiveSlide,
        // before control returns to the queue.
        if let replayingSwitches, replayingSwitches.monitorId == monitor.id {
            flight.pendingSwitches.append(contentsOf: replayingSwitches.remaining)
        }
        if pendingFlight?.preparation.monitor.id == monitor.id { pendingFlight = nil }
        if let controller, controller.settings.workspaces.focusBorderFadeIn {
            controller.surfaceReconciler.cancelWorkspaceBorderFade()
        }
        refreshController?.stopScrollAnimation(for: monitor.displayId)
        refreshController?.stopDwindleAnimation(for: monitor.displayId)
        if let predecessor {
            flight.chained = true
            flight.carry = { predecessor.residual(at: $0) }
            _ = activateDisplayLink(for: flight)
        }
        noteNewestGesture(on: monitor.id)
        flight.serial = latestSerial
        if flight.captureFree, let manager = controller?.workspaceManager,
           let incoming = flight.focusedWindow?.id ?? manager.resolveWorkspaceFocusToken(in: flight.destination.id),
           flight.destination.items.contains(where: { $0.token == incoming }) {
            let outgoing = manager.borderFocusToken.flatMap {
                manager.workspace(for: $0) == flight.preparation.source.id ? $0 : nil
            }
            flight.borderTargets = (outgoing, incoming)
        }
        flights[monitor.id] = flight
        if tracksGesture { gestureFlight = flight }
        trace(predecessor == nil ? "began" : "chained", for: flight)
    }

    func cancel(reason: String) {
        if captureFreeContact != nil {
            captureFreeContact = nil
            return
        }
        guard let flight else {
            stopPreparing()
            return
        }
        cancel(flight, reason: reason)
    }

    func cancelAll(reason: String) {
        captureFreeContact = nil
        focusOwed = false
        deferredQueueFocus = nil
        for flight in Array(flights.values) {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        stopPreparing()
        auditRetiredSlides()
    }

    // A renderer can release its window transforms before the workspace switch commits.
    // Transfer the bars only once the active workspace is known, before uncovering it.
    private func settleTabRails(for flight: Flight) {
        guard let controller else { return }
        let rails = flight.preparation.source.items.compactMap(\.tabRail) + flight.destination.items.compactMap(\.tabRail)
        guard !rails.isEmpty else { return }
        controller.surfaceReconciler.finishSwipeRails(rails)
    }

    func cancel(_ flight: Flight, reason: String, keepingPreview: Bool = false, settlingFocus: Bool = true) {
        let monitorId = flight.preparation.monitor.id
        guard flights[monitorId] === flight else { return }
        flight.landingTask?.cancel()
        flight.landingTask = nil
        if let slide = flight.liveSlide {
            let committed = flight.committing && controller?.workspaceManager.activeWorkspace(on: monitorId)?.id == flight.destination.id
            finishLiveSlide(slide, keepingIncomingPlacement: committed)
        }
        flight.liveSlide = nil
        flights[monitorId] = nil
        refreshController?.resumeDeferredSwipeLayout(on: monitorId, committed: flight.committing)
        restoreFocusIfSlideAborted(flight)
        flight.handoff?.cancel()
        flight.settlement?.onChange = nil
        controller?.axManager.workspaceFrameSettlements.removeAll { $0 === flight.settlement }
        if !keepingPreview {
            settleTabRails(for: flight)
            previews[monitorId]?.stop()
        }
        if preparation?.monitor.id == monitorId { preparation = nil }
        trace(reason, progress: flight.progress, flightSerial: flight.serial)
        controller?.surfaceReconciler.noteWorldChanged()
        refreshController?.stopDisplayLinkIfIdle(for: flight.preparation.monitor.displayId)
        if settlingFocus, flight.serial == latestSerial, !flight.committing, reason != "chained",
           focusOwed || flights.values.contains(where: { $0.preparation.monitor.id != monitorId })
        {
            settleOwedFocus(on: flight.preparation.monitor)
        }
        if flight.pendingSwitches.isEmpty, ["completed", "placement-failed", "handoff-unconfirmed", "cancelled"].contains(reason) {
            refreshController?.collectUnusedWorkspacesIfIdle()
            warmPreviews()
        }
    }

    func checkSettlement() {
        for flight in Array(flights.values) {
            guard flight.committing, let settlement = flight.settlement, settlement.isSettled else { continue }
            if settlement.tokens.contains(where: {
                refreshController?.hasPendingRevealTransaction(for: $0.windowId) == true
            }) { continue }
            confirmHandoff(flight)
        }
    }

    func didSubmitPlacement() {
        guard let flight else { return }
        didSubmitPlacement(flight)
    }

    func didSubmitPlacement(_ flight: Flight) {
        guard isCurrent(flight), flight.committing else { return }
        flight.settlement?.seal()
    }

    func commit(_ flight: Flight) {
        let monitor = flight.preparation.monitor
        guard let controller, let refreshController,
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == flight.preparation.source.id
        else {
            cancel(flight, reason: "superseded")
            return
        }
        guard isCurrent(flight) else { return }
        // An interrupted spring has no final image to preserve. During a normal
        // landing keep each window at its last visible position until it is placed.
        if let slide = flight.liveSlide, slide.usesBatchTransforms {
            switch slide.prepareBatchCommit() {
            case .waiting: return
            case .failed:
                cancel(flight, reason: "batch-transform-release-failed")
                runPendingSwitches(after: flight)
                return
            case .ready: break
            }
        } else if let slide = flight.liveSlide, slide.followsDisplayLink, abs(1 - flight.progress) > 0.025 {
            let released = finishLiveSlide(slide)
            flight.liveSlide = nil
            guard released else {
                cancel(flight, reason: "transform-release-failed")
                return
            }
        }
        let takesFocus = flight.serial == latestSerial || latestGestureMonitorId == monitor.id
        flight.phase = .committing
        previews[monitor.id]?.freezeSource()
        let settlement =
            AXFrameSettlement(tokens: Set(controller.workspaceManager.entries(in: flight.destination.id).map(\.token)))
        flight.settlement = settlement
        settlement.onChange = { [weak self] in self?.checkSettlement() }
        controller.axManager.workspaceFrameSettlements.append(settlement)
        controller.workspaceNavigationHandler.saveNiriViewportState(for: flight.preparation.source.id)
        guard isCurrent(flight) else { return }
        if let slide = flight.liveSlide, let landing = slide.beginLanding() {
            flight.landingTask = Task { [weak self, weak flight] in
                await landing.value
                guard !Task.isCancelled, let self, let flight, isCurrent(flight), flight.liveSlide === slide else { return }
                finishLiveSlide(slide, keepingIncomingPlacement: true)
                flight.liveSlide = nil
                self.controller?.surfaceReconciler.noteBorderChanged()
            }
        }
        guard controller.workspaceManager.setActiveWorkspace(
            flight.destination.id, on: monitor.id, updateInteractionMonitor: takesFocus
        ) else {
            flight.phase = .settling
            cancel(flight, reason: "commit-failed")
            return
        }
        // Workspace activation synchronously invalidates the world and may
        // have retired this flight before returning.
        guard isCurrent(flight) else { return }
        if flight.captureFree { settleTabRails(for: flight) }
        flight.liveSlide?.finishHostedWindows(committed: true)
        if let slide = flight.liveSlide {
            if !slide.followsDisplayLink { flight.liveSlide = nil }
        }
        trace(takesFocus ? "committed" : "committed-background", progress: flight.progress, flightSerial: flight.serial)
        let placementSubmitted: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight else { return }
            didSubmitPlacement(flight)
        }
        let placementInvalidated: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight, isCurrent(flight) else { return }
            cancel(flight, reason: "placement-invalidated")
            runPendingSwitches(after: flight)
        }
        let defersFocus = takesFocus && flight.captureFree && !flight.pendingSwitches.isEmpty
        if takesFocus && !defersFocus {
            focusOwed = false
            deferredQueueFocus = nil
            controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
                targetWorkspaceId: flight.destination.id, monitor: monitor, startScrollAnimation: false,
                focusOrigin: flight.focusOrigin,
                preferredWindow: flight.focusedWindow,
                previouslyFronted: flight.earlyFocus?.target,
                deferExternalFronting: flight.captureFree && !flight.isKeyboard,
                placementSubmitted: placementSubmitted, placementInvalidated: placementInvalidated,
                tracePreview: tracePreview(for: flight), keyboardFlight: flight.isKeyboard ? .init(flight) : nil
            )
        } else {
            if defersFocus {
                deferredQueueFocus = (flight.serial, controller.intentLedger.newestFocusIntentId())
                focusOwed = true
            } else {
                focusOwed = flights.values.contains { $0.serial > flight.serial }
            }
            refreshController.stopScrollAnimation(for: monitor.displayId)
            refreshController.commitWorkspaceTransition(
                postLayout: placementSubmitted,
                postLayoutInvalidated: backgroundInvalidation(consume placementInvalidated, for: flight)
            )
            if !focusOwed { keepFocusOffHiddenWorkspace(flight.preparation.source.id) }
        }
        flight.phase = .waitingForPlacement
        refreshController.stopDisplayLinkIfIdle(for: monitor.displayId)
    }

    func isLandingWindow(_ id: Int) -> Bool {
        flights.values.contains { $0.committing && $0.liveSlide?.ownsTranslation(for: id) == true }
    }

    func focusIncomingWindow(for flight: Flight) {
        // Let a released swipe finish its spring before activating a hosted app.
        // AppKit activation can block even when no external AX window is raised.
        guard flight.isKeyboard, let controller, isCurrent(flight), flight.serial == latestSerial,
              flight.pendingSwitches.isEmpty,
              flight.liveSlide?.followsDisplayLink == true, flight.earlyFocus == nil,
              controller.intentLedger.activeManagedRequest == nil,
              controller.workspaceManager.systemModalFocusToken == nil,
              let source = controller.workspaceManager.nativeManagedFocusToken,
              controller.workspaceManager.workspace(for: source) == flight.preparation.source.id,
              let target = flight.focusedWindow?.id
              ?? controller.workspaceManager.resolveWorkspaceFocusToken(in: flight.destination.id),
              flight.liveSlide?.isHoldingOffscreen(target) != true,
              let item = flight.destination.items.first(where: { $0.token == target }),
              let entry = controller.workspaceManager.entry(for: item.handle),
              // Raising an external app can block for several display periods
              // at finger release. The ordinary landing handoff focuses it.
              entry.axRef == nil,
              controller.nativeWindowHasFocus(source)
        else { return }
        flight.earlyFocus = (source, target, controller.intentLedger.newestFocusIntentId())
        if !controller.performWindowFronting(entry) { flight.earlyFocus = nil }
    }

    func isEarlyFocusTarget(_ token: WindowToken) -> Bool {
        flights.values.contains { flight in
            guard !flight.committing, let early = flight.earlyFocus, early.target == token else { return false }
            return controller?.intentLedger.newestFocusIntentId() == early.intent
        }
    }

    func borderTransition() -> (outgoing: WindowToken?, incoming: WindowToken, progress: Double, viewport: CGRect)? {
        guard let manager = controller?.workspaceManager,
              manager.systemModalFocusToken == nil,
              let monitorId = latestGestureMonitorId,
              let flight = flights[monitorId], flight.serial == latestSerial,
              flight.captureFree, flight.liveSlide != nil || flight.committing,
              let targets = flight.borderTargets,
              manager.pendingFocusedToken == nil || manager.pendingFocusedToken == targets.incoming
        else { return nil }

        switch manager.nativeFocusOwner {
        case let .managed(focused):
            guard focused == targets.incoming || focused == targets.outgoing else { return nil }
        case let .external(identity):
            // App activation can arrive before the focused-window notification.
            guard identity.windowId == nil, let pid = identity.pid,
                  pid == targets.incoming.pid || pid == targets.outgoing?.pid
            else { return nil }
        case .none:
            break
        case .ownedSurface:
            return nil
        }
        return (targets.outgoing, targets.incoming, flight.progress, flight.preparation.frame)
    }

    private func restoreFocusIfSlideAborted(_ flight: Flight) {
        guard let early = flight.earlyFocus, let controller, flight.serial == latestSerial,
              controller.workspaceManager.activeWorkspace(on: flight.preparation.monitor.id)?.id == flight.preparation.source.id,
              controller.workspaceManager.workspace(for: early.source) == flight.preparation.source.id,
              controller.isManagedWindowDisplayable(early.source),
              controller.intentLedger.newestFocusIntentId() == early.intent,
              controller.nativeWindowHasFocus(early.target)
        else { return }
        let origin: ManagedFocusOrigin = flight.focusOrigin == .pointerWorkspaceSlide
            ? .pointerSelection : .keyboardOrProgrammatic
        controller.focusWindow(early.source, origin: origin)
    }

    // Incoming windows leave their parking strip before the active workspace changes.
    // WindowServer reports this intentional move through the normal park-repair path.
    func isPresentingIncomingWindow(_ token: WindowToken) -> Bool {
        flights.values.contains { flight in
            guard !flight.committing, let member = flight.liveSlide?.membersByWindowId[token.windowId] else { return false }
            return member.incoming && member.token == token
        }
    }

    func ownsKeyboardFocus(_ target: RefreshPostLayoutAction.KeyboardFocusTarget) -> Bool {
        guard let flight = flights[target.monitorId], ObjectIdentifier(flight) == target.flight,
              flight.isKeyboard, flight.committing
        else { return false }
        return flight.serial == latestSerial || latestGestureMonitorId == target.monitorId
    }

    private func tracePreview(for flight: Flight) -> WorkspacePostLayoutTrace.Preview? {
        guard FrameEffectTraceContext.captureSessionGeneration != 0 else { return nil }
        return .init(serial: flight.serial, route: flight.isKeyboard ? .keyboardPreview : .gesturePreview)
    }

    private func backgroundInvalidation(
        _ action: consuming @escaping LayoutRefreshController.PostLayoutAction,
        for flight: Flight
    ) -> LayoutRefreshController.PostLayoutAction {
        guard let preview = tracePreview(for: flight) else { return consume action }
        return WorkspacePostLayoutTrace.observeInvalidation(
            consume action,
            transition: .init(
                destination: flight.destination.id,
                target: nil,
                preview: preview,
                hasPlacementCallback: true
            ),
            generation: FrameEffectTraceContext.captureSessionGeneration
        )
    }

    private func keepFocusOffHiddenWorkspace(_ workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, let monitorId = latestGestureMonitorId,
              let monitor = controller.workspaceManager.monitor(byId: monitorId),
              let token = controller.workspaceManager.nativeManagedFocusToken,
              controller.workspaceManager.entry(for: token)?.workspaceId == workspaceId
        else { return }
        settleOwedFocus(on: monitor)
    }

    func finishDeferredQueueFocus(after flight: Flight, replaced: Bool) {
        guard let deferred = deferredQueueFocus, deferred.serial == flight.serial else { return }
        deferredQueueFocus = nil
        let monitor = flight.preparation.monitor
        guard let controller, latestGestureMonitorId == monitor.id, latestSerial == flight.serial else { return }
        focusOwed = false
        guard !replaced, controller.workspaceManager.activeWorkspace(on: monitor.id)?.id == flight.destination.id,
              controller.intentLedger.newestFocusIntentId() == deferred.intent else { return }
        // The remaining requests went stale. The last workspace actually reached
        // still needs its usual focus handoff, including an explicit selection.
        controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: flight.destination.id, monitor: monitor, startScrollAnimation: false,
            focusOrigin: flight.focusOrigin, preferredWindow: flight.focusedWindow,
            previouslyFronted: flight.earlyFocus?.target,
            deferExternalFronting: flight.captureFree && !flight.isKeyboard
        )
    }

    private func settleOwedFocus(on monitor: Monitor) {
        focusOwed = false
        deferredQueueFocus = nil
        guard let controller, let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        else { return }
        trace("focus-owed")
        _ = controller.workspaceManager.setInteractionMonitor(monitor.id)
        controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: workspace.id, monitor: monitor, startScrollAnimation: false
        )
    }
}
