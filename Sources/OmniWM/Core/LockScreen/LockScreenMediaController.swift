// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Combine

@MainActor
protocol LockScreenMediaPresenting: AnyObject {
    func show(_ content: LockScreenContent, displayUUID: String?) -> Bool
    func hide()
}

@MainActor
final class LockScreenMediaController {
    static let enabled = ProcessInfo.processInfo.environment["OMNIWM_KASET_LOCK_PREVIEW"] == "1"

    private let media: MediaController
    private let lyrics: LyricsController?
    private var nextLine: Task<Void, Never>?
    private let presenter: any LockScreenMediaPresenting
    private let confirmedLock: () -> Bool
    private var appearance: KasetSettings.LockAppearance
    private var loadingIdle: Task<Void, Never>?
    private var idle: CGImage?
    private var musicBackground: CGImage?
    private var active = false
    private var observations = Set<AnyCancellable>()
    private var subscription: MediaController.Subscription?
    private var clock: Task<Void, Never>?
    private var decode: Task<Void, Never>?
    private var artwork: CGImage?
    private var requested: ArtworkKey?
    private var locked = false
    private var asleep = false
    private var inactive = false
    private var failed = false
    private var generation = 0

    private struct ArtworkKey: Equatable {
        let owner: Int32
        let title: String
        let artist: String
        let album: String
        let id: String?
    }

    init(
        media: MediaController,
        appearance: KasetSettings.LockAppearance = .init(),
        lyrics: LyricsController? = nil,
        presenter: any LockScreenMediaPresenting = LockScreenMediaPanel(),
        confirmedLock: @escaping () -> Bool = {
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
            return session["CGSSessionScreenIsLocked"] as? Bool == true
                && session["kCGSSessionOnConsoleKey"] as? Bool == true
        }
    ) {
        self.media = media
        self.lyrics = lyrics
        self.appearance = appearance
        self.presenter = presenter
        self.confirmedLock = confirmedLock
    }

    isolated deinit { stop() }

    func configure(_ next: KasetSettings.LockAppearance) {
        guard next != appearance else { return }
        suspend()
        loadingIdle?.cancel()
        loadingIdle = nil
        idle = nil
        appearance = next
        reconcile(refresh: true)
    }

