// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMSystemGestures

@MainActor
final class NativeParkedWindows {
    struct Owner: Codable, Equatable {
        let pid: pid_t
        let launchDate: Date
    }

    private let defaults: UserDefaults
    private let owner: @MainActor (UInt32) -> Owner?
    private let orderedIn: @MainActor (UInt32) -> Bool?
    private let order: @MainActor (UInt32, Bool) -> Bool
    private let enqueueOrder: (@MainActor (UInt32, Bool) -> Bool)?
    private let available: @MainActor () -> Bool
    private let key = "nativeParkedWindowOrders"
    private var records: [UInt32: Owner] = [:]
    private var unconfirmedOrders: Set<UInt32> = []
    private var started = false
    private var active = false
    private let previewKey = "nativeParkedWindowPreviews"
    private var previews: [UInt32: ParkedPreview] = [:]
    private var cleanupTasks: [UInt32: Task<Void, Never>] = [:]
    var previewTransport = ParkedPreviewTransport()

    var visiblePreviewOwners: (@MainActor (Set<UInt32>) -> [UInt32: Owner]?)?

    convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, owner: Self.windowOwner, enqueueOrder: { omniwm_dock_slide_enqueue_window_order($0, $1) })
        visiblePreviewOwners = Self.queryVisiblePreviewOwners
    }

    init(defaults: UserDefaults = .standard,
         owner: @escaping @MainActor (UInt32) -> Owner?,
         orderedIn: @escaping @MainActor (UInt32) -> Bool? = { SkyLight.shared.isWindowOrderedIn($0) },
         order: @escaping @MainActor (UInt32, Bool) -> Bool = { omniwm_dock_order_parked_window($0, $1) },
         enqueueOrder: (@MainActor (UInt32, Bool) -> Bool)? = nil,
         available: @escaping @MainActor () -> Bool = { omniwm_dock_slide_available() }) {
        self.defaults = defaults
        self.owner = owner
        self.orderedIn = orderedIn
        self.order = order
        self.enqueueOrder = enqueueOrder
        self.available = available
    }

    // A scrolling frame only moves already ordered-in previews. Resolve the
    // whole set in one inventory read. Keep the by-ID lookup for recovery
    // and for parked windows, which can be absent from the visible inventory.
    private static func queryVisiblePreviewOwners(_ ids: Set<UInt32>) -> [UInt32: Owner]? {
        guard let windows = SkyLight.shared.queryWindowInfo(windowIds: ids) else { return nil }
        var owners: [UInt32: Owner] = [:]
        for (id, info) in windows {
            guard info.id == id, info.attributes & 0x2 != 0 else { continue }
            owners[id] = processOwner(info.pid)
        }
        return owners
    }

    static func windowOwner(_ id: UInt32) -> Owner? {
        windowPID(id).flatMap(processOwner)
    }

    private static func processOwner(_ pid: pid_t) -> Owner? {
        guard pid > 0, let date = NSRunningApplication(processIdentifier: pid)?.launchDate ?? kernelStartDate(pid) else { return nil }
        return Owner(pid: pid, launchDate: date)
    }

    // Finder can lack an AppKit launch date. Use the kernel's process start time
    // rather than trusting a reusable PID, including when recovering after a restart.
    static func kernelStartDate(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    static func windowPID(_ id: UInt32) -> pid_t? {
        // The relative window-list API omits ordered-out windows. Request the
        // description by ID so a window we hid remains identifiable until reveal.
        var rawID = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &rawID, 1, nil),
              let rows = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]],
              let row = rows.first, row[kCGWindowNumber as String] as? UInt32 == id else { return nil }
        return row[kCGWindowOwnerPID as String] as? pid_t
    }

    func start() {
        guard !started else { return }
        started = true
        if let data = defaults.data(forKey: key),
           let previous = try? JSONDecoder().decode([UInt32: Owner].self, from: data) {
            records = previous
        }
        if let data = defaults.data(forKey: previewKey),
           let previous = try? JSONDecoder().decode([UInt32: ParkedPreview].self, from: data) {
            previews = previous.filter { $0.value.borrowedVisible || records[$0.key] == $0.value.owner }
        }
        activateIfAvailable()
    }

    func activateIfAvailable() {
        guard started, !active, available() else { return }
        active = true
        restoreAll()
    }

    func owns(_ token: WindowToken) -> Bool {
        UInt32(exactly: token.windowId).flatMap { records[$0]?.pid } == token.pid
    }

    func isSlideHidden(_ token: WindowToken) -> Bool {
        guard let id = UInt32(exactly: token.windowId), owns(token) else { return false }
        return orderedIn(id) == false
    }

    func stillExists(_ token: WindowToken) -> Bool {
        guard let id = UInt32(exactly: token.windowId), let saved = records[id],
              saved.pid == token.pid else { return false }
        return owner(id) == saved
    }

    var supportsSlideOrders: Bool { enqueueOrder != nil }

    func slideOwner(_ info: WindowServerInfo) -> Owner? {
        guard active, supportsSlideOrders, previews[info.id] == nil,
              let identity = Self.processOwner(info.pid) else { return nil }
        return (records[info.id].map { $0 == identity } ?? (info.isOrderedIn == true)) ? identity : nil
    }

    func enqueueSlideOrder(_ id: UInt32, owner identity: Owner, visible: Bool) -> Bool {
        guard active, let enqueueOrder, previews[id] == nil else { return false }
        let saved = records[id]
        guard saved == nil ? !visible : saved == identity else { return false }
        if saved == nil {
            // Persist before sending even when no synchronous confirmation is expected.
            records[id] = identity
            save()
        }
        guard enqueueOrder(id, visible) else {
            if saved == nil {
                records[id] = nil
                save()
            }
            return false
        }
        unconfirmedOrders.insert(id)
        return true
    }

    func confirmSlideOrder(_ id: UInt32, owner identity: Owner, visible: Bool) {
        guard records[id] == identity, previews[id] == nil else { return }
        unconfirmedOrders.remove(id)
        if visible {
            records[id] = nil
            save()
        }
    }

    func confirmSlideHide(_ token: WindowToken) -> Bool {
        guard active, let id = UInt32(exactly: token.windowId), previews[id] == nil else { return false }
        hide(token, reassert: true)
        // A queued reveal can still be pending even if readback says hidden.
        // Wait for the subsequent hide to be accepted and published.
        guard !unconfirmedOrders.contains(id), orderedIn(id) == false,
              let current = owner(id), current.pid == token.pid else { return false }
        // An app can order itself out after a confirmed reveal released our record.
        return records[id].map { $0 == current } ?? true
    }

    func hide(_ token: WindowToken) {
        hide(token, reassert: false)
    }

    private func hide(_ token: WindowToken, reassert: Bool) {
        guard active, let id = UInt32(exactly: token.windowId) else { return }
        if let preview = previews[id], preview.owner.pid == token.pid {
            guard endPreview(id, session: preview.session), preview.borrowedVisible else { return }
        }
        if let saved = records[id] {
            guard (unconfirmedOrders.contains(id) || (reassert && orderedIn(id) == true)),
                  saved.pid == token.pid, owner(id) == saved else { return }
        } else {
            guard orderedIn(id) == true, let identity = owner(id), identity.pid == token.pid else { return }
            // Persist ownership before dispatch so a relaunch can undo an interrupted hide.
            records[id] = identity
            save()
        }
        // The Dock can finish a submitted hide after its reply times out.
        // Keep ownership until a subsequent reveal has been confirmed.
        if order(id, false) {
            unconfirmedOrders.remove(id)
        } else {
            unconfirmedOrders.insert(id)
        }
    }

    func reveal(_ token: WindowToken) {
        guard owns(token), let id = UInt32(exactly: token.windowId) else { return }
        restore(id)
    }

    func restoreVisible(where shouldReveal: (WindowToken) -> Bool) {
        for (id, identity) in records where shouldReveal(.init(pid: identity.pid, windowId: Int(id))) {
            restore(id)
        }
    }

    func stop() {
        restoreAll()
        active = false
        started = false
    }

    private func restoreAll() {
        for (id, preview) in previews where preview.borrowedVisible {
            endPreview(id, session: preview.session)
        }
        for id in Array(records.keys) { restore(id) }
    }

    private func restore(_ id: UInt32) {
        guard let saved = records[id] else { return }
        guard let current = owner(id) else {
            // A failed read cannot establish that the saved owner was replaced.
            if Self.processOwner(saved.pid) == saved { return }
            records[id] = nil
            unconfirmedOrders.remove(id)
            save()
            return
        }
        if current == saved {
            if let preview = previews[id], !endPreview(id, session: preview.session, reveal: true) { return }
            // Queue the reveal behind the hide even if WindowServer still
            // reports the pre-hide state during a rapid workspace switch.
            guard available() else { return }
            guard order(id, true), orderedIn(id) == true else {
                unconfirmedOrders.insert(id)
                return
            }
        }
        records[id] = nil
        unconfirmedOrders.remove(id)
        save()
    }

    private func save() {
        let remaining = previews.filter { $0.value.borrowedVisible || records[$0.key] == $0.value.owner }
        if remaining.count != previews.count {
            previews = remaining
            savePreviews()
        }
        if records.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
        }
    }
}

