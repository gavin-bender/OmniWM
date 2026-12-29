// SPDX-License-Identifier: GPL-2.0-only
import AppKit
import Dispatch
import OmniWMSystemGestures
import Synchronization

/// Translates real AX windows. Session ownership lasts until workspace placement takes over.
@MainActor
final class LiveWorkspaceSlide {
    struct Member {
        let token: WindowToken
        let window: AXWindowRef
        let layout: CGRect
        let original: CGRect
        let parkOrigin: CGPoint
        let incoming: Bool
        var coveredBy: WindowToken?
    }

    struct HostedMember {
        let token: WindowToken
        let layout: CGRect
        let original: CGRect
        let wasVisible: Bool
        let incoming: Bool
    }

    private weak var hostedManager: ShellAppWindowManager?
    private var hostedMembers: [HostedMember]

    weak var railManager: TabRailManager?
    var outgoingRails: [TabRailInfo] = []
    var incomingRails: [TabRailInfo] = []

    typealias PositionWriter = @MainActor (Member, CGRect, Bool) -> Bool
    struct PhysicalSample {
        let frame: CGRect
        var pid: pid_t? = nil
        var isOrderedIn: Bool? = nil
    }

    typealias PhysicalReader = @MainActor (Set<UInt32>) async -> [UInt32: PhysicalSample]

    /// Plan and submit the same integer WindowServer positions. A fractional Retina
    /// layout edge is not necessarily the edge of the real, unresized window.
    struct PhysicalPath {
        private let origin: CGPoint
        private let scale: CGVector

        init?(layout: CGRect, windowSize: CGSize, scale: CGVector, display: CGRect, otherDisplays: [CGRect],
              incoming: Bool, destinationOffset: CGVector, progressBounds: ClosedRange<Double>) {
            self.scale = scale
            var origin = layout.origin
            // Round inward on the stationary axis only for edge rounding errors.
            // Never pull a deliberately scrolled column back onto the display.
            func aligned(_ value: CGFloat, length: CGFloat, minEdge: CGFloat, maxEdge: CGFloat) -> CGFloat {
                let low = minEdge.rounded(.up)
                let high = (maxEdge - length).rounded(.down)
                guard low <= high else { return value }
                let inside = value.rounded().clamped(to: low...high)
                return abs(inside - value) <= FrameTolerance.frameWrite ? inside : value
            }
            if destinationOffset.dx == 0 {
                origin.x = aligned(origin.x, length: windowSize.width, minEdge: display.minX, maxEdge: display.maxX)
            }
            if destinationOffset.dy == 0 {
                origin.y = aligned(origin.y, length: windowSize.height, minEdge: display.minY, maxEdge: display.maxY)
            }
            self.origin = origin
            // Crossing another display can change the native Space, even during rubber-banding.
            func frame(at progress: CGFloat) -> CGRect {
                let factor = (incoming ? 1 : 0) - progress
                let offset = CGVector(dx: factor * destinationOffset.dx, dy: factor * destinationOffset.dy)
                return CGRect(origin: target(at: offset), size: windowSize)
            }
            let travel = frame(at: progressBounds.lowerBound).union(frame(at: progressBounds.upperBound))
            guard !otherDisplays.contains(where: { !travel.intersection($0).isEmpty }) else { return nil }
        }

        func target(at offset: CGVector) -> CGPoint {
            CGPoint(x: (origin.x + offset.dx * scale.dx).rounded(), y: (origin.y - offset.dy * scale.dy).rounded())
        }
    }

    struct PhysicalMoves {
        let available: () -> Bool
        let enqueue: (inout [OmniWMPhysicalSlideMove]) -> Void
        let submit: (inout [OmniWMPhysicalSlideMove]) -> Void

        init() {
            available = { omniwm_dock_slide_available() }
            enqueue = { moves in
                let count = moves.count
                omniwm_dock_slide_enqueue_windows(&moves, count)
            }
            submit = { moves in
                let count = moves.count
                omniwm_dock_slide_move_windows(&moves, count)
            }
        }

        init(available: @escaping () -> Bool, submit: @escaping (inout [OmniWMPhysicalSlideMove]) -> Void = { _ in }) {
            self.available = available
            enqueue = submit
            self.submit = submit
        }
    }

    @MainActor
    struct BatchTransforms {
        typealias Geometry = (base: CGRect, transform: CGAffineTransform)
        typealias GeometryReader = @MainActor (Set<UInt32>) async -> [UInt32: Geometry]

        let available: () -> Bool
        let enqueue: ([OmniWMDockTransform]) -> Bool
        let submit: ([OmniWMDockTransform]) -> Bool
        let geometry: (UInt32) -> Geometry?
        let readGeometry: GeometryReader?

        init(available: @escaping () -> Bool, enqueue: @escaping ([OmniWMDockTransform]) -> Bool,
             submit: @escaping ([OmniWMDockTransform]) -> Bool, geometry: @escaping (UInt32) -> Geometry?,
             readGeometry: GeometryReader? = nil) {
            self.available = available
            self.enqueue = enqueue
            self.submit = submit
            self.geometry = geometry
            self.readGeometry = readGeometry
        }

        static let dock = BatchTransforms(
            available: { omniwm_dock_batch_available() },
            enqueue: { omniwm_dock_batch_enqueue($0, $0.count) },
            submit: { omniwm_dock_batch_submit($0, $0.count) },
            geometry: { id in
                var base = CGRect.zero
                var matrix = CGAffineTransform.identity
                guard omniwm_dock_slide_geometry(id, &base, &matrix) else { return nil }
                return (base, matrix)
            },
            readGeometry: readDockGeometry
        )

        private static func readDockGeometry(_ ids: Set<UInt32>) async -> [UInt32: Geometry] {
            guard let connection = SkyLight.shared.windowInfoConnection() else { return [:] }
            let samples = try? await connection.perform { cid -> [UInt32: Geometry]? in
                var samples: [UInt32: Geometry] = [:]
                samples.reserveCapacity(ids.count)
                for id in ids {
                    var base = CGRect.zero
                    var matrix = CGAffineTransform.identity
                    if omniwm_dock_slide_geometry_on_connection(cid, id, &base, &matrix) {
                        samples[id] = (base, matrix)
                    }
                }
                return samples
            }
            return samples ?? [:]
        }
    }

    enum BatchCommitStatus: Equatable { case ready, waiting, failed }

    let members: [Member]
    let membersByWindowId: [Int: Member]
    private let viewport: CGRect
    private var dockSlide: DockWorkspaceSlide?
    private var restoring = false
    private(set) var pendingPhysicalRestores: [Member] = []
    private(set) var pendingBatchCancelHides: Set<WindowToken> = []
    var followsDisplayLink: Bool { dockSlide != nil }
    var isStaging: Bool { dockSlide?.isStaging == true }
    var usesBatchTransforms: Bool { dockSlide?.usesBatchTransforms == true }

    func ownsLayout(of token: WindowToken) -> Bool {
        !restoring && (membersByWindowId[token.windowId]?.token == token || hostedMembers.contains { $0.token == token })
    }

    init(
        members: [Member], viewport: CGRect, dockDisplay: CGRect? = nil,
        destinationOffset: CGVector? = nil, progressBounds: ClosedRange<Double> = 0...1,
        nativeParks: NativeParkedWindows? = nil,
        nativeOrderOwners: [UInt32: NativeParkedWindows.Owner] = [:], initialWindows: [UInt32: WindowServerInfo] = [:],
        hostedManager: ShellAppWindowManager? = nil, hostedMembers: [HostedMember] = [],
        physicalMoves: PhysicalMoves = .init(), batchTransforms: BatchTransforms? = nil,
        parksOutgoingDuringBatchSlide: Bool = false,
        displayFrames: [CGRect] = NSScreen.screens.map(\.frame),
        writeDockPosition: @escaping PositionWriter = { member, frame, verify in
            // AppKit can animate AX position writes for enhanced-UI apps. The
            // physical move from the parking strip must finish before the reveal.
            let pid = member.token.pid
            let enhancedUI = AppAXEnhancedUISession(AXUIElementCreateApplication(pid))
            _ = enhancedUI.acquire(pid: pid, tracing: false)
            defer { enhancedUI.endTemporaryWrite() }
            return AXWindowService.setFrame(member.window, frame: frame, components: .position, verify: verify).failureReason == nil
        },
        readPhysicalWindows: @escaping PhysicalReader = { ids in
            let windows = try? await SkyLight.shared.queryWindowInfoDeferred(windowIds: ids, includeOrderedIn: true)
            return windows?.mapValues { PhysicalSample(frame: $0.frame, pid: $0.pid, isOrderedIn: $0.isOrderedIn) } ?? [:]
        }
    ) {
        self.hostedManager = hostedManager
        self.hostedMembers = hostedMembers
        self.viewport = viewport
        if let dockDisplay {
            dockSlide = DockWorkspaceSlide(members: members, display: dockDisplay, viewport: viewport,
                                          destinationOffset: destinationOffset,
                                          progressBounds: progressBounds,
                                          nativeParks: nativeParks, nativeOrderOwners: nativeOrderOwners,
                                          initialWindows: initialWindows, physicalMoves: physicalMoves,
                                          batchTransforms: hostedMembers.isEmpty ? batchTransforms : nil,
                                          parksOutgoingDuringBatchSlide: parksOutgoingDuringBatchSlide,
                                          displayFrames: displayFrames,
                                          readWindows: readPhysicalWindows, writePosition: writeDockPosition)
        }
        let dock = dockSlide
        // A drag owns only windows it can actually move. Workspace placement handles
        // the remaining windows on commit and retains their original state on cancellation.
        self.members = members.filter { dock?.handles($0) == true }
        membersByWindowId = Dictionary(uniqueKeysWithValues: self.members.map { ($0.window.windowId, $0) })
    }

