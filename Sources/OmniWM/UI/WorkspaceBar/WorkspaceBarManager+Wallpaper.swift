// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class WorkspaceBarWallpaperSamples {
    struct Layout: Equatable {
        let screen: CGRect
        let frame: CGRect
        let position: WorkspaceBarPosition
        let contrast: ShellBarContrast?
        let opacity: Double
        let widgets: [String: CGRect]
    }

    struct Sample {
        let image: CGImage
        let layout: Layout
        let panelDark: Bool?
        let widgetDark: [String: Bool]
    }

    let wallpapers = OverviewWallpaperCache()
    var images: [CGDirectDisplayID: CGImage?] = [:]
    var panels: [ShellBarKey: Sample] = [:]

    func image(for display: CGDirectDisplayID) -> CGImage? {
        if let cached = images[display] { return cached }
        let image = wallpapers.fileImage(for: display, maxPixelSize: 512)
        images[display] = .some(image)
        return image
    }

    func sample(_ layout: Layout, image: CGImage, key: ShellBarKey) -> Sample {
        if let cached = panels[key], cached.image === image, cached.layout == layout { return cached }
        let panel = WorkspaceBarManager.wallpaperIsDark(
            image, behind: layout.frame, on: layout.screen, position: layout.position, contrast: layout.contrast
        )
        let local = layout.widgets.compactMapValues {
            WorkspaceBarManager.wallpaperIsDark(
                image, behind: $0, on: layout.screen, barFrame: layout.frame, position: layout.position,
                contrast: layout.contrast, opacity: panel == false ? 0 : layout.opacity
            )
        }
        let sample = Sample(image: image, layout: layout, panelDark: panel, widgetDark: local)
        panels[key] = sample
        return sample
    }
}

extension WorkspaceBarManager {
    func refreshNativeBackdrop(for instance: WorkspaceBarInstance, wallpaperURL: URL? = nil) {
        guard let backdrop = instance.nativeBackdrop, let left = instance.primary.lastAppliedFrame,
              let right = instance.secondary?.lastAppliedFrame
        else { return }
        backdrop.update(instance: instance, left: left, right: right) {
            let monitor = instance.monitor
            if let image = controller?.desktopThemes.musicWallpaper(for: monitor.displayId) { return image }
            let pixels = OverviewWallpaperCache.bucketedPixelSize(monitor.frame.width * monitor.backingScale)
            // The desktop can still be transitioning after macOS accepts the new wallpaper.
            if let wallpaperURL,
               let image = nativeBackdropWallpapers.fileImage(for: monitor.displayId, maxPixelSize: pixels,
                                                            sourceURL: wallpaperURL)
            {
                return image
            }
            return nativeBackdropWallpapers.image(for: monitor.displayId, maxPixelSize: pixels)
        }
    }

    private func invalidateNativeBackdrops() {
        nativeBackdropWallpapers.invalidateCaptures()
        for instance in barsByMonitor.values { instance.nativeBackdrop?.invalidateWallpaper() }
    }

    func updateWallpaperMonitoring() {
        guard let shellHost,
              barsByMonitor.values.contains(where: {
                  $0.nativeBackdrop != nil || $0.model.snapshot.baseBackgroundStyle == .transparent
              })
        else {
            wallpaperRefresh?.cancel()
            wallpaperRefresh = nil
            wallpaperLayoutRefresh?.cancel()
            wallpaperLayoutRefresh = nil
            wallpaperSamples = nil
            nativeBackdropWallpapers.clear()
            shellHost?.setWallpaperContrast([:])
            return
        }
        if wallpaperRefresh == nil {
            wallpaperSamples = WorkspaceBarWallpaperSamples()
            wallpaperRefresh = Task { [weak self] in
                while !Task.isCancelled {
                    self?.wallpaperSamples?.images.removeAll()
                    self?.invalidateNativeBackdrops()
                    self?.refreshWallpaperContrast()
                    try? await Task.sleep(for: .seconds(15))
                }
            }
        }
        if shellHost.config.desktopThemeName != nil || shellHost.config.kaset.desktop { scheduleWallpaperLayoutRefresh() }
    }

    func wallpaperDidChange(on display: CGDirectDisplayID, to url: URL?) {
        wallpaperSamples?.images.removeValue(forKey: display)
        nativeBackdropWallpapers.invalidateCaptures()
        if let instance = barsByMonitor[.init(displayId: display)], let backdrop = instance.nativeBackdrop {
            backdrop.invalidateWallpaper()
            refreshNativeBackdrop(for: instance, wallpaperURL: url)
        }
        scheduleWallpaperLayoutRefresh()
    }