extension NativeParkedWindows {
    private func savePreviews() {
        if previews.isEmpty {
            defaults.removeObject(forKey: previewKey)
        } else if let data = try? JSONEncoder().encode(previews) {
            defaults.set(data, forKey: previewKey)
        }
    }

    func canPreview(_ token: WindowToken) -> Bool {
        guard active, let id = UInt32(exactly: token.windowId), owns(token),
              previews[id] == nil, !unconfirmedOrders.contains(id) else { return false }
        return orderedIn(id) == false && stillExists(token)
    }

    // Only a full-display shield can supply a covered source frame.
    // Never acquire parking ownership or change ordering for these windows.
    func visibleSource(_ token: WindowToken) -> CGRect? {
        guard active, let id = UInt32(exactly: token.windowId), records[id] == nil,
              previews[id] == nil, orderedIn(id) == true, owner(id)?.pid == token.pid,
              let geometry = previewTransport.geometry(id), geometry.atBase else { return nil }
        return geometry.base
    }

    // Keep the native parking record throughout a preview. Normal layout
    // reveal, hiding again, shutdown and crash recovery all converge on endPreview.
    func stagePreviews(_ targets: [WindowToken: CGRect], session: UUID,
                       coveredSources: [WindowToken: CGRect] = [:]) -> [UInt32: ParkedPreview] {
        guard active, !targets.isEmpty, targets.count <= 255, available() else { return [:] }
        let batch = previewTransport.batchAvailable()
        var staged: [UInt32: ParkedPreview] = [:]
        for (token, rect) in targets {
            guard let id = UInt32(exactly: token.windowId), staged[id] == nil else { continue }
            let source = coveredSources[token]
            let identity: Owner?
            if let source {
                guard visibleSource(token) == source else { continue }
                identity = owner(id)
            } else {
                guard canPreview(token) else { continue }
                identity = records[id]
            }
            guard let identity, identity.pid == token.pid, previewTransport.eligible(id, rect),
                  let geometry = previewTransport.geometry(id), geometry.atBase,
                  source == nil || source == geometry.base,
                  let preview = ParkedPreview(session: session, owner: identity, base: geometry.base,
                                              tile: rect, batch: batch, borrowedVisible: source != nil) else { continue }
            staged[id] = preview
        }
        guard !staged.isEmpty else { return [:] }
        previews.merge(staged) { old, _ in old }
        savePreviews()
        guard previewTransport.submit(staged, false) else {
            // Existing previews may still be following the scroll gesture.
            for id in staged.keys { endPreview(id, session: session) }
            return [:]
        }
        return staged
    }

