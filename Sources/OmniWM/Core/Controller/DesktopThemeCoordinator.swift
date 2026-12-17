// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Combine

struct DesktopThemeChoice: Equatable {
    let id: String
    let title: String
    let wallpaper: URL?
    var wallpaperArtist: String?
    let swatches: [String]
    let isSelected: Bool
}

@MainActor
final class DesktopThemeCoordinator {
    struct Selection: Equatable {
        let name: String
        let theme: ShellTheme
        let wallpapers: DesktopThemeWallpapers

        init?(_ config: ShellConfig) {
            guard let name = config.desktopThemeName, name == config.themeName,
                  ShellConfig.isDesktopPalette(name) else { return nil }
            self.name = name
            theme = config.theme
            wallpapers = config.themeWallpapers
        }
    }

    private weak var controller: WMController?
    private var selection: Selection?
    private var lastDark: Bool?
    private var observations = Set<AnyCancellable>()
    private var wallpapers = DisplayWallpapers()
    private let wallpaperPlayback = DesktopWallpaperPlayback()
    private let musicPanels = MusicWallpaperPanels()
    private var music: MusicWallpaperPlayback?
    private var lyricSubscription: MediaController.Subscription?
    private var kaset = KasetSettings()
    private var musicDisplays = Set<CGDirectDisplayID>()
    private var sessionInactive = false
    private var displaysAsleep = false
    private let writes = SelectionWrites()
    private var needsIntegrationRefresh = false

