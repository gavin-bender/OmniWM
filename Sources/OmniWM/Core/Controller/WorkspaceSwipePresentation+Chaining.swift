// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension WorkspaceSwipePresentation {
    func isCurrent(_ flight: Flight) -> Bool {
        flights[flight.preparation.monitor.id] === flight
    }

    func handOff(
        from predecessor: Flight, into preparation: Preparation, toward destination: Workspace,
        using preview: WorkspaceSwipePreview
    ) -> Bool? {
        guard predecessor.preparation.frame == preparation.frame,
              preview.replace(
                  source: preparation.source.items,
                  destination: destination.items,
                  monitor: preparation.monitor,
                  workingFrame: preparation.frame,
                  sourceImmersive: preparation.source.immersive,
                  destinationImmersive: destination.immersive
              )
        else {
            return fallBackWithoutAnimation(from: predecessor)
        }
        if !predecessor.committing { commit(predecessor) }
        guard isCurrent(predecessor), predecessor.committing else { return false }
        cancel(predecessor, reason: "chained", keepingPreview: true)
        return nil
    }

    func prefetchChainTargets(after flight: Flight) {
        let preparation = flight.preparation
        guard flight.motion.target == 1,
              let preview = previews[preparation.monitor.id],
              let next = makePreparation(monitorId: preparation.monitor.id, chainedSource: flight.destination)
        else { return }
        let forward = flight.visualSign > 0 ? next.next : next.previous
        let reverse = flight.visualSign > 0 ? next.previous : next.next
        preview.prefetch(
            shown: preparation.source.items + flight.destination.items,
            upcoming: (forward?.items ?? []) + (reverse?.items ?? []),
            monitor: next.monitor,
            workingFrame: next.frame
        )
    }

    func refuseOrFallBack(from predecessor: Flight, axis: WorkspaceSwipeAxis, cumulative: Double) -> Bool {
        guard let controller,
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis, displacement: cumulative, naturalDirection: controller.settings.gestures.invertDirection
              ),
              let target = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: isNext,
                  from: predecessor.destination.id,
                  on: predecessor.preparation.monitor.id,
                  createIfNeeded: false
              ),
              target.id != predecessor.destination.id
        else {
            trace("chain-refused")
            return true
        }
        return fallBackWithoutAnimation(from: predecessor)
    }

    func fallBackWithoutAnimation(from predecessor: Flight) -> Bool {
        if !predecessor.committing { commit(predecessor) }
        if isCurrent(predecessor), predecessor.committing { cancel(predecessor, reason: "chain-fallback") }
        return false
    }

    func enqueue(_ request: PendingSwitch, after flight: Flight) {
        if request.target == (flight.pendingSwitches.last?.target ?? flight.destination.id) {
            // A window selection can refine a pending workspace request.
            if request.focusedWindow != nil {
                if flight.pendingSwitches.last?.target == request.target { flight.pendingSwitches.removeLast() }
                flight.pendingSwitches.append(request)
            }
            return
        }
        flight.pendingSwitches.append(request)
        flight.motion.expediteLanding(at: mediaTimeProvider())
    }

    func runPendingSwitches(after flight: Flight) {
        let monitorId = flight.preparation.monitor.id
        guard let controller, controller.workspaceManager.activeWorkspace(on: monitorId)?.id == flight.destination.id
        else { return }
        var remaining = flight.pendingSwitches[...]
        var issuedFocus = false
        while let request = remaining.popFirst() {
            guard let target = controller.workspaceManager.descriptor(for: request.target),
                  controller.workspaceManager.monitor(for: target.id)?.id == monitorId,
                  let active = controller.workspaceManager.activeWorkspace(on: monitorId) else { continue }
            let previous = replayingSwitches
            replayingSwitches = (monitorId, remaining)
            defer { replayingSwitches = previous }
            let settings = controller.settings
            if let window = request.focusedWindow {
                guard controller.workspaceManager.handle(for: window.id) === window,
                      controller.workspaceManager.entry(for: window)?.workspaceId == target.id else { continue }
                if controller.windowActionHandler.navigateToWindowInternal(
                    token: window.id, workspaceId: target.id, focusOrigin: request.focusOrigin
                ) { issuedFocus = true }
            } else if target.id != active.id {
                let input: Flight.Input = request.fromSwipe ? .releasedSwipe : .keyboard
                if request.fromSwipe, !settings.gestures.workspaceSwipeEnabled { continue }
                let animate = request.fromSwipe || (request.focusOrigin == .pointerSelection
                    ? settings.slideWorkspaceSwitchesFromMenuBarUntracked : settings.slideWorkspaceSwitchesUntracked)
                if !animate {
                    if controller.workspaceNavigationHandler.activateWorkspaceInOrder(target, from: active.id, on: monitorId) {
                        issuedFocus = true
                    }
                } else if !animateSwitch(to: target.id, on: monitorId, isNext: request.isNext,
                                         focusOrigin: request.focusOrigin, queuedInput: input) {
                    // An unavailable renderer must still wait for real placement before
                    // the next request can move this workspace's windows again.
                    let monitor = flight.preparation.monitor
                    let source = Workspace(id: active.id, items: [])
                    let placement = Flight(
                        preparation: .init(monitor: monitor, frame: monitor.visibleFrame, source: source,
                                           previous: nil, next: nil),
                        destination: .init(id: target.id, items: []), axis: flight.axis, cumulative: 0,
                        isNext: request.isNext ?? true, timestamp: mediaTimeProvider(), recognitionMovement: nil,
                        captureFree: true, focusOrigin: request.focusOrigin == .pointerSelection ? .pointerWorkspaceSlide : .workspaceSlide
                    )
                    placement.input = input
                    placement.motion.animateToDestination(startTime: mediaTimeProvider(), motion: .enabled, waitingForPlacement: true)
                    install(placement, after: nil, tracksGesture: false)
                    commit(placement)
                }
            }
            if let next = flights[monitorId] {
                if !remaining.isEmpty { next.motion.expediteLanding(at: mediaTimeProvider()) }
                return
            }
        }
        finishDeferredQueueFocus(after: flight, replaced: issuedFocus)
        resumeContact(on: monitorId, afterPlacement: true)
        if !flight.pendingSwitches.isEmpty, flights[monitorId] == nil {
            refreshController?.collectUnusedWorkspacesIfIdle()
            warmPreviews()
        }
    }

    func createdDestination(isNext: Bool, from preparation: Preparation) -> Workspace? {
        guard let controller, isNext,
              let created = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: true, from: preparation.source.id, on: preparation.monitor.id, createIfNeeded: true
              )
        else { return nil }
        return makeWorkspace(created.id, monitor: preparation.monitor, active: false)
    }
}
