# Kaset wallpaper and Lock Screen for OmniWM

Investigation and implementation plan · December 16, 2026 · `gavins-edits` at `924f8d7e7` with local edits

**Recommendation.** Build an opt-in music wallpaper and a separate, native Lock Screen overlay. Start with a blurred cover, a palette gradient and a compact player. Allow a local image as the Lock Screen background even when Kaset is closed. Keep macOS in charge of locking, unlocking, user switching and all credential input.

The strongest evidence is a live Lock Screen test on macOS 27.2.1 and an independent playback test with Kaset 0.15.0 (28). Combining those two paths is the first integration milestone. A compact badge working on one display does not establish that a full-screen backdrop will leave authentication visible across configurations.

## Using the desktop and Lock Screen features

In a build containing these changes, open **Settings → Styles & Widgets → Music…**. The preview uses a bundled image. Save the desktop wallpaper and Lock Screen choices independently for the selected profile. Both start off. The desktop follows all displays by default. Clear **All Displays** to choose particular screens. See [profile settings](../../website/src/content/docs/omnishell/configuration/profiles-palettes.md#kaset-music-wallpaper-and-lock-screen).

For developers, the original Phase 1 launch override still enables the Lock Screen card for one launch regardless of the saved preference. Quit the running copy of OmniWM normally before launching another. Adjust the app path for a development build.

```sh
OMNIWM_KASET_LOCK_PREVIEW=1 /Applications/OmniWM.app/Contents/MacOS/OmniWM
```

Quit and reopen OmniWM normally to return to the saved preference. The launch override uses track details on the unmirrored built-in screen when the saved Lock Screen setting is off. A saved configuration takes precedence. The card never accepts input. Media keys and authentication remain with macOS.

To check it without a media widget, choose **Track Details**, play a song in Kaset and press Control–Command–Q. Look for the card in the upper left. Skip to a different album, allow five seconds for a missing notification to recover, then pause and unlock. Check that the title and image belong together, progress stops on pause and the card disappears on unlock. Repeat after display sleep. This basic check needs no new Apple Events, network or audio capture permission.

The shell, music wallpaper and card use separate cancellable subscriptions to one adapter. The desktop and shell suspend on lock. Both music surfaces request a larger image with `presentationArtwork(for:)`. The current source is retained in memory up to 16 MiB, with a 256 px widget thumbnail and an on-demand decode capped at 1,024 px. Larger sources fall back to the thumbnail.

### Phase 4 implementation and verification

Animation, audio reactivity and synced lyrics are separate profile options. All three default to off. The desktop gradient uses two Core Animation layers that drift over the static palette at a preferred 24 fps. Pausing playback, disabling animations, Reduce Motion, Low Power Mode, session changes, locking and sleep suspend motion and release the wallpaper’s subscription to the shared spectrum monitor. Only the unlocked **Allow System Audio…** action requests permission for this effect. Other apps can contribute to the audio mix.

With **Track Details**, **Show synced lyrics** and lyrics network access enabled, the desktop prefetches synced lines for the playing Kaset track while unlocked. The shell and card share the same in-memory lyrics cache. The locked card schedules line changes from playback time and reads cached lines only. It can keep showing track details when a song has no cached lines.

On December 17, 2026, 158 focused tests passed on the M4 homelab host running macOS 26.4. The isolated build copy omitted the unrelated `borrowing` modifier in `ShellWidgetPackage+Data.swift` for toolchain compatibility. Tests used synthetic audio and lyrics, checked permission changes and verified that rendered pixels move and return to the still image when motion stops.

To repeat the rendering comparison, set `OMNIWM_BENCHMARK_MUSIC=1` when running `MusicGradientRenderTests.testGradientChangesPixelsAndReturnsToStill`. Each debug run warms up for 12 frames, then forces 120 redraws on one or two independent 1920 × 1080 offscreen Metal targets. Animation time advances by 1/24 second per frame without pacing submissions. The table shows medians from five runs per configuration. Each frame includes all targets. GPU queue spans include scheduling gaps and are summed across targets.

| Metal targets | Gradient | CPU ms/frame | GPU queue span ms/frame | Process energy mJ/frame |
| --- | --- | ---: | ---: | ---: |
| 1 | Static | 0.102 | 0.302 | 0.328 |
| 1 | Animated | 0.108 | 0.375 | 0.353 |
| 2 | Static | 0.197 | 0.735 | 0.619 |
| 2 | Animated | 0.197 | 0.855 | 0.676 |

A static desktop can sit idle between updates. Forced redraws measure rendering cost only. Live validation remains for system audio capture, LRCLIB lookup and line timing with Kaset, and idle versus animated power use on one and two physical displays.

### Phase 3 implementation and verification

The user profile owns the Lock Screen display, player privacy, idle background and optional music override. Cover-only is the default even for earlier profiles. Track details require an explicit choice. The passive card receives only the displayable fields. A hidden player with an idle picture or gradient needs no Now Playing subscription. Local files are prepared while unlocked. If OmniWM starts while locked, the local picture waits until the next unlocked session.

The production layout reserves the center column and lower half of the display for macOS. It falls back to a small cover on narrow screens. Unknown, ambiguous, absent or mirrored display selections never redirect content to another screen. The larger layout can be previewed in Settings. It stays disabled on the actual Lock Screen pending verification of scaling, failed authentication, user switching and docking.

On one 1800 × 1182 display, a sample runner showed a 460 × 420 click-through card and a separate 144 × 44 non-key button panel. The tester reported the clock remained clear and unlock worked normally. The first two cycles lacked button events. After starting the AppKit event loop, an unlocked check delivered all three actions to a simulated receiver. On a third lock the tester saw “Sample Two” and the runner recorded two Next events. All three unlocks left zero visible test panels. No real Kaset commands were sent.

The separate control panel remains disabled in normal builds. The validation path uses only Kaset's previous, toggle and next Apple events addressed to an already verified process. It checks the current owner and lock state again at dispatch, refuses to prompt for Automation access and has no media-key fallback. Verify real delivery and unlock behavior before exposing it.

### Phase 2 verification

A temporary runner using the desktop panel and rendering code exercised one connected display with sample art. It switched from dark Cozy to blur, gradient and back to blur during a fade with animation disabled. It then restored light Cozy. Each settled state had one non-key, click-through panel below the icons. Reusing the same still produced no change. Closing the runner left zero visible panels and the original system wallpaper URL.

Automated tests cover profile ownership, display IDs across reconnections, rendered colors, Kaset transport events, missing covers and player changes. Physical multi-display hot-plug, a real Space change and visual checks of the workspace bar and Overview with live Kaset remain manual checks.

### Phase 1 verification

A standalone runner linked against the new OmniWM components exercised two consecutive locks with one controller on macOS 27.2.1. Both cycles reported a visible, non-key, click-through card with a 544 px Kaset cover and progress. Both unlocks released the adapter subscription. The runner ended with zero visible windows. Earlier single-cycle runs intentionally exited after the first unlock.

The replay tests cover same-title track changes, partial metadata, an absent WebKit notification, repeated locks, late high-resolution artwork, ownership changes, sleep/wake and presentation failure. The live two-cycle trace contained one playing track per lock. A skip within one lock still needs a separate live trace. The installed app was left unchanged.

## Investigation

### What worked

| Check | Observation | Design consequence |
| --- | --- | --- |
| Desktop window mechanics | A temporary nonactivating, click-through panel joined a private SkyLight Space. Hiding and showing that Space changed the panel's on-screen state from visible to hidden to visible. The foreground app stayed the same. | The existing SkyLight integration can support a separate presenter. Keep normal wallpaper windows at desktop level. |
| Manual lock and unlock | On one display the user saw the teal test badge on the actual Lock Screen and reported normal unlocking. The probe observed a locked session, Space level 400, membership, a non-key panel, the unlock notification and successful Space destruction. | A small passive overlay is feasible on this Mac. Use a visual test again for larger layouts. |
| API checks | The tested SkyLight and MediaRemote symbols resolved on macOS 26.4 (homelab) and 27.2.1 (local). Builds ran on homelab. Only the local Mac had a live display test. | Keep all new symbols optional. Test behavior separately on each supported OS. |
| Kaset identity | The Now Playing PID with full metadata belonged to `com.apple.WebKit.GPU`. The responsible process resolved to Kaset using the lookup already in [AppVolumeMixer](../../Sources/OmniWM/Core/Shell/AppVolumeMixer.swift). Kaset itself briefly published a state-only update during a skip. | Match the resolved owner against `com.sertacozercan.Kaset`. Preserve the source PID separately. A blanket WebKit match would expose unrelated playback. |
| Play, skip and pause | The checkout's adapter reported title, artist, album, duration, elapsed time, rate, sample timestamp and cover data. It reported playing and paused states. The last pause arrived after an earlier sample still reported playing. Track details and image bytes arrived separately. Media type was absent. | Coalesce partial updates. Treat missing media type as unknown. Drive progress from the playback clock and reconcile on updates. |
| Artwork | Both sampled covers were 544 × 544 before the shell's 256 px thumbnail conversion. The adapter can send an artwork ID alone after the first image. | Keep the original bounded decode for the current track. Use a soft backdrop and a sharp, modestly sized cover. Source resolution varies. |

The temporary tests ran outside the installed window manager. No test sent transport commands, read keystrokes, recorded audio or captured the Lock Screen. The playback test ran separately from the lock test. Metadata continuity while locked, control clicks, sleep/wake, multiple displays, long-term power use and specific unlock methods remain unverified.

**SkyLight caveat.** In the probe, several operations returned the numeric value `3` despite a visible, working panel. `SLSCopySpacesForWindows` with mask 7 returned an empty array. The reverse query `SLSCopyWindowsWithOptionsAndTags` on the temporary Space found the panel, and the hide/show test confirmed the relationship. Avoid treating the first query or undocumented return values as authoritative. Verify the Space level and membership with a hidden test panel before presenting content. On uncertainty, order out and close owned panels, release the temporary Space and disable this feature for the session.

### What the fork already provides

- [MediaController](../../Sources/OmniWM/Core/Shell/MediaController.swift) and the [adapter](../../Sources/OmniWMNowPlaying/OmniWMNowPlaying.m) already deliver artwork IDs, metadata and transport controls. The controller has one callback and one listening flag. [ShellDataFeed](../../Sources/OmniWM/Core/Shell/ShellDataFeed+Providers.swift) clears them when paused or no widget needs media.
- [LockScreenObserver](../../Sources/OmniWM/Core/LockScreen/LockScreenObserver.swift) detects locks. [WMController](../../Sources/OmniWM/Core/Controller/WMController.swift) pauses the shell and suppresses normal window management. [DesktopThemeCoordinator](../../Sources/OmniWM/Core/Controller/DesktopThemeCoordinator.swift) stops motion when locked and currently requires a theme selection to reconcile displays. Preserve those protections.
- [DesktopWallpaperPlayback](../../Sources/OmniWM/Core/Controller/DesktopWallpaperPlayback.swift) owns per-display panels below icons. Its current renderer requires a local still image and motion clip. [ShellWallpaperPalette](../../Sources/OmniWM/Core/Shell/ShellWallpaperPalette.swift) can sample pixels. [WorkspaceBarManager](../../Sources/OmniWM/UI/WorkspaceBar/WorkspaceBarManager+Wallpaper.swift) and [OverviewWallpaperCache](../../Sources/OmniWM/Core/Overview/OverviewWallpaperCache.swift) can otherwise keep showing the underlying wallpaper.
- [AudioSpectrumMonitor](../../Sources/OmniWM/Core/Shell/AudioSpectrumMonitor.swift) analyzes the whole output mix at 30 Hz. [LyricsController](../../Sources/OmniWM/Core/Shell/LyricsController.swift) supports line timing through LRCLIB with network permissions. Neither is required for a local music backdrop.

### Scope and external dependencies

[Canapé](https://trycanape.com/) supports Apple Music and Spotify and documents its animated-color fallback, private API dependency and password-field visibility limitation in its [FAQ](https://trycanape.com/faqs). This fork should prioritize Kaset. [Kaset's Now Playing implementation](https://github.com/sozercan/kaset/blob/v0.15.0/Sources/Kaset/Services/Player/NowPlayingManager.swift) explains its state-only updates. Its [scripting interface](https://github.com/sozercan/kaset/blob/v0.15.0/Sources/Kaset/Services/Scripting/ScriptCommands.swift) offers position, video ID and artwork URL through `get player info`. Reserve that for an optional fallback if live testing finds gaps. It adds Automation access and potentially network requests. The installed scripting dictionary exposes no lyrics command.

[SkyLightWindow](https://github.com/Lakr233/SkyLightWindow/blob/main/Sources/SkyLightWindow/SkyLightOperator.swift) and [Coverlock](https://github.com/krabduke/coverlock/blob/main/Sources/Coverlock/LockScreenController.swift) demonstrate the private Space technique. Apple's [Now Playing framework](https://developer.apple.com/documentation/nowplaying) documents publishing an app's own media. The observed Kaset feed supplied still images. Artist-provided motion artwork and syllable timing have no verified source here. Exclude both from the first release.

## Implementation plan

### 1. Prove Kaset remains live while locked

1. Extract the optional responsible-PID lookup from the mixer. Track the original PID, resolved owner, track identity and artwork ID independently. Re-evaluate ownership on source changes. Clear private content on unknown or disallowed ownership. Never infer Kaset solely from the WebKit process name.
2. Give `MediaController` independent cancellable subscribers for the shell, desktop and Lock Screen. Start one adapter on first demand and stop it after the last subscriber leaves. Transfer demand before pausing the shell on lock. Pause all presentation work on display sleep and request a fresh snapshot on wake. Keep widget execution, hotkeys and unrelated services suspended.
3. Keep the widget thumbnail path. Decode a second image off the main thread only on presentation demand, capped initially at 1,024 px. Retain the current image and at most one outgoing transition image in memory. Handle late subscribers when the adapter only repeats the ID. Reject late results from superseded tracks, including two recordings with the same title.
4. Add a small, fixed native card with cover and progress to an opt-in developer preview. Use [SkyLightSymbolResolver](../../Sources/OmniWM/Core/SkyLight/SkyLightSymbolResolver.swift) with optional symbols and a dedicated presenter. Restrict it to OmniWM-owned, non-key, non-main, click-through panels. Check session state again after asynchronous work and on wake. Tear down on unlock, session switch, disable, stop or failed verification.

**Exit test.** With the media widget disabled, play in Kaset, manually lock, change tracks using a media key, pause and unlock. Verify the card updates while locked, no old cover appears with a new title, authentication stays visible, no focus changes occur and no panel or adapter survives its last subscriber. If updates stall, investigate the optional Kaset fallback while unlocked. Gate the Lock Screen feature independently so desktop work can proceed.

### 2. Ship the desktop wallpaper independently

- Put a shared backdrop renderer behind the existing per-display panel lifecycle. Start with a blurred cover and a static palette gradient. Crossfade once per artwork change. Avoid rewriting the system wallpaper, theme files or app colors. Support users with no desktop theme selected.
- Choose one presentation per display. A playing, approved track takes precedence on selected displays. Suspend the theme's video only there. On stop, exit or loss of ownership, reveal the latest base theme or system wallpaper. On a genuine pause, freeze briefly before fading back. Start with a three-second grace period. For partial same-owner updates, start with the controller's existing 250 ms coalescing interval and tune from traces. When the track changes, discard the previous metadata and transition through a neutral backdrop if needed.
- Publish a representative still per display to the workspace bar, contrast sampling and Overview. Invalidate by artwork, geometry or theme revision. Avoid sampling every animation frame. Refresh on monitor changes, Space switches, sleep/wake and changes to Reduce Motion.
- Add separate user-owned desktop and Lock Screen settings beside the existing wallpaper picker in [ShellDesktopEditorPage](../../Sources/OmniWM/UI/ShellDesktopEditorPage.swift). Follow the `own` configuration rule in [ShellConfig](../../Sources/OmniWM/Core/Shell/ShellConfig.swift). Downloaded styles cannot enable either surface. Default both off. Include display selection, style and an unlocked preview with sample content.

**Exit test.** Verify rapid skips, paused and ended items, missing covers, changing the base theme mid-song, Cozy video restoration, multi-monitor reconnection, bar legibility and Overview. Disabling the feature restores the current desktop without a settings rewrite or leftover window.

### 3. Expand Lock Screen customization

- Ship the compact player first. Offer cover-only and explicit track-details options. Start with the built-in display or one user-selected display. Exclude arbitrary Luau, shell commands, links and sensitive widgets from the locked presentation.
- Add a user-selected local still or gradient as the idle background and an optional music override. Preserve the native clock and authentication region. A full-screen overlay can obscure both even when it ignores clicks. Require an unobstructed layout across display sizes, scaling, failed authentication and user switching before enabling expanded mode. Fall back to the compact card wherever this cannot be established. Defer a custom clock until native-clock overlap is resolved.
- Test controls separately in a small non-key panel with only previous, play/pause and next. Re-check ownership at dispatch. Avoid global media-key fallback while locked. Keep the background click-through and disable controls if targeted delivery or normal unlock cannot be verified.

**Exit test.** Exercise password, Touch ID where available, failed attempts, lock during startup, missed notifications, rapid relock, display sleep, docking, user switching and process termination. Confirm no credential UI is hidden and no private content survives unlock. This design covers a logged-in session only. FileVault and boot login are out of scope.

### 4. Add motion and lyrics only after the baseline is stable

Animate the gradient locally. Respect Reduce Motion and low power, suspend on sleep, and compare CPU, GPU and energy against a static desktop on one and two displays. For optional audio reactivity, share the spectrum engine, disclose that other system audio can influence it and request capture permission only from an unlocked settings action. Default to nonreactive visuals on denial. Keep audio capture off while locked for the first release.

Offer line-synced lyrics separately under existing lyrics permission. Explain that lookup sends track metadata to LRCLIB. Start with already-authorized, cached lines on the Lock Screen. Never prompt while locked. Keep the card usable with no network or lyrics.

### Verification and release

Run builds and expensive tests via `ssh homelab` in an isolated copy of the relevant checkout. Extend `MediaControllerTests`, `LockScreenObserverTests`, `DesktopThemeTests`, `OverviewWallpaperCacheTests`, `AudioSpectrumTests` and `LyricsControllerTests`. Use synthetic Kaset event sequences and injected SkyLight failures. Exercise missing symbols, stale unlock callbacks, repeated start/stop and last-subscriber cleanup. Repeat the live checks on supported macOS versions before enabling the private overlay there.

**First reviewable change.** Shared media subscriptions, owner resolution and replay tests. Follow with the compact card behind a developer switch to complete milestone 1. Keep desktop, lock presentation, transport controls and optional effects independently reversible.