    func start(locked: Bool) {
        if observations.isEmpty {
            let version = generation
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification
            ] {
                workspace.publisher(for: name).sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == version else { return }
                        self.handle(name)
                    }
                }.store(in: &observations)
            }
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == version, self.active else { return }
                        self.presenter.hide()
                        self.render()
                    }
                }.store(in: &observations)
        }
        setLocked(locked)
    }

    func handle(_ event: Notification.Name) {
        switch event {
        case NSWorkspace.screensDidSleepNotification: asleep = true
        case NSWorkspace.screensDidWakeNotification: asleep = false
        case NSWorkspace.sessionDidResignActiveNotification: inactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: inactive = false
        default: return
        }
        reconcile(refresh: true)
    }

    func setLocked(_ value: Bool) {
        locked = value
        reconcile()
    }

    func stop() {
        generation &+= 1
        observations.removeAll()
        locked = false
        asleep = false
        inactive = false
        loadingIdle?.cancel()
        loadingIdle = nil
        idle = nil
        suspend()
    }

    private func prepareIdle() {
        // Never open a new user file or trigger a file access prompt while locked.
        guard !failed, idle == nil, loadingIdle == nil, appearance.background != .system,
              appearance.background != .image || (!locked && !inactive && !asleep && !confirmedLock()) else { return }
        loadingIdle = Task { [weak self, appearance] in
            let image = await LockScreenBackdrop.load(appearance)
            guard !Task.isCancelled, let self, self.appearance == appearance else { return }
            loadingIdle = nil
            idle = image
            if active { render() }
        }
    }

    private func reconcile(refresh: Bool = false) {
        prepareIdle()
        guard locked, !asleep, !inactive, !failed else {
            suspend()
            return
        }
        guard !active else { return }
        active = true
        // The first subscription starts a fresh adapter. A surviving reader may have
        // kept one open across display sleep or a session switch.
        if appearance.needsMedia {
            if refresh && media.listening { media.refreshSnapshot() }
            subscription = media.subscribe { [weak self] _ in self?.render() }
        }
        render()
        guard active else { return }
        // A lock notification can precede the session flag. Also catch missed unlock events.
        clock = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard confirmedLock() else {
                    suspend()
                    return
                }
                // A skip can switch MediaRemote from WebKit to a state-only Kaset
                // publisher. Re-query even if the final WebKit notification was lost.
                ticks += 1
                let incomplete = requested == nil || requested?.id == nil
                if subscription != nil, ticks.isMultiple(of: 5) || (incomplete && ticks <= 3) {
                    media.refreshSnapshot()
                }
                render()
            }
        }
    }

    private func suspend() {
        active = false
        clock?.cancel()
        clock = nil
        subscription?.cancel()
        subscription = nil
        clearTrack()
        presenter.hide()
    }

    private func clearTrack() {
        nextLine?.cancel()
        nextLine = nil
        decode?.cancel()
        decode = nil
        artwork = nil
        requested = nil
        musicBackground = nil
    }

    private func render() {
        guard active, confirmedLock() else {
            clearTrack()
            presenter.hide()
            return
        }
        guard subscription != nil, let item = media.media, let owner = media.kasetOwner(of: item) else {
            clearTrack()
            present(nil)
            return
        }
        let key = ArtworkKey(owner: owner, title: item.title, artist: item.artist, album: item.album, id: item.artwork)
        if requested != key {
            clearTrack()
            requested = key
            if item.artwork != nil {
                decode = Task { [weak self, media] in
                    guard let image = await media.presentationArtwork(for: item),
                          !Task.isCancelled, self?.requested == key else { return }
                    self?.artwork = image
                    self?.render()
                    guard let style = self?.appearance.music, !Task.isCancelled else { return }
                    let rendered = await MusicWallpaperRenderer.render(image, style: style)
                    guard !Task.isCancelled, self?.requested == key else { return }
                    self?.musicBackground = rendered
                    self?.render()
                }
            }
        }
        present(item)
    }

    func lyricsPermissionChanged() {
        if active, appearance.showsLyrics { render() }
    }

    private func currentLine(_ item: ShellMedia, now: Double) -> String? {
        guard appearance.showsLyrics, let elapsed = Self.elapsed(item, now: now),
              let cue = lyrics?.cachedCue(for: item, elapsed: elapsed) else { return nil }
        // The progress clock checks once a second. Wake precisely for an earlier boundary.
        if item.playing, item.rate > 0, let next = cue.next {
            let delay = (next - elapsed) / item.rate
            if delay > 0, delay < 1 {
                nextLine = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0.015, delay)))
                    guard !Task.isCancelled else { return }
                    self?.render()
                }
            }
        }
        return cue.text
    }

    private func present(_ item: ShellMedia?) {
        nextLine?.cancel()
        nextLine = nil
        let now = Date().timeIntervalSince1970
        let progress = item.flatMap { Self.progress($0, now: now) }
        let line = item.flatMap { currentLine($0, now: now) }
        let backdrop = item?.playing == true ? musicBackground ?? idle : idle
        guard let content = LockScreenContent(
            player: appearance.player, item: item, artwork: artwork, progress: progress, backdrop: backdrop, lyric: line
        ) else {
            presenter.hide()
            return
        }
        guard presenter.show(content, displayUUID: appearance.displayUUID) else {
            failed = true
            suspend()
            Log.shell.error("Lock Screen media preview unavailable. Disabled for this session.")
            return
        }
    }

    static func elapsed(_ item: ShellMedia, now: TimeInterval) -> Double? {
        guard let elapsed = item.elapsed, elapsed.isFinite else { return nil }
        let delta = item.playing ? max(0, now - item.sampledAt) * item.rate : 0
        guard delta.isFinite else { return nil }
        return max(0, elapsed + delta)
    }

    static func progress(_ item: ShellMedia, now: TimeInterval) -> Double? {
        guard let duration = item.duration, duration.isFinite, duration > 0,
              let time = elapsed(item, now: now) else { return nil }
        return min(1, time / duration)
    }
}
