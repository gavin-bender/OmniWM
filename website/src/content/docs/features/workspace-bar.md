---
title: Workspace Bar
description: A per-display bar that shows your workspaces and their windows at a glance.
sidebar:
  order: 4
---

The workspace bar runs along the selected edge of each display, as a floating island or, with **Full Width**, across the whole edge. It shows a chip per workspace — with the workspace's name, emoji-friendly — and the icons of the apps open there.

The bar is drawn by [OmniShell](/omnishell/configuration/bars-drawers/) widgets that you can restyle or replace.

Window hover previews can be turned off separately. Turning off the global Workspace Bar hides it on every monitor, while saved monitor overrides take effect again when it is re-enabled.

## Settings

Open **Settings > Styles & Widgets > Bar** to arrange widgets, select a widget for its options, and adjust placement, appearance and behavior. Use **Display** for display-specific settings. The enable switches, exclusions and icon overrides apply to every style. Select a style in the strip to edit it; choose **Use Style** to activate it. The bar’s controls remain editable while its enable switch is off.

## Top bar shortcuts

**Control–Option–Shift–B** cycles all displays through the native macOS menu bar, the OmniWM workspace bar, and hidden mode. Hidden mode hides the workspace bar. When the native menu bar auto-hides, keep pushing upward for at least 0.4 seconds after reaching the top edge to reveal it. A quick flick followed by a pause keeps the native menu bar hidden. Where another display adjoins the top edge, the pointer can cross as usual. Quitting OmniWM restores the previous native menu-bar preference.

In **Settings → Keyboard Shortcuts**, search for **Top Bar** to change the cycle shortcut or assign keys to **Hide Top Bar** and **Switch Native and OmniWM Top Bars**. The existing **Toggle Workspace Bar** action controls the workspace bar on the display you’re using. Existing shortcut configurations leave new actions unassigned until you bind them.

## Clicking the bar

- When the workspace bar replaces the macOS menu bar, click the OmniWM button for controls, right-click for the Apple menu, or Option-click for hidden menu bar icons.
- Choose the OmniWM button icon under **Settings > Styles & Widgets > Bar > OmniWM > Symbol**. Options include GB Signature and GB Apple Cutout.
- Click a workspace chip to switch to that workspace.
- Click an app icon to focus that window directly.
- When **Deduplicate App Icons** is enabled, multiple windows from one app share a single grouped icon with a count badge; click a grouped icon to open their window list, while a single-window icon focuses that window directly.
- macOS-hidden windows are marked with an eye-slash badge; selecting a hidden window unhides its app and focuses that exact window.
- Non-empty [scratchpad](/features/scratchpads/) slots appear as pills; clicking a pill toggles that scratchpad.

## Automatic workspace names

Turn on **Automatically Name Workspaces with Apple Intelligence** under **Settings > Workspaces > Automatic Naming**. Apple Intelligence uses app names and window titles on this Mac to name workspaces with open windows and no manual label. Generated labels are temporary and are recreated after relaunch.

To replace a manual label, right-click the workspace chip and choose **Set Automatic Name**. The menu action is available when automatic naming is on and Apple Intelligence is available. OmniWM keeps the manual label until generation succeeds.

## Battery & Wi-Fi

Click the charge ring to see your Wi-Fi connection and scan for nearby networks. Allow Location access when prompted. Click the battery percentage for power controls or the current network for signal, band, and security details. The refresh button runs another scan.

**Quick Join** lists nearby home networks (bigshot and bigshot3), MWireless, and eduroam in that order. Select a row to ask macOS to connect using your existing password or campus profile. If setup is needed, use **Wi-Fi Settings…**. Opening the panel never switches networks.

Away from those networks, **Nearby** shows up to three open networks with a good signal. Previously saved networks and names that suggest public access appear first. Check the network name with the venue before choosing **Join Network**. If the venue requires a web login, choose **Open sign-in page…** after connecting.

## Productivity

Productivity shows a Notion checklist’s completion ring and count. Click it to check off tasks, run a countdown or Pomodoro session, or play **Lofi hip hop radio** in Kaset. The timer and radio work independently. Pomodoro uses 25-minute focus sessions with a five-minute break, or a 15-minute break after the fourth round. Four dots beneath the workspace-bar countdown show your Pomodoro round, with the current round marked by an accent-colored dash. Use the arrows beside the phase label to cycle through rounds 1–4 in either direction. A running or paused session keeps its remaining time. At the end of each focus session or break, OmniWM plays the selected ringtone (Radar by default). Choose another Apple ringtone or **Silent** under **Pomodoro alarm sound** in the Productivity widget settings. Click the play button in the workspace bar to silence the alarm and start the next phase.

