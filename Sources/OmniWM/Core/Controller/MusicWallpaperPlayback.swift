// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class MusicWallpaperPlayback {
    private struct Source: Equatable {
        let owner: Int32
        let artwork: String
        let style: KasetSettings.Style
    }

    private let media: MediaController
    private let pauseGrace: Duration
    private let changed: () -> Void
    private var subscription: MediaController.Subscription?
    private var style = KasetSettings.Style.blur
    private var displayed: Source?
    private var pending: Source?
    private var rendering: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var missingCover: Task<Void, Never>?
    private(set) var image: CGImage?
    private(set) var playing = false
    private var ownerPID: Int32?

    init(media: MediaController, pauseGrace: Duration = .seconds(3), changed: @escaping () -> Void) {
        self.media = media
        self.pauseGrace = pauseGrace
        self.changed = changed
    }

    isolated deinit {
        rendering?.cancel()
        expiry?.cancel()
        missingCover?.cancel()
    }

    func update(enabled: Bool, style: KasetSettings.Style) {
        guard enabled else {
            subscription?.cancel()
            subscription = nil
            clear()
            return
        }
        guard subscription == nil || self.style != style else { return }
        self.style = style
        if subscription == nil {
            if media.listening { media.refreshSnapshot() }
            subscription = media.subscribe { [weak self] item in self?.receive(item) }
        }
        receive(media.media)
    }

    func ownerExited(_ pid: Int32) {
        if ownerPID == pid { clear() }
    }

    private func receive(_ item: ShellMedia?) {
        let wasPlaying = playing
        defer {
            if image != nil, wasPlaying != playing { changed() }
        }
        // An incomplete skip can outlast the adapter's coalescing window. Ask
        // once for the WebKit publisher, without polling an idle player.
        if item == nil, ownerPID != nil { media.refreshSnapshot() }
        guard let item, let owner = media.kasetOwner(of: item) else {
            clear()
            return
        }
        if ownerPID != owner {
            clear()
            ownerPID = owner
        }
        playing = item.playing && item.artwork != nil
        if !item.playing {
            missingCover?.cancel()
            missingCover = nil
            guard image != nil, displayed?.artwork == item.artwork else {
                clear()
                return
            }
            rendering?.cancel()
            rendering = nil
            pending = nil
            guard expiry == nil else { return }
            expiry = Task { [weak self, pauseGrace] in
                try? await Task.sleep(for: pauseGrace)
                guard !Task.isCancelled else { return }
                self?.clear()
            }
            return
        }
        expiry?.cancel()
        expiry = nil
        guard let artwork = item.artwork else {
            // Kaset often delivers the new title and image in separate events.
            guard missingCover == nil else { return }
            rendering?.cancel()
            rendering = nil
            pending = nil
            missingCover = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if self?.image != nil { self?.media.refreshSnapshot() }
                self?.clear()
            }
            return
        }
        missingCover?.cancel()
        missingCover = nil
        let next = Source(owner: owner, artwork: artwork, style: style)
        guard pending != next else { return }
        rendering?.cancel()
        rendering = nil
        pending = nil
        guard displayed != next else { return }
        pending = next
        rendering = Task { [weak self, media] in
            guard let cover = await media.presentationArtwork(for: item) else {
                guard !Task.isCancelled, let self, pending == next else { return }
                pending = nil
                rendering = nil
                if let current = media.media, current != item { receive(current) }
                else { clear() }
                return
            }
            let rendered = await MusicWallpaperRenderer.render(cover, style: next.style)
            guard let self, !Task.isCancelled, pending == next else { return }
            pending = nil
            rendering = nil
            guard let rendered, let current = media.media, current.playing,
                  current.artwork == artwork, media.kasetOwner(of: current) == owner
            else {
                clear()
                return
            }
            displayed = next
            image = rendered
            changed()
        }
    }

    private func clear() {
        playing = false
        expiry?.cancel()
        expiry = nil
        missingCover?.cancel()
        missingCover = nil
        rendering?.cancel()
        rendering = nil
        pending = nil
        displayed = nil
        ownerPID = nil
        guard image != nil else { return }
        image = nil
        changed()
    }
}
