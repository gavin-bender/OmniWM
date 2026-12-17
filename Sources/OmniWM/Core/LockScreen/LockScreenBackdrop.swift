// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ImageIO
import UniformTypeIdentifiers

enum LockScreenBackdrop {
    @concurrent
    static func load(_ appearance: KasetSettings.LockAppearance) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        switch appearance.background {
        case .system: return nil
        case .image:
            guard let path = appearance.imagePath, path.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard let info = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .volumeIsLocalKey, .isUbiquitousItemKey, .fileSizeKey
            ]), info.isRegularFile == true, info.volumeIsLocal == true, info.isUbiquitousItem != true,
            let bytes = info.fileSize, bytes > 0, bytes <= 32 * 1024 * 1024,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let type = CGImageSourceGetType(source) as String?,
            [UTType.jpeg, .png, .heic, .tiff].contains(where: { $0.identifier == type }),
            CGImageSourceGetCount(source) == 1, !Task.isCancelled else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceThumbnailMaxPixelSize: 1536,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        case .twilight:
            return gradient([0x202543, 0x65487A, 0xEB926A])
        case .lagoon:
            return gradient([0x102442, 0x166978, 0x74D3AC])
        }
    }

    private static func gradient(_ stops: [Int]) -> CGImage? {
        let colors = stops.map { hex in
            CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil),
              let context = CGContext(data: nil, width: 768, height: 768, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.drawLinearGradient(ramp, start: CGPoint(x: 0, y: 768), end: CGPoint(x: 768, y: 0), options: [])
        return context.makeImage()
    }
}

// Only displayable values cross into AppKit. Cover-only mode never receives titles or artist names.
struct LockScreenContent {
    struct Details {
        let title: String
        let artist: String
        let playing: Bool
        let progress: Double?
        let lyric: String?
    }

    let details: Details?
    let cover: CGImage?
    let backdrop: CGImage?

    init?(
        player: KasetSettings.LockAppearance.Player, item: ShellMedia?, artwork: CGImage?,
        progress: Double?, backdrop: CGImage?, lyric: String? = nil
    ) {
        details = player == .details ? item.map {
            Details(title: $0.title, artist: $0.artist, playing: $0.playing, progress: progress, lyric: lyric)
        } : nil
        cover = player == .hidden || item == nil ? nil : artwork
        self.backdrop = backdrop
        if details == nil, cover == nil, backdrop == nil { return nil }
    }

    var compactWidth: CGFloat { details == nil && backdrop == nil ? 104 : 344 }
}