**Ping my iPhone** is on by default in the Productivity popout. Starting a Pomodoro phase schedules an alert in an **OmniWM Pomodoro** iCloud Reminders list. If the account restricts list creation, OmniWM uses your default list when it belongs to iCloud. Pausing the timer or turning off the toggle cancels the alert. Allow OmniWM access to Reminders on your Mac, enable iCloud Reminders on both devices with the same Apple Account, and allow Reminders notifications on your iPhone.

To connect a checklist, give a Notion internal connection read and update content access and share the checklist page with it. In **Settings > Styles & Widgets > Bar > Productivity**, paste the page link from **Share > Copy link** and select **Save Token** once. OmniWM saves the connection encrypted on this Mac and loads it after relaunch. If an older Keychain connection needs approval, select **Reconnect** once to import it. Allow the widget to reach **api.notion.com** when prompted. For a calendar database, copy the calendar view link. Productivity counts cards starting today in your local time zone and updates their Status or Done checkbox when clicked. Ordinary checklist pages use their top-level to-do blocks. Both refresh every minute and offer a manual refresh beside the count. For custom bar layouts, add **Productivity** from **Add Widget…**.

## System Stats

On styles that draw the gauge, the needle shows CPU usage. The rim starts filling above 45°C, reaches halfway at 65°C, and fills in the error color at 85°C. It follows the hotter CPU or GPU reading, smoothed over time with a 30-second half-life. When neither sensor is available, the rim shows macOS thermal pressure.

Optionally show a System Stats button that opens a CPU, memory, GPU, disk, and uptime popup. The `Toggle System Stats` hotkey and `omniwmctl command toggle-system-stats` drive the same popup. They do nothing while the bar holding that button is hidden; if the widget isn't in the bar, as in Vitreus, the popup opens at the screen edge. See the [CLI reference](/reference/cli/overview/). The button is the shell's `system-stats` widget, so it must stay in one of the bar's groups (`trailing` by default).

## Notifications

The `notifications` widget shows retained macOS notifications. If your style does not already show it, use **Settings > Styles & Widgets > Bar > Add Widget…** to add **Notifications**. To have a click open macOS's own Notification Center instead, turn on **Click opens Notification Center** in the widget's **Options**; a right-click then opens the retained list. That click is currently unavailable on macOS 26. This is separate from the Dock badges described below.

Grant OmniWM **Full Disk Access** in **System Settings > Privacy & Security**, then quit and reopen it. The widget's **Settings** button opens that pane. The feed reads Notification Center's database when it changes; native persistence can delay updates by several seconds. With readable notification settings, the widget leaves out apps with notifications or **Notification Center** turned off, macOS's internal system-center sources, and apps that are in neither those settings nor macOS's list of installed apps. Storage errors and incomplete snapshots appear in the widget. **Details** shows participants, attachments, action definitions and native metadata.

Use a notification's close button to request dismissal, or **Clear All** to process the retained snapshot. Missing optional details do not block clearing; an incomplete notification list or inconsistent identifiers do. The popout distinguishes incomplete notification membership from missing details and shows when another action is in progress. Detailed read issues are included in the diagnostics summary. **Cancel** stops Clear All after the current action; it cannot undo requests already dispatched. A **Reply** control appears only when the notification declares one uniquely identifiable text-input action with send-button metadata. Replies and dismissal require **Accessibility** and matching controls in Notification Center. Unsupported or ambiguous actions report their outcome; macOS may keep some notifications.

