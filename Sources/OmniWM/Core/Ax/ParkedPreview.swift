// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import OmniWMSystemGestures

struct ParkedPreview: Codable {
    let session: UUID
    let owner: NativeParkedWindows.Owner
    private(set) var base: CGRect
    let target: CGRect
    // A retarget can be interrupted before or after the Dock applies it.
    // Keep both known transforms in the recovery journal.
    let previousTarget: CGRect?
    let batch: Bool
    // Missing in existing journals, which only contain ordered-out windows.
    let orderedInAtStart: Bool?
    var borrowedVisible: Bool { orderedInAtStart == true }

    init?(session: UUID, owner: NativeParkedWindows.Owner, base: CGRect, tile: CGRect, batch: Bool,
          borrowedVisible: Bool = false, previousTarget: CGRect? = nil) {
        guard base.size.hasFinitePositiveDimensions(), tile.size.hasFinitePositiveDimensions(),
              tile.midX.isFinite, tile.midY.isFinite else { return nil }
        let scale = min(1, tile.width / base.width, tile.height / base.height)
        let width = floor(base.width * scale)
        let height = width / (base.width / base.height)
        guard width >= 8, height >= 8, width / base.width >= 1.0 / 256 else { return nil }
        self.session = session
        self.owner = owner
        self.base = base
        self.batch = batch
        self.previousTarget = previousTarget
        orderedInAtStart = borrowedVisible
        // The legacy Dock handler computes an integer target height from width.
        let h = batch ? height : floor(height)
        target = CGRect(x: tile.midX - width / 2, y: tile.midY - h / 2, width: width, height: h)
    }

    /// Niri can position most of a column beyond the display edge. Only
    /// on-screen portions need shielding, including those on other displays.
    static func canCover(_ source: CGRect, with shield: CGRect, displays: [CGRect]) -> Bool {
        guard !source.isEmpty, !shield.isEmpty, displays.contains(shield) else { return false }
        return displays.allSatisfy { display in
            let visible = source.intersection(display)
            return visible.isEmpty || shield.contains(visible)
        }
    }

    func ownsTransform(_ geometry: Geometry) -> Bool {
        // A display change can relocate the native frame while the old drawing transform is still applied.
        let original = Geometry(base: base, matrix: geometry.matrix)
        return original.matches(target) || previousTarget.map(original.matches) == true
    }

    func restoring(to base: CGRect) -> Self {
        var preview = self
        preview.base = base
        return preview
    }

    struct Geometry {
        let base: CGRect
        let matrix: CGAffineTransform

        var atBase: Bool { omniwm_dock_slide_at_position(matrix, base.origin) }

        func matches(_ target: CGRect) -> Bool {
            guard matrix.a > 0, matrix.d > 0, matrix.b == 0, matrix.c == 0 else { return false }
            let actual = CGRect(origin: .zero, size: base.size).applying(matrix.inverted())
            return actual.approximatelyEqual(to: target, tolerance: 0.5)
        }
    }
}

@MainActor
struct ParkedPreviewTransport {
    var batchAvailable: () -> Bool = { omniwm_dock_batch_available() }
    var show: (UInt32) -> Bool = { omniwm_dock_show_parked_preview($0) }
    var geometry: (UInt32) -> ParkedPreview.Geometry? = { id in
        var base = CGRect.zero
        var matrix = CGAffineTransform.identity
        guard omniwm_dock_slide_geometry(id, &base, &matrix) else { return nil }
        return .init(base: base, matrix: matrix)
    }
    var eligible: (UInt32, CGRect) -> Bool = { id, target in
        let sky = SkyLight.shared
        guard let info = sky.queryWindowInfo(id), info.id == id, info.level == 0, info.parentId == 0,
              !info.hasModalTag, let app = NSRunningApplication(processIdentifier: info.pid), !app.isHidden else {
            return false
        }
        // A scrolling target can extend past a physical edge, but it must
        // never spill onto another display behind a different panel.
        let screens = NSScreen.screens
        let frame = ScreenCoordinateSpace.toAppKit(rect: target)
        guard let screen = screens.first(where: { $0.frame.intersects(frame) }),
              ParkedPreview.canCover(frame, with: screen.frame, displays: screens.map(\.frame)),
              let display = screen.displayId else { return false }
        let spaces = sky.spacesForWindow(id)
        guard spaces.count == 1, let space = spaces.first else { return false }
        let uuid = SkyLight.displayUUID(for: display)
        return sky.managedSpaces().contains { entry in
            entry.currentSpaceId == space && !entry.fullscreenSpaceIds.contains(space) &&
                (entry.displayIdentifier == uuid || entry.displayIdentifier == String(display) ||
                    (entry.displayIdentifier == "Main" && display == CGMainDisplayID()) ||
                    sky.displaysHaveSeparateSpaces == .disabled)
        }
    }
    var submit: ([UInt32: ParkedPreview], Bool) -> Bool = { records, reset in
        guard let first = records.values.first else { return false }
        if first.batch {
            let transforms = records.map { id, record in
                let frame = reset ? record.base : record.target
                return OmniWMDockTransform(window: id, x: Float(frame.minX), y: Float(frame.minY),
                                           scale: Float(frame.width / record.base.width))
            }
            return omniwm_dock_batch_submit(transforms, transforms.count)
        }
        let moves = records.map { id, record in
            let frame = reset ? record.base : record.target
            return OmniWMDockSlideMove(window: id, baseWidth: Float(frame.width), baseHeight: Float(frame.height),
                                        target: frame.origin, resetFirst: reset || record.previousTarget != nil,
                                        apply: !reset)
        }
        return omniwm_dock_slide_submit(moves, moves.count)
    }
}
