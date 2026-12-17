// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import Synchronization
import UniformTypeIdentifiers

/// Fixed before the launch permission gate. Changing the preference takes
/// effect on relaunch, so outstanding streams cannot cross policy boundaries.
enum PreviewCaptureMode: String, Codable, Sendable {
    case limited, never, continuous

    private static let session = Mutex<PreviewCaptureMode?>(nil)

    // Fail closed before the app has read its per-Mac preference.
    static var current: Self { session.withLock { $0 ?? .never } }
    static var requiresLiveSwipes: Bool { session.withLock { $0?.usesRealWindows == true } }

    static func beginSession(_ mode: Self) {
        session.withLock { if $0 == nil { $0 = mode } }
    }

    var allowsCapture: Bool { self == .continuous }
    var usesRealWindows: Bool { !allowsCapture }

    @MainActor
    var supportsEdgeTiles: Bool { usesRealWindows || ScreenCapturePermissionMonitor.shared.isGranted }
}

@MainActor
enum PreviewArtwork {
    static func icon(for pid: pid_t) -> CGImage? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        let icon = app.icon ?? NSWorkspace.shared.icon(for: .application)
        var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

/// The only exception in limited mode. Consumers read the cached wallpaper
/// without triggering another capture, even after a failed sample.
@MainActor
final class WallpaperSample {
    static let shared = WallpaperSample()
    private struct Source: Equatable {
        let display: CGDirectDisplayID
        let bounds: CGRect
        let space: String?
        let url: URL?
        let modified: Date?

        @MainActor init(display: CGDirectDisplayID) {
            self.display = display
            bounds = CGDisplayBounds(display)
            space = SkyLight.displayUUID(for: display).flatMap { SkyLight.shared.currentSpaceUUID(forDisplay: $0) }
            url = NSScreen.screens.first { $0.displayId == display }.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
            modified = try? url?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
    }

    private var sample: (source: Source, image: CGImage)?
    private(set) var revision: UInt = 0

    func refresh(
        mode: PreviewCaptureMode = .current,
        display: CGDirectDisplayID = CGMainDisplayID(),
        authorized: () -> Bool = { CGPreflightScreenCaptureAccess() },
        capture: (CGRect) -> CGImage? = { SkyLight.shared.captureWallpaper(in: $0, oneTimeSample: true) }
    ) {
        revision &+= 1
        sample = nil
        guard mode == .limited, authorized() else { return }
        let source = Source(display: display)
        guard !source.bounds.isEmpty, let image = capture(source.bounds) else { return }
        sample = (source, image)
    }

    func image(for bounds: CGRect) -> CGImage? {
        guard let sample, sample.source.bounds == bounds, sample.source == Source(display: CGMainDisplayID()) else { return nil }
        return sample.image
    }
}
