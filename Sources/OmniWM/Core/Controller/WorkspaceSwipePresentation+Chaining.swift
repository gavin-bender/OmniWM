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
        guard preview.replace(
            source: preparation.source.items,
            destination: destination.items,
            monitor: preparation.monitor,
            workingFrame: preparation.frame,
            sourceImmersive: preparation.source.immersive,
            destinationImmersive: destination.immersive
        ) else {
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
        preview.prefetch(
            shown: preparation.source.items + flight.destination.items,
            upcoming: (next.previous?.items ?? []) + (next.next?.items ?? []),
            monitor: preparation.monitor,
            workingFrame: preparation.frame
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
        while let request = remaining.popFirst() {
            guard let target = controller.workspaceManager.descriptor(for: request.target),
                  controller.workspaceManager.monitor(for: target.id)?.id == monitorId,
                  let active = controller.workspaceManager.activeWorkspace(on: monitorId) else { continue }
            let settings = controller.settings
            if let window = request.focusedWindow {
                guard controller.workspaceManager.handle(for: window.id) === window,
                      controller.workspaceManager.entry(for: window)?.workspaceId == target.id else { continue }
                controller.windowActionHandler.navigateToWindowInternal(
                    token: window.id, workspaceId: target.id, focusOrigin: request.focusOrigin
                )
            } else if target.id != active.id {
                if request.fromSwipe {
                    guard settings.gestures.workspaceSwipeEnabled else { continue }
                    if !animateSwitch(to: target.id, on: monitorId, isNext: request.isNext, releasedSwipe: true) {
                        controller.workspaceNavigationHandler.activateWorkspaceInOrder(target, from: active.id, on: monitorId)
                    }
                } else {
                    let animate = request.focusOrigin == .pointerSelection
                        ? settings.slideWorkspaceSwitchesFromMenuBarUntracked : settings.slideWorkspaceSwitchesUntracked
                    controller.workspaceNavigationHandler.activateWorkspaceInOrder(
                        target, from: active.id, on: monitorId, isNext: request.isNext,
                        animated: animate, focusOrigin: request.focusOrigin
                    )
                }
            }
            if let next = flights[monitorId] {
                next.pendingSwitches.append(contentsOf: remaining)
                if !remaining.isEmpty { next.motion.expediteLanding(at: mediaTimeProvider()) }
                return
            }
        }
        resumeContact(on: monitorId)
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
