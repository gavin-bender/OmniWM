// SPDX-License-Identifier: GPL-2.0-only
import AppKit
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

    let members: [Member]
    let membersByWindowId: [Int: Member]
    private let viewport: CGRect
    private var dockSlide: DockWorkspaceSlide?
    private var restoring = false
    private(set) var pendingPhysicalRestores: [Member] = []
    var followsDisplayLink: Bool { dockSlide != nil }
    var isStaging: Bool { dockSlide?.isStaging == true }

    func ownsLayout(of token: WindowToken) -> Bool {
        !restoring && (membersByWindowId[token.windowId]?.token == token || hostedMembers.contains { $0.token == token })
    }

    init(
        members: [Member], viewport: CGRect, dockDisplay: CGRect? = nil,
        destinationOffset: CGVector? = nil, progressBounds: ClosedRange<Double> = 0...1,
        nativeParks: NativeParkedWindows? = nil,
        hostedManager: ShellAppWindowManager? = nil, hostedMembers: [HostedMember] = [],
        physicalMoves: PhysicalMoves = .init(),
        writeDockPosition: @escaping PositionWriter = { member, frame, verify in
            // AppKit can animate AX position writes for enhanced-UI apps. The
            // physical move from the parking strip must finish before the reveal.
            let pid = member.token.pid
            let scope = AppAXEnhancedUIWriteScope(axApp: AXUIElementCreateApplication(pid), pid: pid, tracing: false)
            defer { _ = scope.restore() }
            return AXWindowService.setFrame(member.window, frame: frame, components: .position, verify: verify).failureReason == nil
        }
    ) {
        self.hostedManager = hostedManager
        self.hostedMembers = hostedMembers
        self.viewport = viewport
        if let dockDisplay {
            dockSlide = DockWorkspaceSlide(members: members, display: dockDisplay, viewport: viewport,
                                          destinationOffset: destinationOffset,
                                          progressBounds: progressBounds,
                                          nativeParks: nativeParks, physicalMoves: physicalMoves, writePosition: writeDockPosition)
        }
        let dock = dockSlide
        // A drag owns only windows it can actually move. Workspace placement handles
        // the remaining windows on commit and retains their original state on cancellation.
        self.members = members.filter { dock?.handles($0) == true }
        membersByWindowId = Dictionary(uniqueKeysWithValues: self.members.map { ($0.window.windowId, $0) })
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

    func beginLanding() -> Task<Void, Never>? {
        dockSlide?.beginLanding(members)
    }

    func isHoldingOffscreen(_ token: WindowToken) -> Bool {
        dockSlide?.heldOffscreen.contains(token) == true
    }

    func correctTitleBarClamp(_ id: UInt32) {
        guard !restoring else { return }
        dockSlide?.correctTitleBarClamp(id)
    }

    func ownsTranslation(for id: Int) -> Bool {
        dockSlide?.owns(UInt32(id)) == true
    }

    func restore(keepingIncomingPlacement: Bool, retryPark: (Member) -> Void) -> [Member] {
        restoring = true
        finishHostedWindows(committed: keepingIncomingPlacement)
        var unparked: [Member] = []
        let unresolved = dockSlide?.restore(keepingIncomingPlacement: keepingIncomingPlacement, unparked: &unparked,
                                            verifyLater: &pendingPhysicalRestores) ?? []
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
        let ids = (flight.preparation.source.items + flight.destination.items).map { UInt32($0.token.windowId) }
        let bounds = SkyLight.shared.getWindowBounds(ids)
        let placementMonitors = controller.workspaceManager.monitors.map(HiddenPlacementMonitorContext.init)
        for (workspace, incoming) in [(flight.preparation.source, false), (flight.destination, true)] {
            for item in workspace.items {
                guard let entry = controller.workspaceManager.entry(for: item.handle) else { return false }
                if let metadata = entry.target.hostedMetadata {
                    // AppKit moves attached windows with their parent.
                    guard metadata.role.parent == nil else { continue }
                    guard let window = controller.shellAppWindowManager.windows[item.token] else { return false }
                    hosted.append(.init(token: item.token, layout: item.frame, original: window.frame,
                                        wasVisible: window.isVisible, incoming: incoming))
                    continue
                }
                guard let window = entry.axRef else { return false }
                let original: CGRect
                let id = UInt32(window.windowId)
                let batch = bounds[id].flatMap { $0.isEmpty ? nil : $0 }
                guard let base = batch ?? SkyLight.shared.currentWindowBounds(id), !base.isEmpty else { continue }
                if let pending = pendingPhysicalRestores[item.token], pending.workspace == workspace.id,
                   pending.member.incoming == incoming, pending.member.window == window {
                    original = pending.member.original
                } else {
                    original = ScreenCoordinateSpace.toAppKit(rect: base)
                }
                guard let parkOrigin = refreshController.liveFrameHideOrigin(
                    for: original, monitor: monitor, side: hideSide, reason: .workspaceInactive, hiddenPlacementMonitors: placementMonitors
                ) else { continue }
                members.append(.init(token: item.token, window: window, layout: item.frame, original: original,
                                     parkOrigin: parkOrigin, incoming: incoming))
            }
        }
        auditRetiredSlides()
        members.removeAll { pendingSlideResets[$0.token] != nil }
        let slide = LiveWorkspaceSlide(
            members: members, viewport: flight.preparation.frame, dockDisplay: monitor.frame,
            destinationOffset: flight.offset(destination: true),
            progressBounds: flight.isKeyboard ? 0...1 : WorkspaceSwipeMotion.progressBounds,
            nativeParks: controller.axManager.nativeParks,
            hostedManager: controller.shellAppWindowManager, hostedMembers: hosted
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
        flight.liveSlide?.outgoingRails = flight.preparation.source.items.compactMap(\.tabRail)
        flight.liveSlide?.incomingRails = flight.destination.items.compactMap(\.tabRail)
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
        flight.beginLiveTracking(at: start)
        present(flight, at: start)
        guard isCurrent(flight) else { return false }
        let waitingForPlacement = flight.liveSlide?.isStaging == true
        if !waitingForPlacement { revealIncomingWindows(for: flight) }
        if flight.runsWithoutFingers {
            if !waitingForPlacement { focusIncomingWindow(for: flight) }
            flight.motion.animateToDestination(startTime: mediaTimeProvider(), motion: controller.motionPolicy.snapshot(),
                                               waitingForPlacement: waitingForPlacement)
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
        for (token, window) in pendingSlideResets {
            if controller?.workspaceManager.entry(for: token)?.axRef != window ||
                omniwm_dock_slide_restore_translation(UInt32(window.windowId)) {
                pendingSlideResets[token] = nil
            }
        }
    }

    @discardableResult
    func finishLiveSlide(_ slide: LiveWorkspaceSlide, keepingIncomingPlacement: Bool = false) -> Bool {
        let translated = slide.translatedMembers
        // A cancelled drag returns incoming windows to the parking strip.
        // Order them out before moving them across the desktop.
        if !keepingIncomingPlacement, let controller {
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
        guard !translated.isEmpty || !slide.pendingPhysicalRestores.isEmpty else { return unresolved.isEmpty }
        for member in translated { retiredSlideWindows[member.token] = member.window }
        for member in unresolved { pendingSlideResets[member.token] = member.window }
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

    func auditRetiredSlides() {
        for (token, window) in retiredSlideWindows {
            guard controller?.workspaceManager.entry(for: token)?.axRef == window else {
                retiredSlideWindows[token] = nil
                pendingSlideResets[token] = nil
                continue
            }
            var base = CGRect.zero
            var matrix = CGAffineTransform.identity
            guard omniwm_dock_slide_geometry(UInt32(window.windowId), &base, &matrix) else { continue }
            guard matrix.a == 1, matrix.b == 0, matrix.c == 0, matrix.d == 1 else {
                // A different effect has acquired this window.
                retiredSlideWindows[token] = nil
                pendingSlideResets[token] = nil
                continue
            }
            if !omniwm_dock_slide_at_position(matrix, base.origin) {
                pendingSlideResets[token] = window
            }
        }
        retrySlideResets()
    }

    func handleLiveFrameChange(_ id: UInt32) -> Bool {
        for flight in flights.values where !flight.committing {
            guard let slide = flight.liveSlide, slide.membersByWindowId[Int(id)] != nil else { continue }
            slide.correctTitleBarClamp(id)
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
    private(set) var heldOffscreen: Set<WindowToken> = []
    private var physicalCandidates: Set<UInt32> = []
    private var physicallyMoved: Set<UInt32> = []
    private var physicalMoveAttempts: Set<UInt32> = []
    // A submitted position may become visible several display ticks later.
    // Keep only the positions requested since this window was last parked.
    private var revealOrigins: [UInt32: [CGPoint]] = [:]
    private var retryMoves: Set<UInt32> = []
    private var correctedOrigins: [UInt32: CGPoint] = [:]
    private let titleBarEdge: CGFloat
    private var awaitingFirstPhysicalFrame = false
    private var needsStaging = true
    private var pendingStages: [UInt32: (targetX: CGFloat, deadline: ContinuousClock.Instant)] = [:]
    var isStaging: Bool { !pendingStages.isEmpty || awaitingFirstPhysicalFrame }

    private let transport: LiveWorkspaceSlide.PhysicalMoves
    private let writePosition: LiveWorkspaceSlide.PositionWriter

    init?(members: [LiveWorkspaceSlide.Member], display: CGRect, viewport: CGRect, destinationOffset: CGVector?,
          progressBounds: ClosedRange<Double>, nativeParks: NativeParkedWindows?,
          physicalMoves: LiveWorkspaceSlide.PhysicalMoves, writePosition: @escaping LiveWorkspaceSlide.PositionWriter) {
        transport = physicalMoves
        self.nativeParks = nativeParks
        self.writePosition = writePosition
        self.display = ScreenCoordinateSpace.toWindowServer(rect: display)
        self.viewport = ScreenCoordinateSpace.toWindowServer(rect: viewport)
        let visible = NSScreen.screens.first { $0.frame == display }?.visibleFrame ?? viewport
        titleBarEdge = ScreenCoordinateSpace.toWindowServer(rect: visible).minY
        guard !members.isEmpty, transport.available() else { return nil }
        let otherDisplays = NSScreen.screens.map(\.frame).filter { $0 != display }
        for member in members {
            let id = UInt32(member.window.windowId)
            var base = CGRect.zero
            var matrix = CGAffineTransform.identity
            guard omniwm_dock_slide_geometry(id, &base, &matrix),
                  base.width >= 1, base.height >= 1,
                  omniwm_dock_slide_at_position(matrix, base.origin) else { continue }
            // A physical move can change the native Space if the window crosses
            // another display. Keep the drawing-only path for those configurations.
            if let destinationOffset {
                // Finger tracking can rubber-band past either end of the slide.
                let origin: CGFloat = member.incoming ? 1 : 0
                func frame(at progress: CGFloat) -> CGRect {
                    member.layout.offsetBy(dx: (origin - progress) * destinationOffset.dx,
                                           dy: (origin - progress) * destinationOffset.dy)
                }
                let travel = frame(at: progressBounds.lowerBound).union(frame(at: progressBounds.upperBound))
                if !otherDisplays.contains(where: { !travel.intersection($0).isEmpty }) {
                    physicalCandidates.insert(id)
                }
            }
            // Only the scale-toggle protocol reconstructs height from an aspect ratio.
            // WINDOW_MOVE sends an absolute origin and works for arbitrary window sizes.
            let canTranslate = base.width.rounded() == base.width && base.height.rounded() == base.height &&
                (base.width / (base.width / base.height)).rounded(.towardZero) == base.height
            guard physicalCandidates.contains(id) || (canTranslate && (destinationOffset?.dx ?? 0) == 0) else { continue }
            self.members.append(member)
            bases[id] = base
            if member.incoming, physicalCandidates.contains(id), nativeParks?.owns(member.token) == true,
               SkyLight.shared.isWindowOrderedIn(id) == false {
                heldOffscreen.insert(member.token)
                revealOrigins[id] = []
            }
        }
        guard !self.members.isEmpty else { return nil }
    }

    func handles(_ member: LiveWorkspaceSlide.Member) -> Bool {
        bases[UInt32(member.window.windowId)] != nil
    }

    // AppKit can independently constrain a title bar to the menu bar while
    // a window is entering from above. Correct that specific displacement as
    // soon as WindowServer reports it, including while the fingers are still.
    // Never chase ordinary delayed frames or loop on our own notification.
    func correctTitleBarClamp(_ id: UInt32) {
        guard physicalCandidates.contains(id), physicalMoveAttempts.contains(id),
              let target = bases[id]?.origin, target.y < titleBarEdge - FrameTolerance.frameWrite,
              correctedOrigins[id] != target, !retryMoves.contains(id),
              let actual = SkyLight.shared.currentWindowBounds(id),
              abs(actual.minY - titleBarEdge) <= FrameTolerance.frameWrite,
              abs(actual.minX - target.x) <= FrameTolerance.frameWrite else { return }
        correctedOrigins[id] = target
        var moves = [OmniWMPhysicalSlideMove(window: id, target: target, accepted: false)]
        transport.enqueue(&moves)
        if !moves[0].accepted { retryMoves.insert(id) }
        if TrackpadScrollTrace.shared.isActive {
            TrackpadScrollTrace.record(.workspaceMove(windowId: id, action: "correct-clamp", origin: target))
        }
    }

    func presentedFrame(for window: UInt32) -> CGRect? {
        guard var frame = bases[window] else { return nil }
        if heldOffscreen.contains(where: { $0.windowId == Int(window) }) { return .null }
        if let position = positions[window] { frame.origin = position }
        return ScreenCoordinateSpace.toAppKit(rect: frame)
    }

    func update(source: CGVector, destination: CGVector) -> Bool {
        awaitingFirstPhysicalFrame = false
        let firstFrame = needsStaging
        if firstFrame {
            needsStaging = false
            let transformMembers = members.filter { !physicalCandidates.contains(UInt32($0.window.windowId)) }
            guard stageIncoming(transformMembers, incomingDY: destination.dy - source.dy) else { return false }
        }
        var physicalMoves: [OmniWMPhysicalSlideMove] = []
        var parking: Set<UInt32> = []
        var moves: [OmniWMDockSlideMove] = []
        var returningWindows: [WindowToken] = []
        // Absolute moves don't depend on the previous frame. Only read back a
        // window to reveal it safely or to retry a stationary target that drifted.
        var targets: [(member: LiveWorkspaceSlide.Member, target: CGPoint, offscreen: Bool, readBack: Bool)] = []
        targets.reserveCapacity(members.count)
        var verify: [UInt32] = []
        for member in members {
            let id = UInt32(member.window.windowId)
            guard let base = bases[id] else { return false }
            let offset = member.incoming ? destination : source
            let frame = ScreenCoordinateSpace.toWindowServer(rect: member.layout.offsetBy(dx: offset.dx, dy: offset.dy))
            let target = CGPoint(x: frame.minX.rounded(), y: frame.minY.rounded())
            let offscreen = CGRect(origin: target, size: base.size).intersection(viewport).isEmpty
            let readBack = physicalCandidates.contains(id) && !offscreen &&
                (heldOffscreen.contains(member.token) || base.origin == target)
            if readBack { verify.append(id) }
            targets.append((member, target, offscreen, readBack))
        }
        let batchBounds = verify.count > 1 ? SkyLight.shared.getWindowBounds(verify) : [:]
        for (member, target, offscreen, readBack) in targets {
            let id = UInt32(member.window.windowId)
            guard var base = bases[id] else { return false }
            if heldOffscreen.contains(member.token), offscreen, revealOrigins[id]?.isEmpty == true, !retryMoves.contains(id) { continue }
            // Apps can pull an offscreen title bar back onto the display. Retire
            // the outgoing surface as soon as its last visible frame has passed.
            if physicalCandidates.contains(id),
               offscreen, let nativeParks {
                nativeParks.hide(member.token)
                if nativeParks.owns(member.token) {
                    heldOffscreen.insert(member.token)
                    revealOrigins[id] = []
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
            if physicalCandidates.contains(id) {
                if readBack, let observed = batchBounds[id] ?? SkyLight.shared.currentWindowBounds(id), !observed.isEmpty {
                    bases[id]?.size = observed.size
                    let overlap = observed.intersection(viewport)
                    // On reversal a stale pre-park frame can equal the new target.
                    // Require a submission since parking before revealing it.
                    if heldOffscreen.contains(member.token),
                       overlap.width > FrameTolerance.frameWrite, overlap.height > FrameTolerance.frameWrite,
                       revealOrigins[id]?.contains(where: {
                           abs($0.x - observed.minX) <= FrameTolerance.frameWrite &&
                           abs($0.y - observed.minY) <= FrameTolerance.frameWrite
                       }) == true {
                        returningWindows.append(member.token)
                    }
                    // A reversal must supersede any previous move still in transit.
                    if observed.origin == target, base.origin == target, !retryMoves.contains(id),
                       revealOrigins[id]?.isEmpty != true { continue }
                }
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
                if bases[id]?.origin != move.target { correctedOrigins[id] = nil }
                bases[id]?.origin = move.target
                // A parking origin is never evidence of a reversal, even when
                // the ordered-out window still intersects the viewport.
                guard !parking.contains(id), revealOrigins[id] != nil, let size = bases[id]?.size else { continue }
                let overlap = CGRect(origin: move.target, size: size).intersection(viewport)
                if overlap.width > FrameTolerance.frameWrite, overlap.height > FrameTolerance.frameWrite,
                   revealOrigins[id]?.last != move.target {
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
                nativeParks.reveal(token)
                if !nativeParks.owns(token) {
                    heldOffscreen.remove(token)
                    revealOrigins[UInt32(token.windowId)] = nil
                }
            }
        }
        return true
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

    func beginLanding(_ members: [LiveWorkspaceSlide.Member]) -> Task<Void, Never> {
        // The spring hands off within three points of its endpoint. Layout can
        // legitimately deduplicate the final frame against its pre-slide cache.
        // Finish the physical translation before handing ownership back.
        var endpoints = members.compactMap { member -> OmniWMPhysicalSlideMove? in
            let id = UInt32(member.window.windowId)
            guard member.incoming, physicalCandidates.contains(id) else { return nil }
            let origin = ScreenCoordinateSpace.toWindowServer(rect: member.layout).origin
            let target = CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
            return .init(window: id, target: target, accepted: false)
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
                 verifyLater: inout [LiveWorkspaceSlide.Member]) -> Set<UInt32> {
        landing?.stop()
        landing = nil
        if !keepingIncomingPlacement {
            // Partial swipes commonly restore dozens of windows at once. Verify the
            // physical batch together before falling back to a synchronous client write.
            var resets = members.compactMap { member -> OmniWMPhysicalSlideMove? in
                let id = UInt32(member.window.windowId)
                guard physicalMoveAttempts.contains(id) else { return nil }
                let origin = ScreenCoordinateSpace.toWindowServer(rect: member.original).origin
                return .init(window: id, target: origin, accepted: false)
            }
            if !resets.isEmpty { transport.submit(&resets) }
            let observed = resets.isEmpty ? [:] : SkyLight.shared.getWindowBounds(resets.map(\.window))
            let submitted = Dictionary(uniqueKeysWithValues: resets.filter(\.accepted).map { ($0.window, $0.target) })
            for member in members where physicallyMoved.contains(UInt32(member.window.windowId)) {
                let id = UInt32(member.window.windowId)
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
        let unresolved = ownedWindows.filter { !omniwm_dock_slide_restore_translation($0) }
        ownedWindows.removeAll()
        if !keepingIncomingPlacement {
            for member in members where !member.incoming && heldOffscreen.contains(member.token) {
                nativeParks?.reveal(member.token)
            }
        }
        return unresolved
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
