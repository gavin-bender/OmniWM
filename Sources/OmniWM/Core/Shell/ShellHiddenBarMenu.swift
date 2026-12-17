// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMScriptHost

@MainActor
final class ShellHiddenBarMenu {
    let popout: ShellPopout

    private weak var parent: ShellPopout?
    private let onSelect: (String) -> Void
    private let onNetworkApprovals: ([ShellNetworkApproval]) -> Void
    private let onProviderApprovals: ([ShellProviderApproval]) -> Void
    private let onFailure: () -> Void
    private let available: CGSize
    private var page: HiddenBarMenuPage
    private var text = ShellTextStore()
    private var epoch: Int?
    private var mailbox: AsyncStream<ShellWidgetMessage>.Continuation?
    private var worker: Task<Void, Never>?
    private var package: ShellWidgetPackage?
    var tracePackage: ShellWidgetPackage? {
        package
    }

    private var keyMonitor: Any?
    private var closed = false

    init(
        page: HiddenBarMenuPage,
        anchor: ShellAnchor,
        parent: ShellPopout?,
        key: ShellBarKey,
        screen: NSScreen,
        resources: ShellResources,
        resourceStore: ShellResourceStore? = nil,
        source: ShellWidgetSource,
        directories: [URL],
        permissions: ShellNetworkPermissions = ShellNetworkPermissions(),
        onNetworkApprovals: @escaping ([ShellNetworkApproval]) -> Void = { _ in },
        onProviderApprovals: @escaping ([ShellProviderApproval]) -> Void = { _ in },
        onSelect: @escaping (String) -> Void,
        onFailure: @escaping () -> Void,
        onDismiss: (@MainActor @Sendable () -> Void)? = nil,
        onCompanionDismiss: (@MainActor () -> Void)? = nil,
        anchorSource: ShellAnchorSource? = nil
    ) {
        self.page = page
        self.parent = parent
        self.onSelect = onSelect
        self.onNetworkApprovals = onNetworkApprovals
        self.onProviderApprovals = onProviderApprovals
        self.onFailure = onFailure
        let anchor = ShellAnchor(frame: anchor.frame, level: anchor.level)
        let visible = screen.visibleFrame
        let below = PopupAttachment(sourceFrame: anchor.frame, edge: .below).availableSize(in: visible)
        let above = PopupAttachment(sourceFrame: anchor.frame, edge: .above).availableSize(in: visible)
        let width = onCompanionDismiss == nil ? below.width : min(252, below.width)
        let dropdown = onCompanionDismiss.map { _ in Self.dropdownAttachment(to: anchor.frame, in: visible) }
        available = CGSize(
            width: width,
            height: dropdown?.availableSize(in: visible).height ?? max(below.height, above.height)
        )
        popout = ShellPopout(
            widget: "hidden-bar-menu",
            key: key,
            anchor: anchor,
            source: anchorSource,
            screen: screen,
            resources: resources,
            directories: directories,
            tracksDismissal: onDismiss != nil,
            fitsAroundAnchor: true,
            dropdownEdge: dropdown?.edge,
            onDropdownAnchorLost: onCompanionDismiss,
            onDismiss: onDismiss ?? {}
        )
        popout.surface.focusAxis = .vertical
        popout.surface.onAction = { [weak self] click in
            guard let self, !closed else { return }
            perform(click)
        }
        let outbox = ShellWidgetOutbox { [weak self] batch in
            self?.receive(batch)
        }
        let package = ShellWidgetPackage(
            name: popout.widget,
            generation: 0,
            outbox: outbox,
            permissions: permissions,
            resourceStore: resourceStore,
            retireResourceImages: { [images = resources.resourceImages] owner in await images?.retire(owner) }
        )
        self.package = package
        let mailbox = startWorker(package, source: source)
        update(page: page)
        mailbox.yield(.bars([key: ShellBarData()]))
        mailbox.yield(.popout(key, true))
        let onEscape: (() -> Void)? = onCompanionDismiss.map { dismiss in
            { [weak self] in
                if let self, let back = self.page.backID { self.onSelect(back) }
                else { dismiss() }
            }
        }
        parent?.setCompanion(popout, onEscape: onEscape)
        installInteractionMonitor(anchor: anchor.frame, source: anchorSource, onDismiss: onCompanionDismiss)
    }

    static func dropdownAttachment(to icon: CGRect, in visible: CGRect) -> PopupAttachment {
        let below = PopupAttachment(sourceFrame: icon, edge: .below)
        let above = PopupAttachment(sourceFrame: icon, edge: .above)
        let roomBelow = below.availableSize(in: visible).height
        return roomBelow >= 128 || roomBelow >= above.availableSize(in: visible).height ? below : above
    }