    // The one-point parking strip never enters the viewport during a vertical
    // swipe. Translating it can flash a parked window on a corner display.
    static func participatesInVerticalSlide(_ layout: CGRect, viewport: CGRect) -> Bool {
        layout.intersection(viewport).width > FrameTolerance.frameWrite
    }

    static func stagingOrigin(
        for base: CGRect, targetX: CGFloat, incomingDY: CGFloat, screens: [CGRect]
    ) -> CGPoint? {
        guard incomingDY != 0, !screens.isEmpty,
              screens.allSatisfy({ $0.intersection(base).width <= FrameTolerance.frameWrite }),
              abs(base.minX - targetX) > FrameTolerance.frameWrite else { return nil }
        let desktop = screens.reduce(CGRect.null) { $0.union($1) }
        let y = incomingDY > 0 ? desktop.minY - base.height - 1 : desktop.maxY + 1
        return CGPoint(x: base.minX, y: y)
    }

    func presentedFrame(for entry: WindowState) -> CGRect? {
        let frame: CGRect
        if let hosted = entry.target.hostedMetadata {
            let owner = hosted.role.parent ?? entry.token
            guard hostedMembers.contains(where: { $0.token == owner }) else { return nil }
            guard let window = hostedManager?.windows[entry.token], window.isVisible else { return .null }
            frame = window.frame
        } else if let member = membersByWindowId[entry.windowId], member.token == entry.token {
            guard let translated = dockSlide?.presentedFrame(for: UInt32(member.window.windowId)) else { return nil }
            frame = translated
        } else {
            return nil
        }
        return frame.intersection(viewport).isEmpty ? .null : frame
    }

    func update(source: CGVector, destination: CGVector) -> Bool {
        railManager?.presentSwipeRails(outgoingRails, offset: source, viewport: viewport)
        railManager?.presentSwipeRails(incomingRails, offset: destination, viewport: viewport)
        if let manager = hostedManager {
            for member in hostedMembers {
                let offset = member.incoming ? destination : source
                let origin = member.layout.offsetBy(dx: offset.dx, dy: offset.dy).origin
                let frame = CGRect(origin: origin, size: member.original.size)
                let visible = viewport.intersects(frame)
                guard let window = manager.windows[member.token] else { return false }
                if visible, window.frame != frame {
                    manager.setFrame(frame, for: member.token, components: .position)
                }
                if window.isVisible != visible {
                    manager.setHidden(!visible, for: member.token)
                }
            }
        }
        return dockSlide?.update(source: source, destination: destination) ?? true
    }

    func finishHostedWindows(committed: Bool) {
        guard let manager = hostedManager else { return }
        for member in hostedMembers {
            let visible = committed ? member.incoming : member.wasVisible
            if !visible { manager.setHidden(true, for: member.token) }
            manager.setFrame(committed ? member.layout : member.original, for: member.token)
            if visible { manager.setHidden(false, for: member.token) }
        }
        hostedMembers.removeAll()
    }

    var translatedMembers: [Member] {
        guard let dockSlide else { return [] }
        return members.filter { dockSlide.owns(UInt32($0.window.windowId)) }
    }

    func prepareBatchCommit() -> BatchCommitStatus {
        dockSlide?.prepareBatchCommit() ?? .ready
    }

    func beginLanding() -> Task<Void, Never>? {
        dockSlide?.beginLanding(members)
    }

    func isHoldingOffscreen(_ token: WindowToken) -> Bool {
        dockSlide?.heldOffscreen.contains(token) == true
    }

    func windowFrameChanged(_ id: UInt32) {
        guard !restoring else { return }
        dockSlide?.windowFrameChanged(id)
    }

    func windowOrderedIn(_ token: WindowToken) {
        guard !restoring else { return }
        dockSlide?.windowOrderedIn(token)
    }


    func ownsTranslation(for id: Int) -> Bool {
        dockSlide?.owns(UInt32(id)) == true
    }

    func restore(keepingIncomingPlacement: Bool, retryPark: (Member) -> Void) -> [Member] {
        restoring = true
        finishHostedWindows(committed: keepingIncomingPlacement)
        var unparked: [Member] = []
        let unresolved = dockSlide?.restore(keepingIncomingPlacement: keepingIncomingPlacement, unparked: &unparked,
                                            verifyLater: &pendingPhysicalRestores, hideLater: &pendingBatchCancelHides) ?? []
        for member in unparked { retryPark(member) }
        dockSlide = nil
        return members.filter { unresolved.contains(UInt32($0.window.windowId)) }
    }
}

