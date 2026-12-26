# Capture-free workspace swipes: moving versus translating real windows

## What the trace establishes

In the final two partial drags of `omniwm-trace-1797628449039-1797628464141.log`, the outgoing window snapped to WindowServer `y=48` with requested origins of `y=-424` and `y=-452`. Both snaps occurred about 140 ms after gesture recognition. The last correction was submitted about 0.11 ms after readback returned. A quicker recovery or a different gesture filter cannot prevent the original snap. Separate move requests can also put windows at different stages of the same motion.

The existing Dock `WINDOW_MOVE` path changes the physical frame and reassigns the window to Spaces by geometry for each move. It does not publish a workspace's windows in one transaction. We have not isolated which part of the native system initiates the snap.

## Capture-free comparison

The standalone experiment used two disposable, continuously redrawn panels at their original size. It moved them across the top edge, held them at `y=-452`, then restored their original geometry. No window pixels were read. The programs were built on `homelab` and the short target-specific comparison ran on macOS 27.2.1 (`26B8132`), on a 120 Hz Retina display.

| Path | Observed result |
| --- | --- |
| Current Dock physical moves | 2 of 120 readback ticks differed from the last submitted positions; restoration confirmed. |
| One unit-scale transform transaction per tick, via a fixture acting on its own panels | 120 of 120 readback ticks matched; restoration confirmed. |
| Direct SkyLight transaction from a separate process, for physical moves or transforms | The first requested geometry could not be confirmed. |

These are geometry observations, not a sample of every rendered frame. The batch fixture owns its windows; it does not validate foreign-window permissions, input targeting, order changes, or the placement handoff for normal apps. It is evidence for prototyping, not for switching the default renderer.

## Prototype helper on the target Mac

After loading the prototype `2.1.46` helper, the same two-panel animation matched all 120 samples through the real Dock, with both panels restored. The static probe then held a real ChatGPT window at `y=-452`: 24 of 24 samples matched at unit scale with the physical frame unchanged, and the original geometry was verified after removal of the transform. This establishes foreign-window translation through Dock, not a full workspace handoff.

## Dev-only workspace experiment

Enable or disable the preference before a workspace switch:

```sh
defaults write com.barut.OmniWM.dev ExperimentalBatchWorkspaceSwipes -bool YES
defaults delete com.barut.OmniWM.dev ExperimentalBatchWorkspaceSwipes
```

This is a Dev-only opt-in for vertical trackpad gestures and keyboard switches with eligible windows and a compatible helper. Each moving window's full travel must clear neighboring displays. The trace labels the experimental renderer `dock-batch`. Ineligible switches still use the existing capture-free physical-move path for external windows, or the hosted path where applicable. Neither path uses captured previews.

In the first live trace (`omniwm-trace-1797639351410-1797639373514.log`), 6 of 36 recorded starts used `dock-batch`. On the last batch swipe, order-in requests for two incoming windows were about 23 ms apart. The experimental path now allows a brief wait to reveal incoming neighbors together once their drawing positions are confirmed. Handoff also recognizes an explicitly ordered-out source as hidden even while its physical frame still overlaps the display.

The same trace showed iPhone Mirroring (`125512`) as skipped in 25 of the 30 physical-path starts. A subsequent read-only check found it ordered out, with base origin `(1799,151)` and drawing origin `(0,3)`. That state fails the drawing-at-base check. The Dev experiment now leaves already-hidden incoming windows with an existing transform parked for ordinary landing, provided OmniWM can still confirm ownership of their native park. It does not move, transform, or reveal those windows during the swipe. An outgoing window with an existing transform still rules out batching.

With the Dev experiment enabled, `workspace-batch-fallback` records the check, window ID when applicable, and incoming or outgoing role. It also distinguishes queued gestures from window failures. `workspace-batch-deferred` identifies an incoming window intentionally left parked. A vertical slide cannot select batching by silently dropping a participant whose bounds, park position, or previous transform reset could not be confirmed.

## Latest live result and remaining validation

In `omniwm-trace-1797642720797-1797642740404.log`, the Dev build used `dock-batch` for 24 of 26 swipes, with ChatGPT participating in 19. The other two used the queued physical path and the hosted path. All 26 completed with no physical clamp corrections, placement failures, or unconfirmed handoffs. The tester reported this was the most stable build yet. The trace measures geometry and ordering, not every rendered frame. In this build the physical clamp handler no longer corrects batch-owned windows: even a two-point height change in ChatGPT could trigger a legacy physical move underneath its translation.

The follow-up cleanup defers both transform reset and physical restoration when a cancelled swipe has not confirmed order-out. A released swipe whose transform cannot be retired does not immediately hand off to ordinary placement. Batch handoff also waits for missing or not-yet-visible incoming windows that still belong to the destination.

The retest with this cleanup (`omniwm-trace-1797645400590-1797645419244.log`) recorded 20 batched trackpad swipes, all completed without clamp corrections, placement failures, or unconfirmed handoffs. One additional trackpad gesture switched without animation because all candidate windows were deferred. The four keyboard switches used the physical-move path and accounted for all three clamp corrections in the trace. The tester reported smooth trackpad switching and separately confirmed cancellation felt fine; the trace itself does not contain a cancellation. Use the `began` and `committed` events to identify the renderer: the motion layer's `released` event still carries a legacy `preview` label even for capture-free swipes.

Keep the gate on `omniwm_dock_batch_available`. Helpers such as `2.1.45` do not advertise batch transforms; do not send the new opcode to them. An ambiguous reply requires WindowServer readback, not a replay of the animation frame. Delayed and lost replies are covered by automated tests; exercise them on the real Dock helper before considering a default change.
