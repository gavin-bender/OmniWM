---
title: Window Switcher
description: Switch individual windows with thumbnail previews across all workspaces, the workspaces shown on each monitor, or just the active workspace.
sidebar:
  order: 8
---

Enable **Settings → Window Switcher → Enable Window Switcher** to cycle through windows with thumbnail previews. The feature is off by default. Disable matching shortcuts in AltTab before enabling it.

## Shortcuts and workspace scope

Configure **Command-Tab** and **Option-Tab** independently as **Active Workspace**, **Visible Workspaces**, **All Workspaces**, **Last Used Scope**, or **Disabled**. New configurations assign Command-Tab to the active workspace and Option-Tab to all workspaces. Disabling Command-Tab leaves the macOS application switcher available.

- Hold the shortcut's Command or Option key and press `Tab` to cycle through windows. `Shift + Tab` reverses direction. Left and right move between cards; up and down move between rows.
- Release the modifier or press `Return` to focus the selected window. Click a thumbnail to select it directly.
- Press `Escape` or click outside to cancel.
- Press `S` or click the scope button to move to the next scope: Active Workspace, then Visible Workspaces, then All Workspaces. The cycle skips Visible Workspaces when no monitor shows a workspace other than the active one, because it would list the same windows as Active Workspace.
- Press `W` to close the selected window, or use the close button that appears when hovering over a preview. Press `Q` to quit the app that owns the selected window. These are normal close and quit requests, so the app can still ask about unsaved changes.

**Active Workspace** uses the workspace on OmniWM's interaction monitor when the switcher opens. **Visible Workspaces** uses the workspace shown on each connected monitor when the switcher opens and leaves out workspaces that no monitor is showing; the switcher itself still opens on the interaction monitor. **All Workspaces** includes tracked windows across monitors, including floating windows and hidden applications. Minimized windows remain selectable with dimmed previews; selecting one restores it. Natively withdrawn and untracked windows are omitted.

Each shortcut opens its assigned scope. **Last Used Scope** remembers the choice made with S or the scope button. For a single shortcut with a remembered scope, set Command-Tab to Last Used Scope and Option-Tab to Disabled.

The first forward Tab selects the most recently focused window available in that scope, excluding the current window. Further presses follow the selected window order. Repeatedly pressing and releasing the shortcut switches back and forth between the two most recently used windows. Shift-Tab starts in reverse display order.

A scope with one or two windows uses the same preview panel and controls as a larger scope. Opening the switcher does not activate a window: release the shortcut's modifier, press Return, or click a card to select it. Escape cancels, and S still changes the workspace scope.

## From the command line

`omniwmctl command window-switcher next` and `omniwmctl command window-switcher previous` let an external hotkey manager, such as skhd, Hammerspoon or Karabiner-Elements, drive the switcher. Only **Enable Window Switcher** has to be on. Command-Tab and Option-Tab can both be set to **Disabled**, and `hotkeysEnabled` can be `false`.

```sh
# ~/.skhdrc
alt - tab         : omniwmctl command window-switcher next
alt + shift - tab : omniwmctl command window-switcher previous
```

- When the command runs, OmniWM checks which of Command, Option and Control are held. It keeps the switcher open until one of them is released, then focuses the selected window. This also works with Control and Hyper chords.
- While it is open, more `next` or `previous` calls move the selection in the same session. Hotkey managers such as skhd get the first chance to handle their bindings. The switcher handles `Tab`, the arrow keys, `Return`, `Escape`, `S`, `W` and `Q` when those keys reach it.
- If no modifier is held, as in a script, or the key is released before the command arrives, the command switches once and leaves no panel open.
- An optional third word sets the scope for that opening: `active-workspace`, `visible-workspaces` or `all-workspaces`. Without it, the switcher uses the remembered scope. While it is open, the scope word is ignored.
- A one-shot call with no target returns `not_found`. An unchanged selection, an already focused target with no pending focus change, or an open Command Palette returns `no_change`.
- For a one-shot switch, `executed` means OmniWM accepted the request. When restoring a minimized window or unhiding an app, OmniWM can return before macOS gives the window focus. If the window does not reappear in time or you move focus elsewhere, the request can expire or be superseded. Scripts that depend on focus can check `omniwmctl query windows --fields id,is-focused` before continuing.

Watching for the modifier release uses OmniWM's input event tap, which needs Input Monitoring permission. Without it, the command switches once.

## Appearance and previews

**Window Order** offers two choices:

- **Omni Layout** (default): windows follow Niri column and tile order or Dwindle tree order within each workspace, with floating windows afterward. Visible Workspaces and All Workspaces group them in workspace-bar order.
- **Last Used**: windows appear from most recently focused to least recently focused across the selected scope. Windows without focus history follow afterward in Omni layout order.

Visible Workspaces and All Workspaces include the workspace name on each card. Hover over a card to see the full window title. **Show Switcher Footer** controls the scope button and count as well as the keyboard hints.

### Wallpaper only and Never

Tap either shortcut to switch immediately. **Parallel Grids** is on by default and opens a full-display grid on each monitor with windows in the current scope. Turn it off in **Settings → Window Switcher** to show one grid on the interaction monitor. The setting applies the next time you hold the shortcut.

Each grid shows up to 12 windows per page. Tab follows one shared selection order across the current scope in either layout. Scroll on a display to change its page. The transition respects Reduce Motion.

The grid uses a lightly blurred version of the display’s wallpaper file or an opaque gradient when the file is unavailable. The wallpaper tint, gradient and placeholder cards use the current theme’s light or dark palette. Changing the theme takes effect the next time you open the grid.

With a compatible yabai-sb Dock service, OmniWM temporarily scales eligible windows into their grid behind an input panel. With Parallel Grids off, visible windows on other monitors appear as app icons in the interaction monitor’s grid. The switcher does not record the screen. Preview windows are restored before the selected window receives focus. Escape or disconnecting a display cancels the switcher and restores the previews.

Minimized windows and windows that cannot be safely presented still have selectable cards with app icons and titles.

### Live capture

Choosing **Live capture** in **Settings → Appearance → Screen capture** and relaunching keeps the compact, scrolling switcher. This mode uses Screen Recording permission and may trigger the macOS indicator. It refreshes captured thumbnails for the next opening. Minimized windows keep their last captured preview if available.

## Configuration

```lua
return {
    windowSwitcher = {
        enabled = true,
        commandTab = "activeWorkspace",
        optionTab = "allWorkspaces",
        showFooter = true,
        parallelGrids = true,
        order = "omniLayout",
        scope = "allWorkspaces",
    },
}
```

`commandTab` and `optionTab` accept `"activeWorkspace"`, `"visibleWorkspaces"`, `"allWorkspaces"`, `"remembered"`, or `"disabled"`. `scope` stores the last chosen workspace scope: `"activeWorkspace"`, `"visibleWorkspaces"`, or `"allWorkspaces"`. Changing shortcut assignments cancels an open switcher.

`order` accepts `"omniLayout"` or `"lastUsed"`. Existing configurations keep Omni layout ordering.

Enabled shortcuts use OmniWM's existing input event tap and require Input Monitoring permission. Close Overview or the command palette before opening the switcher.

If Command-Tab opens the macOS app switcher, OmniWM may have been unable to capture keyboard input at login. OmniWM retries automatically. If the warning persists, open **Settings → Diagnostics** and choose **Try Again**. Check any permission named there. If permissions are enabled and shortcuts still fail, restart OmniWM.