“Reply submitted to Notification Center” confirms dispatch of the native action, not delivery to the recipient. If Notification Center remains open after an action, the widget asks you to close it. Custom widgets can use the same [notification data and commands](/omnishell/reference/context-data/#notification-snapshots).

## Notification badges

With **All Displays** selected, set **Notification Badges** under **Workspace Bar Behavior** to **Dot** or **Text** to show each app's Dock badge at the upper-left of its existing icons. **Text** shows the Dock's count or symbol, using an ellipsis when it cannot fit. Badges are off by default.

The same app-wide badge appears on every matching icon, including expanded scratchpads. Focusing a window does not clear it. Apps without a Dock badge do not show one, and badges do not add otherwise absent app icons.

**Refresh Interval** controls how often badges update, from 1 to 60 seconds (default 5). Turning off badges or the Workspace Bar stops badge checks.

```toml
[workspaceBar]
notificationBadges = "text" # "off", "dot", or "text"
notificationBadgeRefreshIntervalSeconds = 5
```

## Layout and appearance options

Configure position, height, and appearance in Settings:

- **Position** — overlap the menu bar, sit below it, or dock at **Bottom**, **Left**, or **Right**. Available globally and per display.
- **Full Width** — span the whole edge, with the shell's `leading`, `center` and `trailing` widgets at its start, middle and end. With **Position → Below Menu Bar**, it leaves macOS's menu-bar auto-hide preference unchanged. At other positions, including bottom and side placements, an enabled full-width bar sets macOS's **Automatically hide and show the menu bar** to Always, including while automatic hiding or native fullscreen hides the bar. When the last bar requesting automatic hiding moves to **Below Menu Bar**, is disabled or hidden with Toggle Workspace Bar, or OmniWM quits normally, your previous choice returns if the macOS setting still matches the value OmniWM applied. Otherwise, OmniWM keeps your new choice. A full-width bar at another position on another display can still request automatic hiding, because this is a system-wide setting. A crash can leave automatic hiding active; relaunch OmniWM and move its full-width bars below the menu bar, disable them, or quit normally to restore the saved preference.
- **Notch handling** — `Off`, `Move Below Menu Bar`, `Right of Notch`, or a split layout (`Split — Active Left` / `Split — Active Right`) that flows the bar around the notch with your chosen side for the active workspace. `Right of Notch` centers the bar without a notch, or places it 8 points to the right of the notch; offsets still apply.
- **Automatically hide and show** — reveal at the bar's edge and hide when the pointer moves inward past the bar and interactions end. See [Automatic hiding](#automatic-hiding).
- **Reveal on modifier hold** — reveal automatically hidden bars while holding a chosen modifier. Displays with automatic hiding off keep their bars visible.
- **Hide empty workspaces** — omit chips for workspaces with no windows.
- **Reserve layout space** — reserve space at the bar's selected edge for tiled and layout-fullscreen windows.
- **Hide in Native Fullscreen** — hide the bar on a monitor while that monitor shows a macOS native fullscreen window, and bring it back on exit; reserved tiled layout space is left untouched so windows do not shuffle around the fullscreen session.
- **Custom accent and text colors**.
- **Per-monitor overrides** — change an individual display's bar independently.

Overlapping placement reserves only the space below the menu bar reached by the bar's actual bottom edge, after applying Y offset and constraining it to the display. A bar that fits entirely within the menu-bar area adds no reservation. Below-menu-bar, bottom, left, and right placement continue reserving the configured bar thickness regardless of offsets.

On a MacBook Pro with a PROLED XDR display, choose **Full Width**, **Overlapping Menu Bar**, and **Notch Mode → Dynamic Island** to share one row with Apple's Dynamic Island. OmniWM places its widgets on either side and fits the configured widget height within the native menu bar. A wallpaper-backed strip carries the selected bar appearance across the display and covers the native menus behind the widgets. macOS draws the interactive Island in the center. Keep pushing the pointer upward against the top edge for at least 0.4 seconds to reveal the native menu bar temporarily. The workspace bar returns once you close the menu and move the pointer away from the menu bar. You can also use **Switch Native and OmniWM Top Bars**. Other notched displays use the regular split-around-notch layout for this setting.

To keep Live Activities hidden even when search is closed, turn on **Settings → Styles → Dynamic Island → Suppress macOS Dynamic Island** or click **Hide Island** in OmniWM’s status menu. Both controls save the same setting, `suppressMacOSDynamicIsland` under `[island]` in `settings.toml`. It defaults to off. While the built-in Dynamic Island display is connected, this uses macOS menu-bar auto-hide across all displays. The separate **Show Dynamic Island** switch controls OmniWM’s own widgets.

### Bottom and side placement

```toml
[workspaceBar]
position = "bottom" # also "left" or "right"
```

Placement follows the usable display edge, avoiding a visible Dock. X/Y offsets still apply (positive X moves right; positive Y moves upward). **Reserve layout space** reserves the configured bar thickness at the selected edge, including layout-fullscreen windows; offsets do not change that reservation.

Side bars stack upright labels and icons and scroll vertically when needed. **Bar Thickness** (`height` in TOML) controls their width. Drag-and-drop follows the bar's horizontal or vertical order. Stats, hover previews, workspace rename panels, hidden-icon panels, and the fallback OmniWM menu open inward from the displayed bar or icon.

Notch modes, including **Fill Left of Notch**, are ignored at bottom/left/right without changing your saved preference. Existing visibility settings still apply; automatically hidden bars remain overlay-only.

### Automatic hiding

Enable **Automatically hide and show the workspace bar** globally or per display:

```toml
[workspaceBar]
autoHide = true # default: false
autoHideRevealDelayMilliseconds = 0 # 0-1000
autoHideHideDelayMilliseconds = 0 # 0-1000
```

The bar appears when the pointer touches the edge along its span, not anywhere along the display edge. Once visible, it stays up while the pointer moves along that edge on the same display. It hides when the pointer moves inward beyond the bar's thickness (height for horizontal bars, width for side bars) and interactions end. Menus, popups, previews, renaming, and sheets retain their display's bar; dragging can retain visible bars across displays.

The reveal edge follows the bar's placement and offsets. With no vertical offset, top bars reveal at the screen edge; below-menu-bar placement retains the path across the menu bar to the bar itself. There is no extra activation or retention padding and no animation.

**Auto-Hide Reveal Delay** is how long the pointer must stay at the edge before the bar appears; leaving the edge sooner cancels the reveal. **Auto-Hide Hide Delay** is how long the bar stays after the pointer moves inward past it and interactions end; returning to the bar sooner cancels the hide. Both default to 0 ms, apply to every display that auto-hides, and accept up to 1000 ms.

Auto-hidden bars never reserve layout space, even while visible. Manual hiding, disabling, and native-fullscreen suppression take precedence. Touching the edge or holding the reveal modifier can reveal an auto-hidden bar. The modifier hold delay applies only to the modifier trigger, and the auto-hide delays only to the pointer.

`autoHide = false` keeps a display's bar visible even when a reveal modifier is configured, and **Reserve layout space** still applies. To hide a bar that previously used only a reveal modifier, enable `autoHide`; both hover and the modifier will reveal it. For example, keep external bars visible while revealing the built-in display's bar on hover or Control+Shift. The example omits the override's generated identity fields; keep those from the override saved by the per-display settings editor:

```toml
[workspaceBar]
autoHide = false
revealModifier = "controlShift"

[[monitorBarOverrides]]
monitorName = "Built-in Retina Display"
autoHide = true
```

### Additional appearance controls

- **Fill Left of Notch** — an additional notch mode that fills the menu-bar area left of the notch, covering application menus. Without a notch it uses the left half of the menu bar. When effective at a top position, this mode always hides in native fullscreen, regardless of **Hide in Native Fullscreen**.
- **Inactive Icon Opacity** — adjust unfocused app icons from 0–100%; **Reset to Style Defaults** clears the override.
- **Transparent Background** — On darker and midtone wallpaper, light glyphs sit over a dark edge gradient. **Background Opacity** controls its strength. On consistently bright wallpaper the gradient disappears. With a desktop theme selected, each widget can switch to dark ink without a glyph shadow over a bright patch. With **Follow macOS** or **Wallpaper Colors**, each panel samples its wallpaper region to choose its light or dark palette.
- **Solid Black Background** — use an opaque black bar; it takes precedence over **Transparent Background** when both are enabled.
- **Show Item Backgrounds** — show or hide backgrounds behind workspace groups, floating windows, scratchpads, and stats.
- **Show Accent Highlights** — show or hide the focused-workspace outline and focused-icon glow.

These options also support per-monitor overrides. See the [Settings Reference](/config/settings-reference/#workspacebar) for keys and defaults.

## Excluding apps and overriding icons

Exclude individual apps or choose alternate app icons across all monitors in Settings. Icon overrides can also be configured in `settings.toml` (see [Configuration](/config/configuration/)). Quote bundle IDs so TOML treats each dotted identifier as one key:

```toml
[workspaceBar.iconOverrides]
"com.example.App" = "icons/custom.icns"
"com.cmuxterm.app" = "bundle-resource:AppIconDark"
```

`bundle-resource:` loads a named image packaged inside the selected app. The Settings picker discovers likely app-icon resources on demand; runtime-generated or downloaded Dock icons may not be available. Absolute paths are used as written, `~` expands to your home directory, and relative paths are resolved from the directory containing `settings.toml`.

:::note
Overrides affect only the workspace bar. A valid override takes precedence over the app's standard icon; an unavailable or invalid image falls back to the standard icon, then the dashed placeholder when no app icon is available. OmniWM does not watch image files; use Replace to reload a file changed in place.
:::