extension WorkspaceSwipePresentation {
    func beginLiveSlide(_ flight: Flight, tracksGesture: Bool = true) -> Bool {
        guard let controller, let refreshController, flights[flight.preparation.monitor.id] == nil, participantsAreCurrent(flight) else { return false }

        let monitor = flight.preparation.monitor
        let hideSide = refreshController.preferredHideSide(for: monitor)
        var members: [LiveWorkspaceSlide.Member] = []
        var hosted: [LiveWorkspaceSlide.HostedMember] = []
        func participants(_ workspace: Workspace) -> [WorkspaceSwipePreview.Item] {
            guard flight.axis == .vertical else { return workspace.items }
            return workspace.items.filter {
                LiveWorkspaceSlide.participatesInVerticalSlide($0.frame, viewport: flight.preparation.frame)
            }
        }
        let outgoing = participants(flight.preparation.source)
        let incoming = participants(flight.destination)
        let ids = (outgoing + incoming).map { UInt32($0.token.windowId) }
        auditRetiredSlides(onlyPending: true)
        let nativeParks = controller.axManager.nativeParks
        nativeParks.activateIfAvailable()
        let inventory = SkyLight.shared.queryWindowInfo(windowIds: Set(ids), includeOrderedIn: true) ?? [:]
        let placementMonitors = controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init)
        let batchOptedIn = Bundle.main.bundleIdentifier == "com.barut.OmniWM.dev"
            && UserDefaults.standard.bool(forKey: "ExperimentalBatchWorkspaceSwipes")
        let useBatch = batchOptedIn && flight.canUseBatchTransforms
        var missingBatchMember = false
        func skipBatchMember(_ reason: String, _ id: UInt32, incoming: Bool) {
            guard useBatch else { return }
            missingBatchMember = true
            TrackpadScrollTrace.record(.workspaceBatchFallback(reason: reason, windowId: id, incoming: incoming))
        }
        for (workspace, items, isIncoming) in [(flight.preparation.source, outgoing, false), (flight.destination, incoming, true)] {
            for item in items {
                guard let entry = controller.workspaceManager.entry(for: item.handle) else { return false }
                if let metadata = entry.target.hostedMetadata {
                    // AppKit moves attached windows with their parent.
                    guard metadata.role.parent == nil else { continue }
                    guard let window = controller.shellAppWindowManager.windows[item.token] else { return false }
                    hosted.append(.init(token: item.token, layout: item.frame, original: window.frame,
                                        wasVisible: window.isVisible, incoming: isIncoming))
                    continue
                }
                guard let window = entry.axRef else { return false }
                let original: CGRect
                let id = UInt32(window.windowId)
                let batch = inventory[id].map(\.frame).flatMap { $0.isEmpty ? nil : $0 }
                guard let base = batch ?? SkyLight.shared.currentWindowBounds(id), !base.isEmpty else {
                    skipBatchMember("bounds-unavailable", id, incoming: isIncoming)
                    continue
                }
                if let pending = pendingPhysicalRestores[item.token], pending.workspace == workspace.id,
                   pending.member.incoming == isIncoming, pending.member.window == window {
                    original = pending.member.original
                } else {
                    original = ScreenCoordinateSpace.toAppKit(rect: base)
                }
                guard let parkOrigin = refreshController.liveFrameHideOrigin(
                    for: original, monitor: monitor, side: hideSide, reason: .workspaceInactive, hiddenPlacementMonitors: placementMonitors
                ) else {
                    skipBatchMember("no-parking-position", id, incoming: isIncoming)
                    continue
                }
                members.append(.init(token: item.token, window: window, layout: item.frame, original: original,
                                     parkOrigin: parkOrigin, incoming: isIncoming))
            }
        }
        members.removeAll { member in
            guard pendingSlideResets[member.token] != nil else { return false }
            skipBatchMember("previous-transform-reset-pending", UInt32(member.window.windowId), incoming: member.incoming)
            return true
        }
        var nativeOrderOwners: [UInt32: NativeParkedWindows.Owner] = [:]
        for member in members {
            let id = UInt32(member.window.windowId)
            if let info = inventory[id], info.pid == member.token.pid, let owner = nativeParks.slideOwner(info) {
                nativeOrderOwners[id] = owner
            }
        }
        let destinationFocus = flight.focusedWindow?.id ?? controller.workspaceManager.resolveWorkspaceFocusToken(in: flight.destination.id)
        for focus in [controller.workspaceManager.nativeManagedFocusToken, destinationFocus].compactMap({ $0 }) {
            guard let front = members.first(where: { $0.token == focus }),
                  let level = inventory[UInt32(focus.windowId)]?.level else { continue }
            for index in members.indices {
                let member = members[index]
                guard member.incoming == front.incoming, member.token != focus,
                      inventory[UInt32(member.token.windowId)]?.level == level,
                      front.layout.contains(member.layout) else { continue }
                members[index].coveredBy = focus
            }
        }
        if batchOptedIn && !useBatch {
            let reason = if flight.directTouch { "direct-touch" } else if flight.axis != .vertical { "nonvertical-slide" }
                else { "queued-swipe" }
            TrackpadScrollTrace.record(.workspaceBatchFallback(reason: reason))
        }
        if useBatch && !hosted.isEmpty {
            TrackpadScrollTrace.record(.workspaceBatchFallback(reason: "hosted-window"))
        }
        let slide = LiveWorkspaceSlide(
            members: members, viewport: flight.preparation.frame, dockDisplay: monitor.frame,
            destinationOffset: flight.offset(destination: true),
            progressBounds: flight.isKeyboard ? 0...1 : WorkspaceSwipeMotion.progressBounds,
            nativeParks: nativeParks, nativeOrderOwners: nativeOrderOwners,
            initialWindows: inventory,
            hostedManager: controller.shellAppWindowManager, hostedMembers: hosted,
            batchTransforms: useBatch && !missingBatchMember ? .dock : nil,
            parksOutgoingDuringBatchSlide: flight.isKeyboard
        )
        if TrackpadScrollTrace.shared.isActive {
            for workspace in [flight.preparation.source, flight.destination] {
                for item in workspace.items where controller.workspaceManager.entry(for: item.handle)?.axRef != nil {
                    let included = slide.membersByWindowId[item.token.windowId] != nil
                    TrackpadScrollTrace.record(.workspaceMove(windowId: UInt32(item.token.windowId),
                        action: included ? "included" : "skipped", origin: ScreenCoordinateSpace.toWindowServer(rect: item.frame).origin))
                }
            }
        }
        // With no renderable window the contact still owns the commit/cancel decision.
        guard ids.isEmpty || !slide.members.isEmpty || !hosted.isEmpty else { return false }
        for member in slide.members {
            retiredSlideWindows[member.token] = nil
            pendingPhysicalRestores[member.token] = nil
        }
        flight.liveSlide = slide
        slide.railManager = controller.tabRailManager
        slide.outgoingRails = outgoing.compactMap(\.tabRail)
        slide.incomingRails = incoming.compactMap(\.tabRail)
        install(flight, after: nil, tracksGesture: tracksGesture)
        let entries = slide.members.map { (pid: $0.token.pid, windowId: $0.token.windowId) }
        controller.axManager.cancelPendingFrameJobs(entries, reason: "workspace-slide")
        let parking = entries.filter { controller.axManager.pendingParkWindowIds.contains($0.windowId) }
        controller.axManager.cancelParkFrameJobs(parking, reason: "workspace-slide")
        guard isCurrent(flight) else { return false }
        if (flight.runsWithoutFingers || slide.followsDisplayLink || flight.motion.target != nil),
           !activateDisplayLink(for: flight) {
            cancel(flight, reason: "display-link-unavailable")
            return false
        }
        // A parked window with its own drawing offset can still overlap the desktop.
        // Position the first slide frame before making its surface visible.
        let start = mediaTimeProvider()
        if slide.followsDisplayLink { flight.beginLiveTracking(at: start) }
        present(flight, at: start)
        guard isCurrent(flight) else { return false }
        let waitingForPlacement = flight.liveSlide?.isStaging == true
        if !waitingForPlacement { revealIncomingWindows(for: flight) }
        if flight.runsWithoutFingers {
            if !waitingForPlacement { focusIncomingWindow(for: flight) }
            flight.motion.animateToDestination(
                startTime: mediaTimeProvider(), motion: flight.destinationMotion(controller.motionPolicy.snapshot()),
                waitingForPlacement: waitingForPlacement
            )
            flight.phase = .settling
        }
        return isCurrent(flight)
    }

    func revealIncomingWindows(for flight: Flight) {
        guard let controller, let slide = flight.liveSlide else { return }
        for member in slide.members where member.incoming && !slide.isHoldingOffscreen(member.token) {
            controller.axManager.nativeParks.reveal(member.token)
        }
    }

    func retrySlideResets() {
        for (token, window) in pendingSlideResets where !pendingBatchCancelHides.contains(token) {
            guard let controller, let entry = controller.workspaceManager.entry(for: token), entry.axRef == window else {
                pendingSlideResets[token] = nil
                continue
            }
            if omniwm_dock_slide_restore_translation(UInt32(window.windowId)) {
                pendingSlideResets[token] = nil
                releaseRetiredSlidePark(for: entry, controller: controller)
            }
        }
    }

    private func releaseRetiredSlidePark(for entry: WindowState, controller: WMController) {
        let manager = controller.workspaceManager
        guard manager.hiddenState(for: entry.token) == nil, !manager.isWindowSuppressedByMacOS(entry.token),
              let monitor = manager.monitor(for: entry.workspaceId),
              manager.activeWorkspaceOrFirst(on: monitor.id)?.id == entry.workspaceId else { return }
        controller.axManager.nativeParks.reveal(entry.token)
    }

    @discardableResult
    func finishLiveSlide(_ slide: LiveWorkspaceSlide, keepingIncomingPlacement: Bool = false) -> Bool {
        let translated = slide.translatedMembers
        // A cancelled drag returns incoming windows to the parking strip.
        // Order them out before moving them across the desktop.
        if !keepingIncomingPlacement, !slide.usesBatchTransforms, let controller {
            for member in slide.members where member.incoming && controller.workspaceManager.hiddenState(for: member.token) != nil {
                controller.axManager.nativeParks.hide(member.token)
            }
        }
        let unresolved = slide.restore(keepingIncomingPlacement: keepingIncomingPlacement) { member in
            guard let controller, let refreshController,
                  let entry = controller.workspaceManager.entry(for: member.token), let window = entry.axRef,
                  sameAXWindowIdentity(window, member.window), let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
                  controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id != entry.workspaceId
            else { return }
            controller.axManager.markParkPending(for: entry.windowId, pid: entry.pid)
            refreshController.hideWindow(entry, monitor: monitor, side: refreshController.preferredHideSide(for: monitor),
                                         reason: .workspaceInactive)
        }
        for member in slide.pendingPhysicalRestores {
            if let workspace = controller?.workspaceManager.workspace(for: member.token) {
                pendingPhysicalRestores[member.token] = (member, workspace)
            }
        }
        guard !translated.isEmpty || !unresolved.isEmpty || !slide.pendingPhysicalRestores.isEmpty else { return true }
        pendingBatchCancelHides.formUnion(slide.pendingBatchCancelHides)
        for member in translated { retiredSlideWindows[member.token] = member.window }
        for member in unresolved {
            retiredSlideWindows[member.token] = member.window
            pendingSlideResets[member.token] = member.window
        }
        scheduleSlideAudit()
        return unresolved.isEmpty
    }

    func scheduleSlideAudit() {
        guard !retiredSlideWindows.isEmpty || !pendingPhysicalRestores.isEmpty else { return }
        slideAuditTask?.cancel()
        slideAuditTask = Task { [weak self] in
            // Start the quiet interval at the last placement, not the last compositor
            // gesture. An app can update its drawing position after several later switches.
            for delay in [80, 200, 650] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                self?.verifyPhysicalRestores()
                self?.auditRetiredSlides()
            }
        }
    }

    private func verifyPhysicalRestores() {
        guard !pendingPhysicalRestores.isEmpty, let controller, let refreshController else { return }
        let checks = pendingPhysicalRestores
        pendingPhysicalRestores.removeAll()
        let frames = SkyLight.shared.getWindowBounds(checks.keys.map { UInt32($0.windowId) })
        var relayout: Set<WorkspaceDescriptor.ID> = []
        for (token, check) in checks {
            guard let entry = controller.workspaceManager.entry(for: token),
                  entry.axRef == check.member.window, entry.workspaceId == check.workspace,
                  let monitor = controller.workspaceManager.monitor(for: check.workspace),
                  let active = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id,
                  (active != check.workspace) == check.member.incoming else { continue }
            let target = ScreenCoordinateSpace.toWindowServer(rect: check.member.original)
            if let frame = frames[UInt32(token.windowId)], !frame.isEmpty,
               abs(frame.minX - target.minX) <= FrameTolerance.frameWrite,
               abs(frame.minY - target.minY) <= FrameTolerance.frameWrite { continue }
            // Placement owns the window again. Repair against the current workspace layout.
            if check.member.incoming {
                controller.axManager.markParkPending(for: token.windowId, pid: token.pid)
                refreshController.hideWindow(entry, monitor: monitor, side: refreshController.preferredHideSide(for: monitor),
                                             reason: .workspaceInactive)
            } else {
                controller.axManager.forceApplyNextFrame(for: token.windowId)
                relayout.insert(check.workspace)
            }
        }
        if !relayout.isEmpty { refreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: relayout) }
    }

    func auditRetiredSlides(onlyPending: Bool = false) {
        guard let controller else { return }
        for (token, window) in retiredSlideWindows {
            if onlyPending, pendingSlideResets[token] == nil, !pendingBatchCancelHides.contains(token) { continue }
            guard let entry = controller.workspaceManager.entry(for: token), entry.axRef == window else {
                retiredSlideWindows[token] = nil
                pendingSlideResets[token] = nil
                pendingBatchCancelHides.remove(token)
                continue
            }
            let delayedHide = pendingBatchCancelHides.contains(token)
            if delayedHide, !controller.axManager.nativeParks.confirmSlideHide(token) { continue }

            let id = UInt32(window.windowId)
            let batch = LiveWorkspaceSlide.BatchTransforms.dock
            guard let (base, matrix) = batch.geometry(id) else { continue }
            guard matrix.a == 1, matrix.b == 0, matrix.c == 0, matrix.d == 1 else {
                // A different effect has acquired the transform, not the native park.
                if pendingSlideResets.removeValue(forKey: token) != nil {
                    releaseRetiredSlidePark(for: entry, controller: controller)
                }
                retiredSlideWindows[token] = nil
                pendingBatchCancelHides.remove(token)
                continue
            }
            if delayedHide {
                if !omniwm_dock_slide_at_position(matrix, base.origin) {
                    _ = batch.submit([.init(window: id, x: Float(base.minX), y: Float(base.minY), scale: 1)])
                    guard let (actual, drawing) = batch.geometry(id),
                          omniwm_dock_slide_at_position(drawing, actual.origin) else { continue }
                }
                pendingBatchCancelHides.remove(token)
                pendingSlideResets[token] = nil
                // The workspace may have changed while the hide was publishing.
                // Let current layout repair the physical frame, not the old swipe.
                repairBatchCancelPlacement(for: entry, controller: controller)
            } else if !omniwm_dock_slide_at_position(matrix, base.origin) {
                pendingSlideResets[token] = window
            }
        }
        retrySlideResets()
    }

    private func repairBatchCancelPlacement(for entry: WindowState, controller: WMController) {
        guard let refreshController, let monitor = controller.workspaceManager.monitor(for: entry.workspaceId),
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token) else { return }
        if controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == entry.workspaceId {
            controller.axManager.forceApplyNextFrame(for: entry.windowId)
            refreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [entry.workspaceId])
        } else {
            controller.axManager.markParkPending(for: entry.windowId, pid: entry.pid)
            refreshController.hideWindow(entry, monitor: monitor, side: refreshController.preferredHideSide(for: monitor),
                                         reason: .workspaceInactive)
        }
    }

    func handleLiveFrameChange(_ id: UInt32) -> Bool {
        for flight in flights.values where !flight.committing {
            guard let slide = flight.liveSlide, slide.membersByWindowId[Int(id)] != nil else { continue }
            slide.windowFrameChanged(id)
            return true
        }
        return false
    }
}