    /// Move only the transforms we still own. The legacy transport queues the
    /// reset and replacement together, without hiding or reordering the window.
    func movePreviews(_ tiles: [UInt32: CGRect], session: UUID) -> [UInt32: ParkedPreview] {
        guard active, !tiles.isEmpty else { return [:] }
        let owners = visiblePreviewOwners?(Set(tiles.keys))
        var moving: [UInt32: ParkedPreview] = [:]
        var unchanged: [UInt32: ParkedPreview] = [:]
        for (id, tile) in tiles {
            guard let old = previews[id], old.session == session, cleanupTasks[id] == nil,
                  let next = ParkedPreview(session: session, owner: old.owner, base: old.base,
                                           tile: tile, batch: old.batch, borrowedVisible: old.borrowedVisible,
                                           previousTarget: old.target) else { continue }
            if let owners, let current = owners[id] {
                guard current == old.owner, transformMatches(id, old) else { continue }
            } else {
                guard previewMatches(id, session: session, visible: true) else { continue }
            }
            if next.target == old.target {
                unchanged[id] = old
            } else {
                moving[id] = next
            }
        }
        guard let first = moving.values.first, moving.values.allSatisfy({ $0.batch == first.batch }),
              !first.batch || previewTransport.batchAvailable() else { return unchanged }
        previews.merge(moving) { _, new in new }
        savePreviews()
        // A lost reply is ambiguous. Callers verify the actual transform before
        // revealing a tile, and endPreview can recover either journaled target.
        _ = previewTransport.submit(moving, false)
        return unchanged.merging(moving) { _, new in new }
    }