    private func startWorker(
        _ package: ShellWidgetPackage, source: ShellWidgetSource
    ) -> AsyncStream<ShellWidgetMessage>.Continuation {
        let retiring = Array(ShellWidgetHost.retiringTasks.values)
        let (messages, mailbox) = AsyncStream.makeStream(of: ShellWidgetMessage.self)
        package.capture.attach(mailbox)
        ShellWidgetHost.joinTraceCapture(package)
        package.services.attachWake { mailbox.yield(.services) }
        package.providerInbox.attachWake { mailbox.yield(.providers) }
        package.resourceInbox.attachWake { mailbox.yield(.resources) }
        self.mailbox = mailbox
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            for task in retiring { await task.value }
            guard !Task.isCancelled else { await package.close()
                return
            }
            if await package.load(source) != nil {
                await self?.fail()
            } else {
                for await message in messages {
                    guard !Task.isCancelled else { break }
                    await package.receive(message)
                }
            }
            await package.close()
        }
        return mailbox
    }

    isolated deinit {
        close()
    }

    func update(page: HiddenBarMenuPage) {
        guard !closed else { return }
        self.page = page
        var data = ShellWidgetData()
        data.hiddenBar.menu = page
        data.hiddenBar.maxWidth = Double(available.width)
        data.hiddenBar.maxHeight = Double(available.height)
        mailbox?.yield(.update(data))
    }

    func permissionsChanged() {
        mailbox?.yield(.permissions)
    }

    func close() {
        guard !closed else { return }
        closed = true
        ShellWidgetHost.retireTraceCapture(package)
        mailbox?.finish()
        mailbox = nil
        worker?.cancel()
        worker = nil
        ShellWidgetHost.close(package)
        package = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        parent?.setCompanion(nil)
        popout.surface.onAction = nil
        popout.close(animated: false)
    }

    private func perform(_ click: ShellClick) {
        guard click.action & OMNI_ACTION_HANDLER != 0 else {
            select(text.string(click.action))
            return
        }
        var event = click.event
        let id = ShellInvocation.next()
        event.invocationID = id
        event.sourceID = popout.surface.sourceID
        if let token = event.trackingToken { popout.surface.bindGestureInvocation(trackToken: token, invocationID: id) }
        var enqueued = false
        defer { if !enqueued { popout.surface.acknowledgeGesture(through: id) } }
        guard let package, let mailbox else { return }
        let sequence = click.sequence ?? popout.surface.sequence
        if event.isGesture {
            let gesture = ShellGestureBox.Gesture(
                bar: popout.key,
                view: .popout,
                action: click.action,
                sequence: sequence,
                event: event
            )
            if let pending = package.gestures.post(gesture) {
                if case .enqueued = mailbox.yield(.gesture(pending)) { enqueued = true }
            } else { enqueued = true }
        } else {
            package.gestures.seal()
            if case .enqueued = mailbox.yield(.invoke(
                popout.key,
                .popout,
                action: click.action,
                sequence: sequence,
                event: event
            )) {
                enqueued = true
            }
        }
    }

    private func receive(_ batch: [String: ShellWidgetDelivery]) {
        guard !closed, let delivery = batch[popout.widget] else { return }
        if !delivery.networkApprovals.isEmpty { onNetworkApprovals(delivery.networkApprovals) }
        if !delivery.providerApprovals.isEmpty { onProviderApprovals(delivery.providerApprovals) }
        guard delivery.failure == nil else {
            fail()
            return
        }
        let key = ShellTreeKey(bar: popout.key, view: .popout)
        let acknowledgement = delivery.acknowledgements[key]?.invocationID ?? 0
        guard !delivery.trees.isEmpty else {
            popout.surface.acknowledgeGesture(through: acknowledgement)
            return
        }
        if epoch != delivery.epoch {
            epoch = delivery.epoch
            text = ShellTextStore()
            popout.surface.reset(text: text)
        }
        text.ingest(delivery.strings, count: delivery.stringCount)
        if let tree = delivery.trees[key] {
            popout.surface.sequence = tree.sequence
            if !popout.apply(tree.nodes, text: text, gestureAcknowledgement: acknowledgement) { fail() }
        } else {
            popout.surface.acknowledgeGesture(through: acknowledgement)
        }
    }

    private func select(_ command: String) {
        let prefix = "hidden-bar-menu "
        guard command.hasPrefix(prefix) else { return }
        let id = String(command.dropFirst(prefix.count))
        guard id == page.backID || page.rows.contains(where: { $0.id == id && $0.enabled && !$0.separator }) else {
            return
        }
        onSelect(id)
    }

    private func installInteractionMonitor(anchor: CGRect, source: ShellAnchorSource?, onDismiss: (() -> Void)?) {
        let events: NSEvent.EventTypeMask = onDismiss == nil
            ? .keyDown : [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            if event.type != .keyDown {
                let icon = source.flatMap { $0.surface?.liveAnchor(of: $0.element)?.frame } ?? anchor
                if let parent = self?.parent, event.window === parent.panel,
                   event.type == .scrollWheel || !icon.contains(parent.panel.convertPoint(toScreen: event.locationInWindow))
                {
                    onDismiss?()
                }
                return event
            }
            guard let self, let parent, !closed, popout.panel.isVisible, parent.panel.isKeyWindow,
                  !parent.surface.hasFocusedTextInput, !popout.surface.hasFocusedTextInput,
                  popout.surface.handleKey(event.keyCode, shift: event.modifierFlags.contains(.shift))
            else { return event }
            return nil
        }
    }

    private func fail() {
        guard !closed else { return }
        close()
        onFailure()
    }
}