/// Owns only translations installed by this flight. A foreign scaling effect (such as
/// picture-in-picture) keeps its own drawing transform.
@MainActor
private final class DockWorkspaceSlide {
    private var members: [LiveWorkspaceSlide.Member] = []
    private var bases: [UInt32: CGRect] = [:]
    private var positions: [UInt32: CGPoint] = [:]
    private var ownedWindows: Set<UInt32> = []
    private var landing: DockSlideLanding?

    private let display: CGRect
    private let viewport: CGRect
    private weak var nativeParks: NativeParkedWindows?
    private let nativeOrderOwners: [UInt32: NativeParkedWindows.Owner]
    private var pendingOrders: [UInt32: PendingOrder] = [:]
    private(set) var heldOffscreen: Set<WindowToken> = []
    private var physicalPaths: [UInt32: LiveWorkspaceSlide.PhysicalPath] = [:]
    private var physicallyMoved: Set<UInt32> = []
    private var physicalMoveAttempts: Set<UInt32> = []
    // A submitted position may become visible several display ticks later.
    // Keep only the positions requested since this window was last parked.
    private var revealOrigins: [UInt32: [CGPoint]] = [:]
    private var retryMoves: Set<UInt32> = []
    private var retriedStationaryMoves: Set<UInt32> = []
    private var correctedOrigins: [UInt32: CGPoint] = [:]
    private var parkGenerations: [UInt32: UInt64] = [:]
    private var observations: [UInt32: PhysicalObservation] = [:]
    private var pendingPhysicalChecks: Set<UInt32> = []
    private var readback: Task<Void, Never>?
    private let titleBarEdge: CGFloat

    private struct PhysicalObservation {
        let frame: CGRect
        let requestedOrigin: CGPoint?
        let confirmsReveal: Bool
    }

    private struct PendingOrder: Equatable {
        let token: WindowToken
        let visible: Bool
        let submittedAt: ContinuousClock.Instant
    }
    private var awaitingFirstPhysicalFrame = false
    private var needsStaging = true
    private var pendingStages: [UInt32: (targetX: CGFloat, deadline: ContinuousClock.Instant)] = [:]
    private var batch: LiveWorkspaceSlide.BatchTransforms?
    private var batchGeometryTask: Task<Void, Never>?
    private var batchGeometrySamples: [UInt32: LiveWorkspaceSlide.BatchTransforms.Geometry] = [:]
    private var batchGeometryRequests: Set<UInt32> = []
    private var pendingBatchStageMoves: [OmniWMPhysicalSlideMove] = []
    private var batchStages: [UInt32: CGPoint] = [:]
    private var batchStageDeadline: ContinuousClock.Instant?
    private var batchFrameDeadline: ContinuousClock.Instant?
    private var batchRevealDeadline: ContinuousClock.Instant?
    private let parksOutgoingDuringBatchSlide: Bool
    private var batchCommitDeadline: ContinuousClock.Instant?
    private var batchCommitTargets: [UInt32: CGPoint]?
    var isStaging: Bool { !pendingStages.isEmpty || awaitingFirstPhysicalFrame || !batchStages.isEmpty }
    var usesBatchTransforms: Bool { batch != nil }

    private let transport: LiveWorkspaceSlide.PhysicalMoves
    private let readWindows: LiveWorkspaceSlide.PhysicalReader
    private let writePosition: LiveWorkspaceSlide.PositionWriter

    init?(members: [LiveWorkspaceSlide.Member], display: CGRect, viewport: CGRect, destinationOffset: CGVector?,
          progressBounds: ClosedRange<Double>, nativeParks: NativeParkedWindows?,
          nativeOrderOwners: [UInt32: NativeParkedWindows.Owner], initialWindows: [UInt32: WindowServerInfo],
          physicalMoves: LiveWorkspaceSlide.PhysicalMoves, batchTransforms: LiveWorkspaceSlide.BatchTransforms?,
          parksOutgoingDuringBatchSlide: Bool,
          displayFrames: [CGRect],
          readWindows: @escaping LiveWorkspaceSlide.PhysicalReader, writePosition: @escaping LiveWorkspaceSlide.PositionWriter) {
        transport = physicalMoves
        self.parksOutgoingDuringBatchSlide = parksOutgoingDuringBatchSlide
        self.nativeParks = nativeParks
        self.nativeOrderOwners = nativeOrderOwners
        self.readWindows = readWindows
        self.writePosition = writePosition
        self.display = ScreenCoordinateSpace.toWindowServer(rect: display)
        self.viewport = ScreenCoordinateSpace.toWindowServer(rect: viewport)
        let visible = NSScreen.screens.first { $0.frame == display }?.visibleFrame ?? viewport
        titleBarEdge = ScreenCoordinateSpace.toWindowServer(rect: visible).minY
        func reportBatchFallback(_ reason: String, member: LiveWorkspaceSlide.Member? = nil) {
            guard batchTransforms != nil else { return }
            TrackpadScrollTrace.record(.workspaceBatchFallback(
                reason: reason, windowId: member.map { UInt32($0.window.windowId) }, incoming: member?.incoming
            ))
        }
        guard !members.isEmpty else {
            reportBatchFallback("no-external-windows")
            return nil
        }
        guard transport.available() else {
            reportBatchFallback("dock-unavailable")
            return nil
        }
        let otherDisplays = displayFrames.filter { $0 != display }.map { ScreenCoordinateSpace.toWindowServer(rect: $0) }
        let scale = CGVector(dx: self.display.width / display.width, dy: self.display.height / display.height)
        var deferredIncoming: [UInt32] = []
        for member in members {
            let id = UInt32(member.window.windowId)
            let known = initialWindows[id].flatMap { $0.pid == member.token.pid ? $0 : nil }
            var base = known?.frame ?? .zero
            var matrix = CGAffineTransform.identity
            // The batch path needs a verified base that will stay fixed across drawing updates.
            if let batchTransforms, let (observed, drawing) = batchTransforms.geometry(id) {
                base = observed
                matrix = drawing
            } else if base.isEmpty || !omniwm_dock_slide_transform(id, &matrix) || !omniwm_dock_slide_at_position(matrix, base.origin) {
                // Reuse the preparation inventory when the drawing origin agrees with it.
                guard omniwm_dock_slide_geometry(id, &base, &matrix) else {
                    reportBatchFallback("geometry-unavailable", member: member)
                    continue
                }
            }
            guard base.width >= 1, base.height >= 1 else {
                reportBatchFallback("empty-physical-frame", member: member)
                continue
            }
            guard omniwm_dock_slide_at_position(matrix, base.origin) else {
                if batchTransforms != nil, member.incoming, known?.isOrderedIn == false,
                   nativeOrderOwners[id]?.pid == member.token.pid, nativeParks?.owns(member.token) == true {
                    // Do not take over an app's existing transform. A confirmed
                    // native park can remain in place until ordinary placement.
                    deferredIncoming.append(id)
                } else {
                    reportBatchFallback("drawing-not-at-base", member: member)
                }
                continue
            }
            if let destinationOffset {
                physicalPaths[id] = .init(
                    layout: ScreenCoordinateSpace.toWindowServer(rect: member.layout), windowSize: base.size,
                    scale: scale, display: self.display, otherDisplays: otherDisplays, incoming: member.incoming,
                    destinationOffset: destinationOffset, progressBounds: progressBounds
                )
            }
            // Only the scale-toggle protocol reconstructs height from an aspect ratio.
            // WINDOW_MOVE sends an absolute origin and works for arbitrary window sizes.
            let canTranslate = base.width.rounded() == base.width && base.height.rounded() == base.height &&
                (base.width / (base.width / base.height)).rounded(.towardZero) == base.height
            guard physicalPaths[id] != nil || (canTranslate && (destinationOffset?.dx ?? 0) == 0) else {
                reportBatchFallback("no-safe-path", member: member)
                continue
            }
            self.members.append(member)
            bases[id] = base
            if member.incoming, physicalPaths[id] != nil, nativeParks?.owns(member.token) == true,
               (known?.isOrderedIn ?? SkyLight.shared.isWindowOrderedIn(id)) == false {
                heldOffscreen.insert(member.token)
                revealOrigins[id] = []
            }
        }
        guard !self.members.isEmpty else {
            if deferredIncoming.count == members.count { reportBatchFallback("all-windows-deferred") }
            return nil
        }
        guard let batchTransforms else { return }
        guard self.members.count <= Int(OmniWMDockBatchWindowLimit) else { reportBatchFallback("too-many-windows"); return }
        guard self.members.count + deferredIncoming.count == members.count else { return }
        var rejected = false
        for member in self.members {
            let id = UInt32(member.window.windowId)
            let reason: String?
            // Batched drawing offsets also need a path clear of neighboring displays.
            if physicalPaths[id] == nil {
                reason = "no-safe-path"
            } else if let info = initialWindows[id], info.pid == member.token.pid {
                if info.level != 0 || info.hasTransientSurfaceEvidence { reason = "nonstandard-window" }
                else if nativeOrderOwners[id]?.pid != member.token.pid { reason = "order-owner-unverified" }
                else if member.incoming && !heldOffscreen.contains(member.token) { reason = "incoming-not-parked" }
                else if !member.incoming && info.isOrderedIn != true { reason = "outgoing-not-ordered-in" }
                else { reason = nil }
            } else {
                reason = "window-identity-unverified"
            }
            if let reason {
                reportBatchFallback(reason, member: member)
                rejected = true
            }
        }
        guard !rejected else { return }
        guard batchTransforms.available() else { reportBatchFallback("batch-capability-unavailable"); return }
        batch = batchTransforms
        for id in deferredIncoming { TrackpadScrollTrace.record(.workspaceBatchDeferred(windowId: id)) }
    }