    private func scheduleWallpaperLayoutRefresh() {
        guard wallpaperSamples != nil, wallpaperLayoutRefresh == nil else { return }
        // Wait for SwiftUI to place and animate resized slots before sampling their visible bounds.
        wallpaperLayoutRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            wallpaperLayoutRefresh = nil
            refreshWallpaperContrast()
        }
    }

    private func refreshWallpaperContrast() {
        guard let wallpaperSamples else { return }
        var values: [ShellBarKey: Bool] = [:]
        var widgets: [ShellBarKey: [String: Bool]] = [:]
        var visible = Set<ShellBarKey>()
        for instance in barsByMonitor.values where instance.primary.panel.isVisible {
            refreshNativeBackdrop(for: instance)
        }
        for instance in barsByMonitor.values where instance.model.snapshot.baseBackgroundStyle == .transparent {
            let panels = [instance.primary, instance.secondary].compactMap { $0 }.filter { $0.panel.isVisible }
            let monitor = instance.monitor
            var darkWallpaper: [WorkspaceBarIslandSlice: Bool] = [:]
            defer { instance.model.darkWallpaper = darkWallpaper }
            guard !panels.isEmpty,
                  let image = controller?.desktopThemes.musicWallpaper(for: monitor.displayId)
                    ?? instance.nativeBackdrop?.wallpaper ?? wallpaperSamples.image(for: monitor.displayId)
            else { continue }
            for panel in panels {
                guard let frame = panel.lastAppliedFrame else { continue }
                let key = ShellBarKey(monitor: monitor.id, island: panel.slice)
                visible.insert(key)
                let contrast = instance.model.snapshot.barContrast
                let frames = contrast == nil ? [:] : (panel.hostingView as? WorkspaceBarHostingView)?
                    .widgetScreenFrames ?? [:]
                let layout = WorkspaceBarWallpaperSamples.Layout(
                    screen: monitor.frame, frame: frame, position: instance.model.position ?? .overlappingMenuBar,
                    contrast: contrast, opacity: instance.model.snapshot.backgroundOpacity, widgets: frames
                )
                let sample = wallpaperSamples.sample(layout, image: image, key: key)
                values[key] = sample.panelDark
                darkWallpaper[panel.slice] = sample.panelDark
                widgets[key] = sample.widgetDark
            }
        }
        wallpaperSamples.panels = wallpaperSamples.panels.filter { visible.contains($0.key) }
        shellHost?.setWallpaperContrast(values, widgets: widgets)
    }

    static func wallpaperIsDark(
        _ image: CGImage, behind frame: CGRect, on screen: CGRect, barFrame: CGRect? = nil,
        position: WorkspaceBarPosition = .overlappingMenuBar, contrast: ShellBarContrast? = nil, opacity: Double = 0
    ) -> Bool? {
        // Sample the central band where the glyphs sit, excluding the empty padding of each slot.
        var sampled = frame
        if contrast != nil {
            sampled = position.isVertical ? frame.insetBy(dx: frame.width * 0.15, dy: 0)
                : frame.insetBy(dx: 0, dy: frame.height * 0.15)
        }
        let region = screen.intersection(sampled)
        guard !region.isEmpty else { return nil }
        // Center-crop the wallpaper file to the display’s aspect ratio.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(width / screen.width, height / screen.height)
        let crop = CGRect(
            x: (width - screen.width * scale) / 2 + (region.minX - screen.minX) * scale,
            y: (height - screen.height * scale) / 2 + (screen.maxY - region.maxY) * scale,
            width: region.width * scale,
            height: region.height * scale
        ).integral
        let w = position.isVertical ? 8 : 32
        let h = position.isVertical ? 32 : 8
        guard let strip = image.cropping(to: crop), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(strip, in: CGRect(x: 0, y: 0, width: w, height: h))
        if contrast != nil, let barFrame, opacity > 0 {
            let stops = ShellBarContrast.gradientStops(opacity: opacity)
            if let gradient = CGGradient(
                colorsSpace: space,
                colors: stops.map(\.color) as CFArray,
                locations: stops.map(\.location)
            ) {
                let start = position.gradientStart
                let end = position.gradientEnd
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(
                        x: (barFrame.minX + x * barFrame.width - region.minX) * CGFloat(w) / region.width,
                        y: (barFrame.maxY - y * barFrame.height - region.minY) * CGFloat(h) / region.height
                    )
                }
                context.drawLinearGradient(
                    gradient,
                    start: point(start.x, start.y),
                    end: point(end.x, end.y),
                    options: []
                )
            }
        }
        let luminances = stride(from: 0, to: w * h * 4, by: 4).map { i in
            ShellRGBA(
                red: Double(pixels[i]) / 255,
                green: Double(pixels[i + 1]) / 255,
                blue: Double(pixels[i + 2]) / 255
            ).luminance
        }
        // Require most of the area under the glyphs to be bright before removing their dark backing.
        return luminances.sorted()[luminances.count / 4] < ShellBarContrast.lightGround
    }
}