    func start(controller: WMController) {
        guard self.controller == nil else { return }
        self.controller = controller
        music = MusicWallpaperPlayback(media: controller.mediaController) { [weak self] in
            self?.presentWallpapers()
        }
        for (center, name) in [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)
        ] {
            center.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in self?.reconcileDisplays() }
            }.store(in: &observations)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)
        ] {
            workspace.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.displaysAsleep = asleep
                    if asleep { self.refreshWallpaperPlayback() }
                    else { self.reconcileDisplays() }
                }
            }.store(in: &observations)
        }
        for (name, inactive) in [
            (NSWorkspace.sessionDidResignActiveNotification, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, false)
        ] {
            workspace.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in
                    self?.sessionInactive = inactive
                    self?.refreshWallpaperPlayback()
                }
            }.store(in: &observations)
        }
        workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification).sink { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor in self?.music?.ownerExited(pid) }
        }.store(in: &observations)
        workspace.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification).sink { [weak self] _ in
            Task { @MainActor in self?.refreshWallpaperPlayback() }
        }.store(in: &observations)
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).sink { [weak self] _ in
            Task { @MainActor in self?.presentWallpapers() }
        }.store(in: &observations)
        configurationChanged(controller.workspaceBarManager.commandPaletteConfig)
    }

    func apply(_ name: String, controller: WMController) {
        let shell = controller.workspaceBarManager.shellConfiguration
        controller.appTheming.desktopApps.cancelLiveChatGPTUpdate()
        writes.submit(name, save: { name in
            do {
                let changed = try await shell.selectTheme(name, desktop: true)
                if !changed { try await shell.refresh() }
            } catch {
                // The write may have succeeded before a subsequent reload failed.
                try? await shell.refresh()
                throw error
            }
        }, settled: { [weak self] name, error in
            guard let self else { return }
            let previous = selection
            let config = shell.config.directories.isEmpty ? controller.workspaceBarManager.commandPaletteConfig : shell
                .config
            configurationChanged(config)
            if selection == previous {
                reconcileDisplays()
                if needsIntegrationRefresh { refreshIntegrations() }
            }
            needsIntegrationRefresh = false
            if let error {
                NSAlert(error: error).runModal()
            } else if previous?.name == name, selection?.name == name {
                // A changed selection already scheduled its configuration save in appearanceChanged().
                controller.appTheming.desktopApps.apply(.chatGPT)
            }
        })
        start(controller: controller)
    }

    func configurationChanged(_ config: ShellConfig) {
        guard let controller, writes.isIdle else { return }
        if kaset != config.kaset {
            kaset = config.kaset
            if controller.hasStartedServices { configureLockScreenMedia() }
            refreshWallpaperPlayback()
        }
        let next = Selection(config)
        if next == nil { controller.updateDesktopThemeSystemColors(theme: nil, isDark: false) }
        guard next != selection else { return }
        selection = next
        lastDark = nil
        controller.updateDesktopThemeBorder(name: next?.name, gradient: next?.theme.borderGradient)
        if next == nil {
            wallpapers = DisplayWallpapers()
            refreshWallpaperPlayback()
            controller.updateDesktopThemeQuake(theme: nil)
            controller.clearDesktopThemeApps()
        } else {
            appearanceChanged()
        }
    }

    func appearanceChanged() {
        guard writes.isIdle, let controller, let selection else { return }
        let dark = AppThemeService.liveSystemIsDark()
        guard lastDark != dark else { return }
        lastDark = dark
        applyWallpaper(selection.wallpapers.url(isDark: dark))
        refreshWallpaperPlayback()
        controller.updateDesktopThemeQuake(theme: selection.theme)
        controller.updateDesktopThemeApps(name: selection.name, theme: selection.theme, isDark: dark)
        controller.updateDesktopThemeSystemColors(theme: selection.theme, isDark: dark)
    }

    func refreshIntegrations() {
        guard writes.isIdle else {
            needsIntegrationRefresh = true
            return
        }
        guard let controller else { return }
        guard let selection else {
            controller.updateDesktopThemeSystemColors(theme: nil, isDark: false)
            return
        }
        let dark = AppThemeService.liveSystemIsDark()
        controller.updateDesktopThemeQuake(theme: selection.theme)
        controller.updateDesktopThemeApps(name: selection.name, theme: selection.theme, isDark: dark)
        controller.updateDesktopThemeSystemColors(theme: selection.theme, isDark: dark)
    }

    private func reconcileDisplays() {
        if writes.isIdle, let selection {
            appearanceChanged()
            applyWallpaper(selection.wallpapers.url(isDark: AppThemeService.liveSystemIsDark()), checkCurrent: true)
        }
        refreshWallpaperPlayback()
    }

    func configureLockScreenMedia() {
        guard let controller else { return }
        if kaset.lockScreen || LockScreenMediaController.enabled {
            let appearance = kaset.lockScreen ? kaset.lock : KasetSettings.LockAppearance(player: .details)
            if let card = controller.lockScreenMedia {
                card.configure(appearance)
            } else {
                let card = LockScreenMediaController(
                    media: controller.mediaController, appearance: appearance, lyrics: controller.workspaceBarManager.lyrics
                )
                controller.lockScreenMedia = card
                card.start(locked: controller.isLockScreenActive)
            }
        } else {
            controller.lockScreenMedia?.stop()
            controller.lockScreenMedia = nil
        }
    }

    func musicWallpaper(for display: CGDirectDisplayID) -> CGImage? {
        musicPanels.image(for: display)
    }

    private var canPresent: Bool {
        guard let controller else { return false }
        return controller.hasStartedServices && !controller.isLockScreenActive && !displaysAsleep && !sessionInactive
    }

    func lyricsPermissionChanged() {
        updateLyrics()
        controller?.lockScreenMedia?.lyricsPermissionChanged()
    }

    private func updateLyrics() {
        guard let controller else { return }
        let manager = controller.workspaceBarManager
        guard kaset.lockScreen, kaset.lock.showsLyrics, canPresent, manager.shellPermissions.access(.lyrics) == .ok
        else {
            lyricSubscription?.cancel()
            lyricSubscription = nil
            manager.lyrics.prefetch(nil)
            return
        }
        let media = controller.mediaController
        if lyricSubscription == nil {
            lyricSubscription = media.subscribe { [weak self] item in self?.prefetchLyrics(item) }
        }
        prefetchLyrics(media.media)
    }

    private func prefetchLyrics(_ item: ShellMedia?) {
        guard let controller else { return }
        let lyrics = controller.workspaceBarManager.lyrics
        guard let item, item.playing, controller.mediaController.kasetOwner(of: item) != nil,
              canPresent, LockScreenObserver.currentSessionScreenIsLocked() == false else {
            lyrics.prefetch(nil)
            return
        }
        lyrics.prefetch(ShellLyricsTrack(item))
    }

    func refreshWallpaperPlayback() {
        updateLyrics()
        musicDisplays = canPresent && kaset.desktop ? Set(Monitor.current().filter(kaset.includes).map(\.displayId)) : []
        music?.update(enabled: !musicDisplays.isEmpty, style: kaset.style)
        presentWallpapers()
    }

    private func presentWallpapers() {
        guard let controller else { return }
        let screens = NSScreen.screens
        let targets = music?.image == nil ? [] : musicDisplays
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animations = controller.motionPolicy.animationsEnabled && !reduceMotion
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let moving = !targets.isEmpty && canPresent && MusicGradientMotion.enabled(
            settings: kaset, playing: music?.playing == true, animations: animations, lowPower: lowPower
        )
        let changed = musicPanels.update(
            image: music?.image, screens: screens.filter { $0.displayId.map(targets.contains) == true },
            animated: canPresent && kaset.desktop && animations && !lowPower, moving: moving
        )
        let spectrum = controller.workspaceBarManager.spectrum
        if moving, kaset.reactive, AudioCapturePermission.status == .granted,
           LockScreenObserver.currentSessionScreenIsLocked() == false {
            spectrum.setWallpaperListener { [weak musicPanels] level in musicPanels?.pulse(level) }
        } else {
            spectrum.setWallpaperListener(nil)
            musicPanels.pulse(0)
        }
        for display in changed {
            controller.workspaceBarManager.wallpaperDidChange(on: display, to: nil)
        }
        if !changed.isEmpty { controller.windowActionHandlerStorage?.refreshOverviewWallpaper() }
        let dark = AppThemeService.liveSystemIsDark()
        guard canPresent, !reduceMotion,
              let wallpaper = selection?.wallpapers.url(isDark: dark),
              let motion = selection?.wallpapers.motion(isDark: dark)
        else {
            wallpaperPlayback.stop()
            return
        }
        let remaining = screens.filter { $0.displayId.map(targets.contains) != true }
        if remaining.isEmpty { wallpaperPlayback.stop() }
        else { wallpaperPlayback.show(wallpaper: wallpaper, motion: motion, on: remaining) }
    }

    // An earlier shell write can finish after another theme is picked. Only the final save publishes.
    @MainActor final class SelectionWrites {
        private var latest: (id: UUID, name: String)?
        private var worker: Task<Void, Never>?
        var isIdle: Bool {
            latest == nil
        }

        @discardableResult
        func submit(
            _ name: String, save: @escaping @MainActor (String) async throws -> Void,
            settled: @escaping @MainActor (String, Error?) -> Void
        ) -> Task<Void, Never> {
            latest = (UUID(), name)
            if let worker { return worker }
            let task = Task { @MainActor in
                while let current = self.latest {
                    let failure: Error?
                    do {
                        try await save(current.name)
                        failure = nil
                    } catch { failure = error }
                    guard self.latest?.id == current.id else { continue }
                    self.latest = nil
                    self.worker = nil
                    settled(current.name, failure)
                    return
                }
            }
            worker = task
            return task
        }
    }

    private func applyWallpaper(_ url: URL?, checkCurrent: Bool = false) {
        let workspace = NSWorkspace.shared
        wallpapers.apply(
            url,
            to: NSScreen.screens,
            id: { $0.displayId },
            checkCurrent: checkCurrent,
            current: { workspace.desktopImageURL(for: $0) }
        ) { screen, url in
            try workspace.setDesktopImageURL(url, for: screen, options: [
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                .allowClipping: true
            ])
            if let display = screen.displayId {
                controller?.workspaceBarManager.wallpaperDidChange(on: display, to: url)
            }
        }
    }

    struct DisplayWallpapers {
        private var applied: [CGDirectDisplayID: URL] = [:]

        mutating func apply<Screen>(
            _ url: URL?, to screens: [Screen], id: (Screen) -> CGDirectDisplayID?, checkCurrent: Bool,
            current: (Screen) -> URL?, write: (Screen, URL) throws -> Void
        ) {
            guard let url else {
                applied.removeAll()
                return
            }
            let connected = Set(screens.compactMap(id))
            applied = applied.filter { connected.contains($0.key) }
            for screen in screens {
                guard let display = id(screen) else { continue }
                if applied[display] == url,
                   !checkCurrent || current(screen)?.standardizedFileURL == url.standardizedFileURL { continue }
                do {
                    try write(screen, url)
                    applied[display] = url
                } catch {
                    applied[display] = nil
                    Log.shell
                        .error(
                            "Could not apply desktop wallpaper for display \(display): \(error.localizedDescription)"
                        )
                }
            }
        }
    }
}

extension WMController {
    func desktopThemeChoices() -> [DesktopThemeChoice] {
        let config = workspaceBarManager.commandPaletteConfig
        let dark = AppThemeService.liveSystemIsDark()
        return ShellProfiles.themes(of: config).compactMap { name in
            let preview = config.previewPalette(named: name)
            guard preview.themeName == name else { return nil }
            let colors = AppThemePalette(theme: preview.theme).scheme(dark: dark)
            return DesktopThemeChoice(
                id: name, title: ShellStyleText.paletteTitle(name),
                wallpaper: preview.themeWallpapers.url(isDark: dark),
                wallpaperArtist: preview.themeWallpapers.artist(isDark: dark),
                swatches: [ShellRole.background, .accent, .secondaryAccent, .foreground]
                    .compactMap { colors.roles[$0]?.hex },
                isSelected: name == config
                    .themeName && (!ShellConfig.isDesktopPalette(name) || name == config.desktopThemeName)
            )
        }
    }

    func applyDesktopTheme(_ name: String) {
        desktopThemes.apply(name, controller: self)
    }
}