    func handles(_ member: LiveWorkspaceSlide.Member) -> Bool {
        bases[UInt32(member.window.windowId)] != nil
    }

    private func requestPhysicalReadback(_ positions: Set<UInt32>, followUpIfBusy: Bool = false) {
        if readback != nil {
            // Display ticks can ask again on the next frame. Preserve notifications
            // because a snap may have happened after the in-flight sample.
            if followUpIfBusy { pendingPhysicalChecks.formUnion(positions) }
            return
        }
        let positionChecks = positions.union(pendingPhysicalChecks)
        let ids = positionChecks.union(pendingOrders.keys)
        guard !ids.isEmpty else { return }
        pendingPhysicalChecks.removeAll(keepingCapacity: true)
        let requests = ids.map { id in
            (id: id, generation: parkGenerations[id, default: 0], target: bases[id]?.origin,
             origins: revealOrigins[id] ?? [], order: pendingOrders[id])
        }
        readback = Task { [weak self, readWindows] in
            guard !Task.isCancelled else { return }
            let trace = TrackpadScrollTrace.workspaceReadbacks
            let startedNs = trace.isActive ? DispatchTime.now().uptimeNanoseconds : nil
            let windows = await readWindows(ids)
            guard !Task.isCancelled, let self else { return }
            readback = nil
            if let startedNs, trace.isActive {
                let completedNs = DispatchTime.now().uptimeNanoseconds
                let current = requests.filter { parkGenerations[$0.id, default: 0] == $0.generation }
                let notable = current.contains { request in
                    if request.order != nil { return true }
                    guard let target = request.target else { return false }
                    guard let frame = windows[request.id]?.frame, !frame.isEmpty else { return true }
                    return abs(target.x - frame.minX) > FrameTolerance.frameWrite ||
                        abs(target.y - frame.minY) > FrameTolerance.frameWrite
                }
                if notable {
                    // Keep the other windows from the same query for comparison.
                    // These timestamps bracket a read; they aren't compositor presentation times.
                    for request in current {
                        trace.record(.init(
                            startedNs: startedNs, completedNs: completedNs, windowId: request.id,
                            requested: request.target, latest: bases[request.id]?.origin,
                            observed: windows[request.id]?.frame, requestedOrderIn: request.order?.visible,
                            observedOrderIn: windows[request.id]?.isOrderedIn
                        ))
                    }
                }
            }
            var corrections: [OmniWMPhysicalSlideMove] = []
            for request in requests {
                guard parkGenerations[request.id, default: 0] == request.generation,
                      let window = windows[request.id] else { continue }
                if let order = request.order {
                    observeSlideOrder(order, of: request.id, sample: window)
                }
                // A staged batch window can resize at its physical origin while
                // drawn elsewhere. That is not a snap in an animated physical move.
                let frame = window.frame
                guard !usesBatchTransforms, positionChecks.contains(request.id), !frame.isEmpty else { continue }
                // Don't let an older read confirm a move submitted after that read began.
                let confirmsReveal = request.origins.contains {
                    abs($0.x - frame.minX) <= FrameTolerance.frameWrite &&
                        abs($0.y - frame.minY) <= FrameTolerance.frameWrite
                }
                if confirmsReveal, let owner = nativeOrderOwners[request.id], window.pid == owner.pid,
                   pendingOrders[request.id]?.visible != true, !retryMoves.contains(request.id),
                   let latest = bases[request.id], hasVisibleArea(frame), hasVisibleArea(latest) {
                    // The move was already queued. Don't spend another display interval
                    // with the incoming window invisible after WindowServer confirms it.
                    let token = WindowToken(pid: owner.pid, windowId: Int(request.id))
                    if heldOffscreen.contains(token) { _ = enqueueSlideOrder(token, visible: true) }
                }
                observations[request.id] = PhysicalObservation(
                    frame: frame, requestedOrigin: request.target, confirmsReveal: confirmsReveal
                )
                if let target = request.target, bases[request.id]?.origin == target,
                   physicalMoveAttempts.contains(request.id), !retryMoves.contains(request.id),
                   correctedOrigins[request.id] != target, isTitleBarClamp(frame, of: target)
                {
                    correctedOrigins[request.id] = target
                    corrections.append(.init(window: request.id, target: target, accepted: false))
                }
            }
            if !corrections.isEmpty {
                transport.enqueue(&corrections)
                for move in corrections {
                    if !move.accepted { retryMoves.insert(move.window) }
                    if TrackpadScrollTrace.shared.isActive {
                        TrackpadScrollTrace.record(.workspaceMove(windowId: move.window, action: "correct-clamp", origin: move.target))
                    }
                }
            }
            // A frame-change notification can arrive after the current sample was taken.
            // Check it against the latest target instead of dropping it behind that read.
            if !pendingPhysicalChecks.isEmpty { requestPhysicalReadback([]) }
        }
    }

    private func stopPhysicalReadback() {
        readback?.cancel()
        readback = nil
        pendingPhysicalChecks.removeAll()
        observations.removeAll()
        pendingOrders.removeAll()
    }

    func windowOrderedIn(_ token: WindowToken) {
        // Apps may order themselves back in after clamping a parked title bar.
        // Never fight an intentional reveal, including one still awaiting readback.
        guard heldOffscreen.contains(token), let id = UInt32(exactly: token.windowId),
              revealOrigins[id]?.isEmpty == true, pendingOrders[id] == nil,
              nativeParks?.owns(token) == true else { return }
        _ = enqueueSlideOrder(token, visible: false)
    }

    private func enqueueSlideOrder(_ token: WindowToken, visible: Bool) -> Bool {
        let id = UInt32(token.windowId)
        guard let owner = nativeOrderOwners[id],
              nativeParks?.enqueueSlideOrder(id, owner: owner, visible: visible) == true else { return false }
        pendingOrders[id] = PendingOrder(token: token, visible: visible, submittedAt: .now)
        if TrackpadScrollTrace.shared.isActive, let base = bases[id] {
            TrackpadScrollTrace.record(.workspaceMove(windowId: id,
                action: visible ? "order-in-submitted" : "order-out-submitted", origin: base.origin))
        }
        return true
    }

    private func observeSlideOrder(_ request: PendingOrder, of id: UInt32, sample: LiveWorkspaceSlide.PhysicalSample) {
        guard pendingOrders[id] == request, let owner = nativeOrderOwners[id], sample.pid == owner.pid,
              let orderedIn = sample.isOrderedIn else { return }
        if orderedIn == request.visible {
            nativeParks?.confirmSlideOrder(id, owner: owner, visible: orderedIn)
            pendingOrders[id] = nil
            if orderedIn {
                heldOffscreen.remove(request.token)
                revealOrigins[id] = nil
            }
        } else if .now - request.submittedAt >= .milliseconds(25) {
            _ = enqueueSlideOrder(request.token, visible: request.visible)
        }
    }

    func windowFrameChanged(_ id: UInt32) {
        // Move notifications can coalesce, so one notification per submitted
        // move is not guaranteed. Check the actual position to tell our own
        // move from an app snapping its title bar back to the menu bar.
        guard !usesBatchTransforms, let base = bases[id], base.minY < titleBarEdge - FrameTolerance.frameWrite,
              physicalMoveAttempts.contains(id), hasVisibleArea(base), revealOrigins[id] == nil,
              !retryMoves.contains(id), correctedOrigins[id] != base.origin else { return }
        requestPhysicalReadback([id], followUpIfBusy: true)
    }

    private func shouldSubmitPhysicalMove(_ id: UInt32, target: CGPoint, observation: PhysicalObservation?) -> Bool {
        if retryMoves.contains(id) || bases[id]?.origin != target || revealOrigins[id]?.isEmpty == true { return true }
        guard let observation, observation.requestedOrigin == target,
              abs(observation.frame.minX - target.x) > FrameTolerance.frameWrite ||
              abs(observation.frame.minY - target.y) > FrameTolerance.frameWrite,
              !isTitleBarClamp(observation.frame, of: target) else { return false }
        // A parked window still needs a confirmed visible position before it can be ordered in.
        if revealOrigins[id] != nil { return true }
        // If an app keeps rejecting a held position, replaying it every tick can flash the window.
        return retriedStationaryMoves.insert(id).inserted
    }

