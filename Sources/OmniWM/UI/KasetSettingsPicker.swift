// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI
import UniformTypeIdentifiers

struct KasetSettingsPicker: View {
    let editor: ShellDesktopEditor
    let config: ShellConfig
    @State private var presented = false
    @State private var draft = KasetSettings()
    @State private var saving = false
    @State private var cover: CGImage?
    @State private var backdrop: CGImage?
    @State private var lockTab = false
    @State private var playing = true
    @State private var idle: CGImage?
    @State private var imageMissing = false
    @State private var lockMusic: CGImage?
    @State private var previewLarge = false
    @State private var audioAccess: AppVolumeAccess?
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button("Music…", systemImage: "music.note") {
            draft = config.kaset
            audioAccess = AudioCapturePermission.status
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            lockTab = draft.lockScreen && !draft.desktop
            playing = true
            presented = true
        }
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Kaset").font(.headline)
                    Spacer()
                    if lockTab, let content = sampleContent, content.backdrop != nil {
                        Button("Preview Larger Layout…") { previewLarge = true }
                            .controlSize(.small)
                            .sheet(isPresented: $previewLarge) {
                                VStack(spacing: 12) {
                                    CardPreview(content: content, size: CGSize(width: 460, height: 420))
                                    Text("Preview only. The Lock Screen uses the compact card.")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Button("Done") { previewLarge = false }.keyboardShortcut(.defaultAction)
                                }.padding()
                            }
                    }
                }
                Picker("Customize", selection: $lockTab) {
                    Text("Desktop").tag(false)
                    Text("Lock Screen").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                if lockTab {
                    ViewThatFits(in: .vertical) {
                        VStack(alignment: .leading, spacing: 10) { lockSettings }.fixedSize(horizontal: false, vertical: true)
                        ScrollView { VStack(alignment: .leading, spacing: 10) { lockSettings } }
                    }.frame(maxHeight: 480)
                } else {
                    preview
                    Toggle("Use album artwork as my desktop wallpaper", isOn: $draft.desktop)
                    Picker("Style", selection: $draft.style) {
                        Text("Blurred Cover").tag(KasetSettings.Style.blur)
                        Text("Palette Gradient").tag(KasetSettings.Style.gradient)
                    }
                    .pickerStyle(.segmented)
                    if draft.style == .gradient { motionSettings }
                    displays
                }
                Divider()
                HStack {
                    Spacer()
                    Button("Cancel") { presented = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!valid)
                }
            }
            .frame(width: 356)
            .padding()
            .disabled(saving)
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                audioAccess = AudioCapturePermission.status
            }
            .onDisappear {
                idle = nil
                lockMusic = nil
                previewLarge = false
            }
        }
    }

    private var motionAllowed: Bool {
        !reduceMotion && !lowPower && editor.controller.motionPolicy.animationsEnabled
            && !editor.controller.isLockScreenActive
    }

    @ViewBuilder private var motionSettings: some View {
        Toggle("Animate gradient", isOn: $draft.animate)
        if draft.animate {
            if !motionAllowed {
                Text("Motion pauses with Reduce Motion, Low Power Mode or disabled animations.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("React to system audio", isOn: $draft.reactive)
                .disabled(audioAccess != .granted && !draft.reactive)
            Text("Other apps’ audio can affect the gradient. Sound levels are processed locally while Kaset plays. The wallpaper stops listening when locked.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if audioAccess == .unknown {
                Button("Allow System Audio…") {
                    guard !editor.controller.isLockScreenActive,
                          LockScreenObserver.currentSessionScreenIsLocked() == false else { return }
                    if !AudioCapturePermission.request({ granted in
                        Task { @MainActor in audioAccess = granted ? .granted : .denied }
                    }) {
                        audioAccess = nil
                    }
                }
            } else if audioAccess != .granted {
                Text("Audio reactivity is unavailable. Check System Settings → Privacy & Security → Screen & System Audio Recording.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var valid: Bool {
        if draft.desktop, draft.displays?.isEmpty == true { return false }
        guard draft.lockScreen else { return true }
        if draft.lock.background == .image, draft.lock.imagePath == nil || imageMissing { return false }
        return draft.lock.needsMedia || draft.lock.background != .system
    }

    private var lockSettings: some View {
        Group {
            lockPreview
            Picker("Preview", selection: $playing) {
                Text("Idle").tag(false)
                Text("Playing").tag(true)
            }.pickerStyle(.segmented)
            Toggle("Customize the Lock Screen", isOn: $draft.lockScreen)
            Picker("Display", selection: $draft.lock.displayUUID) {
                Text("Built-in Display").tag(String?.none)
                ForEach(editor.monitors) { monitor in
                    if let uuid = monitor.displayUUID, CGDisplayIsBuiltin(monitor.displayId) == 0 {
                        Text(monitor.name).tag(Optional(uuid))
                    }
                }
                if let uuid = draft.lock.displayUUID,
                   !editor.monitors.contains(where: { $0.displayUUID == uuid }) {
                    Text("Disconnected display").tag(Optional(uuid))
                }
            }
            Picker("Player", selection: $draft.lock.player) {
                Text("Hidden").tag(KasetSettings.LockAppearance.Player.hidden)
                Text("Cover Only").tag(KasetSettings.LockAppearance.Player.cover)
                Text("Track Details").tag(KasetSettings.LockAppearance.Player.details)
            }.pickerStyle(.segmented)
            if draft.lock.player == .details {
                let allowed = editor.controller.workspaceBarManager.shellPermissions.snapshot.access(.lyrics) == .ok
                Toggle("Show synced lyrics", isOn: $draft.lock.lyrics)
                    .disabled(!allowed && !draft.lock.lyrics)
                if !allowed {
                    Text("Lyrics are unavailable. Check Network Permissions → Lyrics.").font(.caption)
                }
                Text("While unlocked, OmniWM sends title, artist, album and duration to LRCLIB. The Lock Screen shows only lines already in memory.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Idle background", selection: $draft.lock.background) {
                Text("None").tag(KasetSettings.LockAppearance.Background.system)
                Text("Twilight").tag(KasetSettings.LockAppearance.Background.twilight)
                Text("Lagoon").tag(KasetSettings.LockAppearance.Background.lagoon)
                Text("Local Image").tag(KasetSettings.LockAppearance.Background.image)
            }
            .onChange(of: draft.lock.background) { _, background in
                playing = false
                if background != .image { draft.lock.imagePath = nil }
            }
            if draft.lock.background == .image {
                HStack {
                    Button("Choose Image…") { chooseImage() }
                    if let path = draft.lock.imagePath {
                        Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                }
                if imageMissing {
                    Text("Choose a local JPEG, PNG, HEIC or TIFF up to 32 MB.").font(.caption)
                }
            }
            Picker("While playing", selection: $draft.lock.music) {
                Text("Keep Idle Background").tag(KasetSettings.Style?.none)
                Text("Blurred Cover").tag(Optional(KasetSettings.Style.blur))
                Text("Palette Gradient").tag(Optional(KasetSettings.Style.gradient))
            }
            .onChange(of: draft.lock.music) { playing = true }
            if draft.lockScreen && !draft.lock.needsMedia && draft.lock.background == .system {
                Text("Choose a player or background to show.").font(.caption)
            }
            Text("Anyone looking at the selected display can see this card. It stays hidden when mirrored. Backgrounds fill the card so the clock and sign-in area stay clear.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sampleContent: LockScreenContent? {
        let song = ShellMedia(title: "Sample Song", artist: "Sample Artist", playing: true)
        return LockScreenContent(
            player: draft.lock.player, item: playing ? song : nil, artwork: cover,
            progress: 0.4, backdrop: playing ? lockMusic ?? idle : idle,
            lyric: draft.lock.showsLyrics ? String(localized: "Sample lyric line") : nil
        )
    }

    private var lockPreview: some View {
        ZStack {
            if let content = sampleContent {
                CardPreview(content: content, size: CGSize(width: content.compactWidth, height: 104))
            } else {
                Label("Standard Lock Screen", systemImage: "lock").foregroundStyle(.secondary)
            }
        }
        .frame(width: 356, height: 116)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .task(id: draft.lock) {
            imageMissing = false
            idle = nil
            lockMusic = nil
            let settings = draft.lock
            let image = await LockScreenBackdrop.load(settings)
            guard !Task.isCancelled else { return }
            idle = image
            imageMissing = settings.background == .image && image == nil
            if cover == nil {
                let sample = await Self.sampleCover()
                guard !Task.isCancelled else { return }
                cover = sample
            }
            if let style = settings.music, let cover {
                let rendered = await MusicWallpaperRenderer.render(cover, style: style)
                if !Task.isCancelled { lockMusic = rendered }
            }
        }
    }

    private struct CardPreview: NSViewRepresentable {
        let content: LockScreenContent
        let size: CGSize
        func makeNSView(context: Context) -> LockScreenCardView { LockScreenCardView() }
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: LockScreenCardView, context: Context) -> CGSize? {
            size
        }
        func updateNSView(_ view: LockScreenCardView, context: Context) {
            view.setFrameSize(size)
            view.update(content)
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic, .tiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft.lock.imagePath = url.path
        playing = false
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("All Displays", isOn: Binding(
                get: { draft.displays == nil },
                set: { all in
                    draft.displays = all ? nil : Set(editor.monitors.map { KasetSettings.key(for: $0) })
                }
            ))
            if let selected = draft.displays, draft.desktop {
                let disconnected = selected.subtracting(editor.monitors.map { KasetSettings.key(for: $0) }).sorted()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(editor.monitors) { monitor in
                            let key = KasetSettings.key(for: monitor)
                            Toggle(monitor.name, isOn: Binding(
                                get: { selected.contains(key) },
                                set: { include in
                                    if include { draft.displays?.insert(key) }
                                    else { draft.displays?.remove(key) }
                                }
                            ))
                        }
                        ForEach(disconnected, id: \.self) { key in
                            Toggle("Disconnected (\(key.prefix(8)))", isOn: Binding(
                                get: { true }, set: { _ in draft.displays?.remove(key) }
                            ))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(96, CGFloat(editor.monitors.count + disconnected.count) * 26))
                .padding(.leading)
                if selected.isEmpty { Text("Choose at least one display.").font(.caption) }
            }
        }
        .disabled(!draft.desktop)
    }

    private var preview: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if let backdrop {
                Image(decorative: backdrop, scale: 1).resizable().scaledToFill()
                    .frame(width: 356, height: 144)
                if draft.style == .gradient, draft.animate, motionAllowed {
                    GradientPreview(image: backdrop).frame(width: 356, height: 144)
                }
            }
        }
        .frame(width: 356, height: 144)
        .overlay(alignment: .bottomTrailing) {
            Text("Sample desktop").font(.caption2).padding(5).background(.black.opacity(0.5), in: Capsule()).padding(8)
        }
        .foregroundStyle(.white)
        .clipShape(.rect(cornerRadius: 10))
        .task(id: draft.style) {
            let sample: CGImage?
            if let cover { sample = cover } else { sample = await Self.sampleCover() }
            guard let sample, !Task.isCancelled else { return }
            cover = sample
            let image = await MusicWallpaperRenderer.render(sample, style: draft.style)
            if !Task.isCancelled { backdrop = image }
        }
    }

    private struct GradientPreview: NSViewRepresentable {
        let image: CGImage
        func makeCoordinator() -> MusicGradientMotion { MusicGradientMotion() }
        func makeNSView(context: Context) -> NSView {
            let view = NSView(frame: CGRect(x: 0, y: 0, width: 356, height: 144))
            view.wantsLayer = true
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {
            if let layer = view.layer { context.coordinator.update(on: layer, image: image) }
        }
        static func dismantleNSView(_ view: NSView, coordinator: MusicGradientMotion) {
            coordinator.stop()
        }
    }

    @concurrent
    private static func sampleCover() async -> CGImage? {
        guard let url = ShellDefaults.bundledFile("themes/wallpapers/tokyo-night-shinjuku-dark.jpg"),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return MediaAdapterReader.thumbnail(bytes, limit: 512)
    }

    private func save() {
        saving = true
        Task { [settings = draft, profile = config.profile, configuration = editor.configuration] in
            let saved = await editor.run {
                _ = try await configuration.editFile(refreshMetadata: false, scansSources: false) {
                    try settings.save(profile: profile, in: $0)
                }
            }
            saving = false
            if saved { presented = false }
        }
    }
}
