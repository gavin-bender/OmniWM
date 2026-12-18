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

## Next experiment

Use the existing `omniwm_dock_batch_available` capability check and test the prototype protocol `2.1.46` on eligible real windows on one native Space. The tested desktop has `2.1.45`, which does not advertise batch transforms. Do not try the new opcode on that service or enable captured previews as a fallback.

Translate the real windows together at unit scale so their physical frames do not cross the menu-bar edge on each tick. Keep placement and visibility ownership until landing or cancellation is verified: establish an untransformed baseline, keep incoming windows hidden until their initial geometry is ready, and verify that all transforms are cleared and physical placement is restored before returning input and focus to applications. Handle ambiguous replies by verifying geometry instead of replaying a frame. Test a partial drag and hold, reversal and cancel, rapid consecutive switches, and a failed or lost reply before enabling the path by default.