    private func hasVisibleArea(_ frame: CGRect) -> Bool {
        let overlap = frame.intersection(viewport)
        return overlap.width > FrameTolerance.frameWrite && overlap.height > FrameTolerance.frameWrite
    }

    private func isTitleBarClamp(_ observed: CGRect, of target: CGPoint) -> Bool {
        guard abs(observed.minX - target.x) <= FrameTolerance.frameWrite else { return false }
        // Some apps snap to the physical top of the display rather than below the menu bar.
        func clamped(to edge: CGFloat) -> Bool {
            target.y < edge - FrameTolerance.frameWrite && abs(observed.minY - edge) <= FrameTolerance.frameWrite
        }
        if clamped(to: titleBarEdge) || clamped(to: display.minY) { return true }
        // The WindowServer snap edge can differ from NSScreen.visibleFrame.
        // Only widen the edge match for large jumps, not a lagging frame near the menu bar.
        return abs(observed.minY - titleBarEdge) <= 8 && observed.minY - target.y >= 96
    }

    func presentedFrame(for window: UInt32) -> CGRect? {
        guard var frame = bases[window] else { return nil }
        if heldOffscreen.contains(where: { $0.windowId == Int(window) }) { return .null }
        if let position = positions[window] { frame.origin = position }
        return ScreenCoordinateSpace.toAppKit(rect: frame)
    }

    func update(source: CGVector, destination: CGVector) -> Bool {
        if let batch { return updateBatch(batch, source: source, destination: destination) }
        awaitingFirstPhysicalFrame = false
        let firstFrame = needsStaging
        if firstFrame {
            needsStaging = false
            let transformMembers = members.filter { physicalPaths[UInt32($0.window.windowId)] == nil }
            guard stageIncoming(transformMembers, incomingDY: destination.dy - source.dy) else { return false }
        }
        var physicalMoves: [OmniWMPhysicalSlideMove] = []
        var parking: Set<UInt32> = []
        var moves: [OmniWMDockSlideMove] = []
        var returningWindows: [WindowToken] = []
        // Absolute moves don't depend on the previous frame. Read back only to
        // confirm a reveal or to correct an app that has moved its own window.
        var verify: Set<UInt32> = []
        let observedFrames = observations
        observations.removeAll(keepingCapacity: true)
        for member in members {
            let id = UInt32(member.window.windowId)
            guard var base = bases[id] else { return false }
            let offset = member.incoming ? destination : source
            let path = physicalPaths[id]
            let target: CGPoint
            if let path {
                target = path.target(at: offset)
            } else {
                let frame = ScreenCoordinateSpace.toWindowServer(rect: member.layout.offsetBy(dx: offset.dx, dy: offset.dy))
                target = CGPoint(x: frame.minX.rounded(), y: frame.minY.rounded())
            }
            let offscreen = CGRect(origin: target, size: base.size).intersection(viewport).isEmpty
            let held = heldOffscreen.contains(member.token)
            let physical = path != nil
            if held, revealOrigins[id]?.isEmpty == true {
                if offscreen, !retryMoves.contains(id) { continue }
                // Dock reveals at the back of the level. Don't let a fully covered
                // window appear alone or win the ordering race before focus lands.
                if !offscreen, let front = member.coveredBy, heldOffscreen.contains(front),
                   nativeOrderOwners[UInt32(front.windowId)] != nil { continue }
            }
            // Apps can pull an offscreen title bar back onto the display. Retire
            // the outgoing surface as soon as its last visible frame has passed.
            if physical, offscreen, let nativeParks {
                let parked: Bool
                if nativeOrderOwners[id] != nil {
                    // A reversal must supersede an order-in already queued to Dock.
                    if pendingOrders[id]?.visible == true {
                        pendingOrders[id] = nil
                        parkGenerations[id, default: 0] &+= 1
                    }
                    parked = enqueueSlideOrder(member.token, visible: false)
                } else if nativeParks.supportsSlideOrders {
                    // No verified order owner at preparation. Keep using absolute
                    // moves; never repeat synchronous identity queries on display ticks.
                    parked = false
                } else {
                    nativeParks.hide(member.token)
                    parked = nativeParks.owns(member.token)
                }
                if parked {
                    heldOffscreen.insert(member.token)
                    revealOrigins[id] = []
                    parkGenerations[id, default: 0] &+= 1
                    parking.insert(id)
                    // The active workspace changes after the spring ends. Park now
                    // so any intervening app reordering cannot expose the title bar.
                    physicallyMoved.insert(id)
                    let park = CGRect(origin: member.parkOrigin, size: member.original.size)
                    physicalMoveAttempts.insert(id)
                    physicalMoves.append(.init(window: id, target: ScreenCoordinateSpace.toWindowServer(rect: park).origin, accepted: false))
                    continue
                }
            }
            if physical {
                let readBack = !offscreen && (held || (base.origin == target && physicalMoveAttempts.contains(id)) ||
                    target.y < titleBarEdge - FrameTolerance.frameWrite)
                if readBack { verify.insert(id) }
                let observation = readBack ? observedFrames[id] : nil
                if let observation {
                    bases[id]?.size = observation.frame.size
                    if held, nativeOrderOwners[id] == nil, observation.confirmsReveal, hasVisibleArea(observation.frame) {
                        returningWindows.append(member.token)
                    }
                }
                guard shouldSubmitPhysicalMove(id, target: target, observation: observation) else { continue }
                physicallyMoved.insert(id)
                physicalMoveAttempts.insert(id)
                physicalMoves.append(.init(window: id, target: target, accepted: false))
                awaitingFirstPhysicalFrame = awaitingFirstPhysicalFrame || (firstFrame && member.incoming)
                continue
            }
            var currentBase = CGRect.zero
            var currentMatrix = CGAffineTransform.identity
            guard omniwm_dock_slide_geometry(id, &currentBase, &currentMatrix) else { continue }
            if let stage = pendingStages[id] {
                // AX can acknowledge its move a frame before WindowServer changes the
                // base. Keep this surface offscreen while the other windows start moving.
                let clampedX = max(display.minX, min(stage.targetX, display.maxX - base.width))
                if currentBase != base, currentBase.size == base.size,
                   min(abs(currentBase.minX - stage.targetX), abs(currentBase.minX - clampedX)) <= FrameTolerance.frameWrite,
                   let previous = positions[id] {
                    let shifted = CGPoint(x: previous.x + currentBase.minX - base.minX,
                                          y: previous.y + currentBase.minY - base.minY)
                    if [shifted, previous, currentBase.origin].contains(where: { omniwm_dock_slide_at_position(currentMatrix, $0) }) {
                        base = currentBase
                        bases[id] = currentBase
                        positions[id] = CGPoint(x: -currentMatrix.tx, y: -currentMatrix.ty)
                        pendingStages[id] = nil
                    }
                }
                if pendingStages[id] != nil {
                    guard ContinuousClock.now < stage.deadline else { return false }
                    continue
                }
            }
            guard currentBase == base else { return false }
            let atBase = omniwm_dock_slide_at_position(currentMatrix, base.origin)
            guard atBase || positions[id].map({ omniwm_dock_slide_at_position(currentMatrix, $0) }) == true else {
                return false
            }
            if heldOffscreen.contains(member.token), let position = positions[id],
               !CGRect(origin: position, size: base.size).intersection(viewport).isEmpty,
               omniwm_dock_slide_at_position(currentMatrix, position) {
                returningWindows.append(member.token)
            }
            let previous = atBase ? base.origin : (positions[id] ?? base.origin)
            guard target != previous else { continue }
            // The toggle service briefly clears a translation when updating it. Stop
            // sending moves once a window has completely passed the same display edge.
            if positions[id] != nil,
               (max(previous.y, target.y) + base.height <= display.minY ||
                min(previous.y, target.y) >= display.maxY) { continue }
            moves.append(.init(window: id, baseWidth: Float(base.width), baseHeight: Float(base.height),
                               target: target, resetFirst: !atBase, apply: target != base.origin))
        }
        if !physicalMoves.isEmpty {
            transport.enqueue(&physicalMoves)
            for move in physicalMoves {
                let id = move.window
                if TrackpadScrollTrace.shared.isActive {
                    TrackpadScrollTrace.record(.workspaceMove(windowId: id,
                        action: move.accepted ? "submitted" : "retry", origin: move.target))
                }
                guard move.accepted else {
                    retryMoves.insert(id)
                    continue
                }
                retryMoves.remove(id)
                if bases[id]?.origin != move.target {
                    correctedOrigins[id] = nil
                    retriedStationaryMoves.remove(id)
                }
                bases[id]?.origin = move.target
                // A parking origin is never evidence of a reversal, even when
                // the ordered-out window still intersects the viewport.
                guard !parking.contains(id), revealOrigins[id] != nil, let size = bases[id]?.size else { continue }
                if hasVisibleArea(CGRect(origin: move.target, size: size)), revealOrigins[id]?.last != move.target {
                    revealOrigins[id]?.append(move.target)
                    if revealOrigins[id, default: []].count > 16 { revealOrigins[id]?.removeFirst() }
                }
            }
        }
        if !moves.isEmpty {
            ownedWindows.formUnion(moves.map(\.window))
            guard omniwm_dock_slide_submit(moves, moves.count) else { return false }
            for move in moves {
                positions[move.window] = move.apply ? move.target : nil
            }
        }
        if let nativeParks {
            for token in returningWindows {
                let id = UInt32(token.windowId)
                if nativeOrderOwners[id] != nil {
                    if pendingOrders[id]?.visible != true {
                        _ = enqueueSlideOrder(token, visible: true)
                    }
                } else {
                    nativeParks.reveal(token)
                    if !nativeParks.owns(token) {
                        heldOffscreen.remove(token)
                        revealOrigins[id] = nil
                    }
                }
            }
        }
        requestPhysicalReadback(verify)
        return true
    }