    func previewMatches(_ id: UInt32, session: UUID, visible: Bool) -> Bool {
        guard let record = previews[id], record.session == session,
              owner(id) == record.owner, orderedIn(id) == visible else { return false }
        return transformMatches(id, record)
    }

    func movedPreviewMatches(_ id: UInt32, session: UUID) -> Bool {
        guard let record = previews[id], record.session == session, record.previousTarget != nil else { return false }
        return transformMatches(id, record)
    }

    private func transformMatches(_ id: UInt32, _ record: ParkedPreview) -> Bool {
        guard let geometry = previewTransport.geometry(id), geometry.base == record.base else { return false }
        return geometry.matches(record.target)
    }

    func showPreview(_ id: UInt32, session: UUID) -> Bool {
        guard let preview = previews[id],
              previewMatches(id, session: session, visible: preview.borrowedVisible),
              previewTransport.eligible(id, preview.target) else { return false }
        return preview.borrowedVisible || previewTransport.show(id)
    }

    func endPreviews(_ session: UUID) {
        for (id, preview) in previews where preview.session == session {
            // A pending workspace activation takes precedence over panel dismissal.
            if cleanupTasks[id] == nil { endPreview(id, session: session) }
        }
    }

    func hasPreviews(in session: UUID) -> Bool {
        previews.values.contains { $0.session == session }
    }

    func waitForPreviewRestoration(in session: UUID) async {
        let tasks = previews.compactMap { id, preview in
            preview.session == session ? cleanupTasks[id] : nil
        }
        for task in tasks {
            guard !Task.isCancelled else { return }
            await task.value
        }
    }

    @discardableResult
    func endPreview(_ id: UInt32, session: UUID, reveal: Bool = false) -> Bool {
        guard previews[id]?.session == session else { return true }
        cleanupTasks.removeValue(forKey: id)?.cancel()
        if resetPreview(id, session: session) { return true }
        cleanupTasks[id] = Task { @MainActor [weak self] in
            for delay in [30, 100, 300] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self else { return }
                guard previews[id]?.session == session else { break }
                if resetPreview(id, session: session) {
                    if reveal { restore(id) }
                    break
                }
            }
            self?.cleanupTasks[id] = nil
        }
        return false
    }

    private func resetPreview(_ id: UInt32, session: UUID) -> Bool {
        guard let preview = previews[id], preview.session == session else { return true }
        let current = owner(id)
        if preview.borrowedVisible {
            if current == preview.owner {
                guard available(), let geometry = previewTransport.geometry(id) else { return false }
                if !geometry.atBase {
                    // Never toggle a transform belonging to another animation.
                    guard preview.ownsTransform(geometry),
                          owner(id) == preview.owner,
                          previewTransport.submit([id: preview.restoring(to: geometry.base)], true),
                          previewTransport.geometry(id)?.atBase == true else { return false }
                }
            } else if current == nil, Self.processOwner(preview.owner.pid) == preview.owner {
                return false
            }
            previews[id] = nil
            savePreviews()
            return true
        }
        guard current == preview.owner, available() else { return false }
        // Queue the hide even after a lost reveal acknowledgement. The service
        // processes it after any earlier request for this window.
        guard order(id, false), orderedIn(id) == false,
              let geometry = previewTransport.geometry(id) else { return false }
        // An absolute batch may still be pending even when the read returns
        // the baseline. Queue its inverse in order. Never retry a legacy
        // toggle unless the preview transform is still present.
        let absolute = preview.batch && previewTransport.batchAvailable()
        if absolute || !geometry.atBase {
            guard absolute || !preview.batch,
                  geometry.atBase || preview.ownsTransform(geometry), owner(id) == preview.owner,
                  previewTransport.submit([id: preview.restoring(to: geometry.base)], true),
                  previewTransport.geometry(id)?.atBase == true else { return false }
        }
        previews[id] = nil
        savePreviews()
        return true
    }
}