    private func updateBatch(_ batch: LiveWorkspaceSlide.BatchTransforms, source: CGVector, destination: CGVector) -> Bool {
        defer {
            finishBatchGeometryPass(batch)
            requestPhysicalReadback([])
        }
        if needsStaging {
            needsStaging = false
            for member in members where member.incoming {
                let id = UInt32(member.window.windowId)
                guard let base = bases[id], let target = physicalPaths[id]?.target(at: .zero),
                      nativeParks?.isSlideHidden(member.token) == true else { return false }
                if base.origin != target {
                    physicalMoveAttempts.insert(id)
                    batchStages[id] = target
                    pendingBatchStageMoves.append(.init(window: id, target: target, accepted: false))
                }
            }
            if !pendingBatchStageMoves.isEmpty {
                batchStageDeadline = .now + WorkspaceSwipePresentation.handoffTimeout
            }
        }
        if !confirmBatchStages(batch), let deadline = batchStageDeadline, ContinuousClock.now >= deadline { return false }

        if parksOutgoingDuringBatchSlide, source.dy != 0 {
            parkExitedBatchWindows(batch, movingUp: source.dy > 0)
        }
        var transforms: [OmniWMDockTransform] = []
        var changed: [UInt32: CGPoint] = [:]
        for member in members {
            let id = UInt32(member.window.windowId)
            if !member.incoming, heldOffscreen.contains(member.token) { continue }
            guard batchStages[id] == nil, let base = bases[id], let path = physicalPaths[id] else { continue }
            let target = path.target(at: member.incoming ? destination : source)
            if target == (positions[id] ?? base.origin) { continue }
            transforms.append(batchTransform(id, to: target))
            changed[id] = target
        }
        if !transforms.isEmpty {
            guard batch.enqueue(transforms) else {
                // Staging and ordering can temporarily use all the Dock reply slots.
                // Recompute the latest frame on the next tick after a failed write.
                let now = ContinuousClock.now
                let deadline = batchFrameDeadline ?? now + .milliseconds(32)
                batchFrameDeadline = deadline
                return now < deadline
            }
            ownedWindows.formUnion(changed.keys)
            positions.merge(changed) { _, latest in latest }
            if TrackpadScrollTrace.shared.isActive {
                for (id, target) in changed {
                    TrackpadScrollTrace.record(.workspaceMove(windowId: id, action: "batch-transform", origin: target))
                }
            }
        }
        batchFrameDeadline = nil
        revealBatchMembers(batch, at: destination)
        return true
    }

    private func confirmBatchStages(_ batch: LiveWorkspaceSlide.BatchTransforms) -> Bool {
        if !pendingBatchStageMoves.isEmpty {
            // Only retry requests that could not be queued, for example when many
            // windows share the bounded Dock reply slots.
            transport.enqueue(&pendingBatchStageMoves)
            for move in pendingBatchStageMoves where move.accepted { physicallyMoved.insert(move.window) }
            pendingBatchStageMoves.removeAll(where: \.accepted)
        }
        for (id, target) in batchStages {
            if physicallyMoved.contains(id), let (base, matrix) = sampleBatchGeometry(id, batch: batch), originsMatch(base.origin, target),
               omniwm_dock_slide_at_position(matrix, base.origin) {
                bases[id] = base
                batchStages[id] = nil
            }
        }
        return pendingBatchStageMoves.isEmpty && batchStages.isEmpty
    }

    private func sampleBatchGeometry(_ id: UInt32, batch: LiveWorkspaceSlide.BatchTransforms)
        -> LiveWorkspaceSlide.BatchTransforms.Geometry? {
        guard batch.readGeometry != nil else { return batch.geometry(id) }
        batchGeometryRequests.insert(id)
        return batchGeometrySamples[id]
    }

    private func finishBatchGeometryPass(_ batch: LiveWorkspaceSlide.BatchTransforms) {
        batchGeometrySamples.removeAll(keepingCapacity: true)
        let ids = batchGeometryRequests
        batchGeometryRequests.removeAll(keepingCapacity: true)
        guard batchGeometryTask == nil, !ids.isEmpty, let read = batch.readGeometry else { return }
        // Keep one observation outstanding. The next tick rebuilds the demand
        // from current slide state while WindowServer is busy.
        batchGeometryTask = Task { [weak self] in
            let samples = await read(ids)
            guard !Task.isCancelled, let self else { return }
            batchGeometrySamples = samples
            batchGeometryTask = nil
        }
    }

    private func invalidateBatchGeometry() {
        batchGeometryTask?.cancel()
        batchGeometryTask = nil
        batchGeometrySamples.removeAll(keepingCapacity: true)
        batchGeometryRequests.removeAll(keepingCapacity: true)
    }

    private func parkExitedBatchWindows(_ batch: LiveWorkspaceSlide.BatchTransforms, movingUp: Bool) {
        func hasExited(_ origin: CGPoint, height: CGFloat) -> Bool {
            let tolerance = FrameTolerance.frameWrite
            return movingUp ? origin.y + height < display.minY - tolerance : origin.y > display.maxY + tolerance
        }

        for member in members where !member.incoming && !heldOffscreen.contains(member.token) {
            let id = UInt32(member.window.windowId)
            guard let position = positions[id], let base = bases[id],
                  hasExited(position, height: base.height),
                  let (actual, transform) = sampleBatchGeometry(id, batch: batch),
                  let drawingOrigin = batchDrawingOrigin(transform), hasExited(drawingOrigin, height: actual.height),
                  enqueueSlideOrder(member.token, visible: false)
            else { continue }
            // A keyboard slide only advances toward its destination. Give Dock
            // the rest of the spring to order out a window once its drawing clears the display.
            heldOffscreen.insert(member.token)
            revealOrigins[id] = []
        }
    }

    private func revealBatchMembers(_ batch: LiveWorkspaceSlide.BatchTransforms, at destination: CGVector) {
        var eligible = 0
        var ready: [WindowToken] = []
        for member in members where member.incoming && heldOffscreen.contains(member.token) {
            let id = UInt32(member.window.windowId)
            guard pendingOrders[id] == nil, let base = bases[id], let path = physicalPaths[id],
                  member.coveredBy.map({ !heldOffscreen.contains($0) }) ?? true else { continue }
            let target = path.target(at: destination)
            guard hasVisibleArea(CGRect(origin: target, size: base.size)) else { continue }
            eligible += 1
            guard batchStages[id] == nil, let (actual, matrix) = sampleBatchGeometry(id, batch: batch), actual == base,
                  let drawingOrigin = batchDrawingOrigin(matrix),
                  hasVisibleArea(CGRect(origin: drawingOrigin, size: actual.size)),
                  !originsMatch(drawingOrigin, actual.origin) || originsMatch(target, actual.origin) else { continue }
            ready.append(member.token)
        }
        guard !ready.isEmpty else {
            if eligible == 0 { batchRevealDeadline = nil }
            return
        }
        // Adjacent windows crossing the edge together should not appear one at a
        // time just because a staged base or transform publishes a frame later.
        // Bound the wait so an unresponsive window cannot hold the others back.
        let now = ContinuousClock.now
        let deadline = batchRevealDeadline ?? now + .milliseconds(32)
        guard ready.count == eligible || now >= deadline else {
            batchRevealDeadline = deadline
            return
        }
        batchRevealDeadline = nil
        for token in ready { _ = enqueueSlideOrder(token, visible: true) }
    }

    private func batchDrawingOrigin(_ matrix: CGAffineTransform) -> CGPoint? {
        let origin = CGPoint(x: -matrix.tx, y: -matrix.ty)
        return omniwm_dock_slide_at_position(matrix, origin) ? origin : nil
    }

    func prepareBatchCommit() -> LiveWorkspaceSlide.BatchCommitStatus {
        guard let batch else { return .ready }
        defer { finishBatchGeometryPass(batch) }
        guard confirmBatchStages(batch) else {
            return batchStageDeadline.map { ContinuousClock.now >= $0 } == true ? .failed : .waiting
        }
        if batchCommitDeadline == nil {
            batchCommitDeadline = .now + WorkspaceSwipePresentation.handoffTimeout
            invalidateBatchGeometry()
        }
        let timedOut = batchCommitDeadline.map { ContinuousClock.now >= $0 } ?? false
        // Clearing an outgoing transform while the base is still visible would
        // flash it back to the source workspace. Wait for Dock's order-out first.
        var waitsForOrderOut = false
        for member in members where !member.incoming {
            let id = UInt32(member.window.windowId)
            if !heldOffscreen.contains(member.token), enqueueSlideOrder(member.token, visible: false) {
                heldOffscreen.insert(member.token)
                revealOrigins[id] = []
            }
            if !heldOffscreen.contains(member.token) || pendingOrders[id] != nil { waitsForOrderOut = true }
        }
        if waitsForOrderOut {
            requestPhysicalReadback([])
            return timedOut ? .failed : .waiting
        }
        if batchCommitTargets == nil {
            var targets: [UInt32: CGPoint] = [:]
            for id in ownedWindows {
                guard let (base, matrix) = sampleBatchGeometry(id, batch: batch), batchDrawingOrigin(matrix) != nil else { continue }
                targets[id] = base.origin
            }
            guard targets.count == ownedWindows.count else {
                return timedOut ? .failed : .waiting
            }
            let transforms = targets.map { batchTransform($0.key, to: $0.value) }
            guard transforms.isEmpty || batch.enqueue(transforms) else { return timedOut ? .failed : .waiting }
            batchCommitTargets = targets
            // A sample for the old drawing position cannot confirm this reset.
            batchGeometrySamples.removeAll(keepingCapacity: true)
        }
        var waitsForReset = false
        for (id, target) in batchCommitTargets ?? [:] {
            guard let (base, matrix) = sampleBatchGeometry(id, batch: batch), originsMatch(base.origin, target),
                  omniwm_dock_slide_at_position(matrix, base.origin) else {
                waitsForReset = true
                continue
            }
        }
        if waitsForReset { return timedOut ? .failed : .waiting }
        ownedWindows.removeAll()
        positions.removeAll()
        return .ready
    }

    private func batchTransform(_ id: UInt32, to target: CGPoint) -> OmniWMDockTransform {
        .init(window: id, x: Float(target.x), y: Float(target.y), scale: 1)
    }

    private func originsMatch(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        abs(lhs.x - rhs.x) <= FrameTolerance.frameWrite && abs(lhs.y - rhs.y) <= FrameTolerance.frameWrite
    }

    private func batchResetTargets(
        _ batch: LiveWorkspaceSlide.BatchTransforms, excluding deferred: Set<UInt32> = []
    ) -> [UInt32: CGPoint] {
        var targets: [UInt32: CGPoint] = [:]
        for id in ownedWindows where !deferred.contains(id) {
            guard let (base, matrix) = batch.geometry(id),
                  matrix.a == 1, matrix.b == 0, matrix.c == 0, matrix.d == 1 else { continue }
            targets[id] = base.origin
        }
        return targets
    }

    private func isBatchReset(_ id: UInt32, batch: LiveWorkspaceSlide.BatchTransforms, at target: CGPoint) -> Bool {
        guard let (base, matrix) = batch.geometry(id), originsMatch(base.origin, target) else { return false }
        return omniwm_dock_slide_at_position(matrix, base.origin)
    }

    private func restoreBatchTransforms(_ batch: LiveWorkspaceSlide.BatchTransforms, excluding deferred: Set<UInt32>) -> Set<UInt32> {
        let targets = batchResetTargets(batch, excluding: deferred)
        let transforms = targets.map { batchTransform($0.key, to: $0.value) }
        if !transforms.isEmpty { _ = batch.submit(transforms) }
        // Dispatch can succeed even if the reply was lost, so trust geometry.
        return ownedWindows.filter { id in
            guard let target = targets[id] else { return true }
            return !isBatchReset(id, batch: batch, at: target)
        }
    }

    /// AX moves the physical window underneath its compositor translation. A horizontal
    /// move from the parking strip at landing would briefly apply that distance twice.
    /// Move the physical window once, while its entire surface is beyond the desktop.
    private func stageIncoming(_ members: [LiveWorkspaceSlide.Member], incomingDY: CGFloat) -> Bool {
        guard incomingDY != 0 else { return true }
        let screens = NSScreen.screens.map { ScreenCoordinateSpace.toWindowServer(rect: $0.frame) }
        for member in members where member.incoming {
            let id = UInt32(member.window.windowId)
            let target = member.original.offsetBy(dx: member.layout.minX - member.original.minX, dy: 0)
            let targetX = ScreenCoordinateSpace.toWindowServer(rect: target).minX
            guard let base = bases[id], let hidden = LiveWorkspaceSlide.stagingOrigin(
                for: base, targetX: targetX, incomingDY: incomingDY, screens: screens
            ) else { continue }
            var move = OmniWMDockSlideMove(window: id, baseWidth: Float(base.width), baseHeight: Float(base.height),
                                           target: hidden, resetFirst: false, apply: true)
            ownedWindows.insert(id)
            guard omniwm_dock_slide_submit(&move, 1) else { return false }
            var observed = CGRect.zero
            var matrix = CGAffineTransform.identity
            guard omniwm_dock_slide_geometry(id, &observed, &matrix), observed == base,
                  omniwm_dock_slide_at_position(matrix, hidden) else { return false }
            physicallyMoved.insert(id)
            positions[id] = hidden
            guard writePosition(member, target, false) else { return false }
            pendingStages[id] = (targetX, ContinuousClock.now + WorkspaceSwipePresentation.handoffTimeout)
        }
        return true
    }

    func owns(_ window: UInt32) -> Bool { ownedWindows.contains(window) }

    func beginLanding(_ members: [LiveWorkspaceSlide.Member]) -> Task<Void, Never>? {
        stopPhysicalReadback()
        if usesBatchTransforms { return nil }
        // The spring hands off within three points of its endpoint. Layout can
        // legitimately deduplicate the final frame against its pre-slide cache.
        // Finish the physical translation before handing ownership back.
        var endpoints = members.compactMap { member -> OmniWMPhysicalSlideMove? in
            let id = UInt32(member.window.windowId)
            guard member.incoming, let path = physicalPaths[id] else { return nil }
            return .init(window: id, target: path.target(at: .zero), accepted: false)
        }
        if !endpoints.isEmpty { transport.enqueue(&endpoints) }
        let targets = members.compactMap { member -> DockSlideLanding.Target? in
            let id = UInt32(member.window.windowId)
            guard ownedWindows.contains(id), let original = bases[id] else { return nil }
            let expected = member.incoming ? member.layout : CGRect(origin: member.parkOrigin, size: member.original.size)
            return .init(id: id, original: original.origin, target: ScreenCoordinateSpace.toWindowServer(rect: expected).origin,
                         incoming: member.incoming)
        }
        let landing = DockSlideLanding()
        self.landing = landing
        let display = self.display
        return Task.detached(priority: .high) { await landing.run(targets, display: display) }
    }

    func restore(keepingIncomingPlacement: Bool, unparked: inout [LiveWorkspaceSlide.Member],
                 verifyLater: inout [LiveWorkspaceSlide.Member], hideLater: inout Set<WindowToken>) -> Set<UInt32> {
        invalidateBatchGeometry()
        stopPhysicalReadback()
        landing?.stop()
        landing = nil
        var deferred: Set<UInt32> = []
        if !keepingIncomingPlacement, usesBatchTransforms {
            for member in members where member.incoming && nativeParks?.confirmSlideHide(member.token) != true {
                hideLater.insert(member.token)
                deferred.insert(UInt32(member.window.windowId))
            }
        }
        if !keepingIncomingPlacement {
            // Partial swipes commonly restore dozens of windows at once. Verify the
            // physical batch together before falling back to a synchronous client write.
            var resets = members.compactMap { member -> OmniWMPhysicalSlideMove? in
                let id = UInt32(member.window.windowId)
                guard physicalMoveAttempts.contains(id), !deferred.contains(id) else { return nil }
                let origin = ScreenCoordinateSpace.toWindowServer(rect: member.original).origin
                return .init(window: id, target: origin, accepted: false)
            }
            if !resets.isEmpty { transport.submit(&resets) }
            let observed = resets.isEmpty ? [:] : SkyLight.shared.getWindowBounds(resets.map(\.window))
            let submitted = Dictionary(uniqueKeysWithValues: resets.filter(\.accepted).map { ($0.window, $0.target) })
            for member in members {
                let id = UInt32(member.window.windowId)
                guard physicallyMoved.contains(id), !deferred.contains(id) else { continue }
                if let target = submitted[id] {
                    if let frame = observed[id], !frame.isEmpty,
                       abs(frame.minX - target.x) <= FrameTolerance.frameWrite,
                       abs(frame.minY - target.y) <= FrameTolerance.frameWrite { continue }
                    // Acknowledgement may precede publication. The next gesture can adopt
                    // the requested origin immediately; idle layout repair handles a miss.
                    verifyLater.append(member)
                    continue
                }
                if !writePosition(member, member.original, true) { unparked.append(member) }
            }
        }
        let unresolved = if let batch { restoreBatchTransforms(batch, excluding: deferred) } else {
            ownedWindows.filter { !omniwm_dock_slide_restore_translation($0) }
        }
        ownedWindows.removeAll()
        if !keepingIncomingPlacement {
            for member in members where !member.incoming && heldOffscreen.contains(member.token) {
                if !usesBatchTransforms || !unresolved.contains(UInt32(member.window.windowId)) {
                    nativeParks?.reveal(member.token)
                }
            }
        }
        return unresolved.union(deferred)
    }
}

/// WindowServer can acknowledge an app's physical move while the main actor is still
/// submitting other windows. Retire that window's relative translation at acknowledgement.
private final class DockSlideLanding: Sendable {
    struct Target: Sendable {
        let id: UInt32
        let original: CGPoint
        let target: CGPoint
        let incoming: Bool
    }

    private let stopped = Mutex(false)

    func stop() {
        stopped.withLock { $0 = true }
    }

    func run(_ targets: [Target], display: CGRect) async {
        var remaining = targets
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(250)
        while !remaining.isEmpty, clock.now < deadline {
            remaining.removeAll { window in
                stopped.withLock { stopped in
                    // Serialize the check and the write with teardown. A previous
                    // landing must never clear the next gesture's translation.
                    guard !stopped else { return true }
                    var actual = CGRect.zero
                    var matrix = CGAffineTransform.identity
                    guard omniwm_dock_slide_geometry(window.id, &actual, &matrix) else { return false }
                    let atTarget = abs(actual.minX - window.target.x) <= FrameTolerance.frameWrite &&
                        abs(actual.minY - window.target.y) <= FrameTolerance.frameWrite
                    let moved = actual.origin != window.original
                    let visible = actual.intersection(display).width > FrameTolerance.frameWrite
                    guard atTarget || (moved && visible == window.incoming) else { return false }
                    return omniwm_dock_slide_at_position(matrix, actual.origin) ||
                        omniwm_dock_slide_restore_translation(window.id)
                }
            }
            if !remaining.isEmpty {
                do { try await Task.sleep(for: .microseconds(500)) } catch { return }
            }
        }
    }
}
