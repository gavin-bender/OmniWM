// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices

struct MenuBarItemKey: Hashable, Sendable {
    let bundleID: String
    let ordinal: Int
}

struct MenuBarItemSemanticIdentity: Equatable, Hashable, Sendable {
    let identifier: String?
    let title: String?
    let accessibilityDescription: String?
    let help: String?
}

struct ResolvedMenuBarItem: Sendable {
    let key: MenuBarItemKey
    let pid: pid_t
    let bounds: CGRect
    let semanticIdentity: MenuBarItemSemanticIdentity?
    let hasMenu: Bool?

    init(
        key: MenuBarItemKey,
        pid: pid_t,
        bounds: CGRect,
        semanticIdentity: MenuBarItemSemanticIdentity? = nil,
        hasMenu: Bool? = nil
    ) {
        self.key = key
        self.pid = pid
        self.bounds = bounds
        self.semanticIdentity = semanticIdentity
        self.hasMenu = hasMenu
    }
}

struct MenuBarItemResolution: Sendable {
    let itemsByBundleID: [String: [ResolvedMenuBarItem]]

    static let empty = MenuBarItemResolution(itemsByBundleID: [:])

    var items: [ResolvedMenuBarItem] {
        itemsByBundleID.values.flatMap { $0 }
    }
}

struct MenuBarItemActivationCandidate: Sendable {
    let pid: pid_t
    let useAXPress: Bool
    var allowsClick = true
    var allowsUnpositioned = false
    var verifiesClickTarget = false
    var menuBarFrames: [CGRect] = []
}

enum MenuBarItemActivation: Sendable {
    case axPressed
    case clickFrame(CGRect)
    case unavailable
}

enum MenuBarItemLocator {
    static let messagingTimeoutSeconds: Float = 0.1
    private static let settlePollInterval: TimeInterval = 0.05
    private static let locateDeadline: Duration = .seconds(2)

    @MainActor
    static func menuTarget(
        matching target: ResolvedMenuBarItem,
        cachedItems: [ResolvedMenuBarItem],
        environment: MenuExtractorEnvironment,
        allowsChangingLabel: Bool = false
    ) throws -> AXUIElement? {
        let deadline = MenuAXDeadline(start: environment.now(), timeout: 0.25)
        let children = try extrasChildren(pid: target.pid, environment: environment, deadline: deadline)
        let names = ["AXIdentifier", "AXTitle", "AXDescription", "AXHelp"]
        var freshItems: [ResolvedMenuBarItem] = []
        freshItems.reserveCapacity(children.count)
        for (index, child) in children.enumerated() {
            let values = try environment.readAttributes(
                child, names as CFArray, deadline.remaining(at: environment.now())
            )
            let attributes = try MenuAXReader.decodeAttributeValues(names: names, values: values)
            var strings: [String: String] = [:]
            for (name, value) in attributes {
                guard let value = value as? String else { throw MenuExtractionError.invalidResponse }
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !normalized.isEmpty { strings[name] = normalized }
            }
            let identity = semanticIdentity(includesHelp: children.count > 1) { strings[$0] }
            freshItems.append(ResolvedMenuBarItem(
                key: MenuBarItemKey(bundleID: target.key.bundleID, ordinal: index),
                pid: target.pid, bounds: .zero, semanticIdentity: identity
            ))
        }
        guard let match = HiddenBarActivationPolicy.activationTarget(
            for: target.key, cachedItems: cachedItems, cachedIcons: [:],
            freshItems: freshItems, freshIcons: [:], allowsChangingLabel: allowsChangingLabel
        ) else { return nil }
        return children[match.key.ordinal]
    }

    static func resolveItems(
        candidates: [MenuBarAppCandidate],
        bundleIDs: Set<String>,
        allowEmptyBundleIDs: Set<String>,
        job: RunLoopJob
    ) throws -> MenuBarItemResolution {
        guard !bundleIDs.isEmpty else { return .empty }

        var resolved: [String: [ResolvedMenuBarItem]] = [:]
        let clock = ContinuousClock()
        var tracker = MenuBarItemSampleTracker(clock: clock, startedAt: clock.now)
        while resolved.count < bundleIDs.count {
            guard tracker.shouldContinue(at: clock.now) else { break }
            try job.checkCancellation()
            let agent = HostedItemIndex()
            for bundleID in bundleIDs where resolved[bundleID] == nil {
                try job.checkCancellation()
                if let items = try resolveStableItems(bundleID: bundleID, tracker: &tracker, sample: {
                    try itemSample(
                        candidates: candidates,
                        bundleID: bundleID,
                        allowEmpty: allowEmptyBundleIDs.contains(bundleID),
                        agent: agent,
                        job: job
                    )
                }) {
                    resolved[bundleID] = items
                }
            }
            if resolved.count < bundleIDs.count {
                Thread.sleep(forTimeInterval: settlePollInterval)
            }
        }
        let agent = HostedItemIndex()
        for bundleID in allowEmptyBundleIDs where resolved[bundleID] == nil {
            try job.checkCancellation()
            guard let pid = tracker.authoritativeEmptyPID(for: bundleID),
                  let sample = try itemSample(
                      candidates: candidates,
                      bundleID: bundleID,
                      allowEmpty: true,
                      agent: agent,
                      job: job
                  ),
                  sample.pid == pid, sample.items.isEmpty
            else { continue }
            resolved[bundleID] = []
        }
        return MenuBarItemResolution(itemsByBundleID: resolved)
    }

    static func listItems(candidates: [MenuBarAppCandidate], job: RunLoopJob) throws -> MenuBarItemResolution {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        let agent = HostedItemIndex()
        var resolved: [String: [ResolvedMenuBarItem]] = [:]
        let byBundle = Dictionary(grouping: candidates, by: \.bundleID)
        for candidate in candidates where byBundle[candidate.bundleID]?.count == 1 {
            try job.checkCancellation()
            guard clock.now < deadline else { break }
            guard let elements = itemElements(pid: candidate.pid, agent: agent, allowUnpositioned: true),
                  !elements.isEmpty else { continue }
            resolved[candidate.bundleID] = elements.enumerated().map { ordinal, item in
                ResolvedMenuBarItem(
                    key: MenuBarItemKey(bundleID: candidate.bundleID, ordinal: ordinal),
                    pid: candidate.pid,
                    bounds: item.frame,
                    semanticIdentity: semanticIdentity(of: item.element, includesHelp: elements.count > 1),
                    hasMenu: exposesMenu(item.element)
                )
            }
        }
        return MenuBarItemResolution(itemsByBundleID: resolved)
    }

    private static func exposesMenu(_ element: AXUIElement) -> Bool? {
        AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
        defer { AXUIElementSetMessagingTimeout(element, 0) }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        if result == .success, let children = value as? [AXUIElement] {
            for child in children {
                var role: CFTypeRef?
                guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role) == .success else {
                    return nil
                }
                if role as? String == kAXMenuRole as String { return true }
            }
        } else if result != .noValue, result != .attributeUnsupported {
            return nil
        }
        var menu: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, "AXMenu" as CFString, &menu) {
        case .success: return menu.flatMap(AXUIElement.from) != nil
        case .noValue, .attributeUnsupported: return false
        default: return nil
        }
    }

    private static func resolveStableItems(
        bundleID: String,
        tracker: inout MenuBarItemSampleTracker,
        sample takeSample: () throws -> (pid: pid_t, items: [MenuBarItemElement])?
    ) throws -> [ResolvedMenuBarItem]? {
        let attempt = tracker.beginAttempt(for: bundleID)
        guard let sample = try takeSample() else {
            tracker.discardSample(for: bundleID)
            return nil
        }
        let frames = sample.items.map(\.frame)
        guard tracker.recordSample(pid: sample.pid, frames: frames, for: bundleID, attempt: attempt) else {
            return nil
        }
        return sample.items.enumerated().map { ordinal, item in
            ResolvedMenuBarItem(
                key: MenuBarItemKey(bundleID: bundleID, ordinal: ordinal),
                pid: sample.pid,
                bounds: item.frame,
                semanticIdentity: semanticIdentity(of: item.element, includesHelp: sample.items.count > 1)
            )
        }
    }

    static func fallback(for candidate: MenuBarItemActivationCandidate, frame: CGRect) -> MenuBarItemActivation {
        candidate.allowsClick ? .clickFrame(frame) : .unavailable
    }

    static func activate(
        candidates: [MenuBarItemActivationCandidate],
        target: ResolvedMenuBarItem,
        job: RunLoopJob
    ) throws -> MenuBarItemActivation {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: locateDeadline)
        var previousFrames: [pid_t: CGRect] = [:]

        while clock.now < deadline {
            try job.checkCancellation()
            let agent = HostedItemIndex()
            for candidate in candidates where candidate.pid == target.pid {
                try job.checkCancellation()
                guard let elements = itemElements(
                          pid: candidate.pid, agent: agent, allowUnpositioned: candidate.allowsUnpositioned
                      ),
                      target.key.ordinal < elements.count
                else {
                    previousFrames.removeValue(forKey: candidate.pid)
                    continue
                }
                let item = elements[target.key.ordinal]
                guard candidate.verifiesClickTarget || item.frame == target.bounds else {
                    previousFrames.removeValue(forKey: candidate.pid)
                    continue
                }
                if item.frame == previousFrames[candidate.pid] {
                    try job.checkCancellation()
                    let identity = semanticIdentity(of: item.element, includesHelp: elements.count > 1)
                    let mutableLabel = candidate.verifiesClickTarget && elements.count == 1
                        && identity?.identifier == nil && target.semanticIdentity?.identifier == nil
                    guard identity == target.semanticIdentity || mutableLabel else { return .unavailable }
                    let verifiedClick = candidate.verifiesClickTarget && candidate.allowsClick
                        && !item.frame.isEmpty && candidate.menuBarFrames.contains { $0.contains(item.frame) }
                        && !HiddenBarClickForwarder.isCoveredByOwnWindow(item.frame.center) && hitsItem(item)
                    if verifiedClick { return .clickFrame(item.frame) }
                    if candidate.verifiesClickTarget, showMenu(of: item.element) { return .axPressed }
                    if candidate.verifiesClickTarget || usesAXPress(for: candidate, hosted: item.hosted) {
                        if performAXAction(
                            item.element,
                            "AXPress" as CFString,
                            noteKey: "hiddenBarAXPressFailed"
                        ) == .success {
                            return .axPressed
                        }
                    }
                    if candidate.verifiesClickTarget { return .unavailable }
                    return fallback(for: candidate, frame: item.frame, hosted: item.hosted)
                }
                previousFrames[candidate.pid] = item.frame
            }
            Thread.sleep(forTimeInterval: settlePollInterval)
        }
        return .unavailable
    }

    private static func showMenu(of element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
              let names = actions as? [String], names.contains(kAXShowMenuAction)
        else { return false }
        return performAXAction(element, kAXShowMenuAction as CFString, noteKey: "hiddenBarAXShowMenuFailed") == .success
    }

    private static func hitsItem(_ item: MenuBarItemElement) -> Bool {
        var element: AXUIElement?
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element
        ) == .success else { return false }
        for _ in 0 ..< 3 {
            guard let current = element else { return false }
            if CFEqual(current, item.element) { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let parent else { return false }
            element = AXUIElement.from(parent)
        }
        return false
    }

    private static func itemSample(
        candidates: [MenuBarAppCandidate],
        bundleID: String,
        allowEmpty: Bool,
        agent: HostedItemIndex,
        job: RunLoopJob
    ) throws -> (pid: pid_t, items: [MenuBarItemElement])? {
        var emptyPID: pid_t?
        for candidate in candidates where candidate.bundleID == bundleID {
            try job.checkCancellation()
            guard let items = itemElements(pid: candidate.pid, agent: agent) else { continue }
            if !items.isEmpty {
                return (candidate.pid, items)
            }
            if emptyPID == nil {
                emptyPID = candidate.pid
            }
        }
        guard allowEmpty, let emptyPID else { return nil }
        return (emptyPID, [])
    }

    struct MenuBarItemElement {
        let element: AXUIElement
        let frame: CGRect
        var hosted = false
    }

    private static func itemElements(
        pid: pid_t, agent: HostedItemIndex, allowUnpositioned: Bool = false
    ) -> [MenuBarItemElement]? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeoutSeconds)
        defer { AXUIElementSetMessagingTimeout(appElement, 0) }

        var extrasRef: CFTypeRef?
        let extrasResult = AXUIElementCopyAttributeValue(appElement, "AXExtrasMenuBar" as CFString, &extrasRef)
        if extrasResult == .noValue || extrasResult == .attributeUnsupported { return agent.items(for: pid) }
        guard extrasResult == .success,
              let extras = extrasRef, CFGetTypeID(extras) == AXUIElementGetTypeID()
        else { return nil }

        let extrasElement = unsafeDowncast(extras as AnyObject, to: AXUIElement.self)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(extrasElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return nil }

        var items: [MenuBarItemElement] = []
        items.reserveCapacity(children.count)
        for child in children {
            let frame = frame(of: child) ?? .zero
            guard allowUnpositioned || !frame.isEmpty else { return nil }
            items.append(MenuBarItemElement(
                element: child,
                frame: frame
            ))
        }
        return items.sorted { $0.frame.minX < $1.frame.minX }
    }

    private static func semanticIdentity(
        of element: AXUIElement,
        includesHelp: Bool
    ) -> MenuBarItemSemanticIdentity? {
        semanticIdentity(includesHelp: includesHelp) { stringAttribute($0, of: element) }
    }

    private static func semanticIdentity(
        includesHelp: Bool,
        read: (String) -> String?
    ) -> MenuBarItemSemanticIdentity? {
        if let identifier = read("AXIdentifier") {
            return MenuBarItemSemanticIdentity(
                identifier: identifier,
                title: nil,
                accessibilityDescription: nil,
                help: nil
            )
        }
        let identity = MenuBarItemSemanticIdentity(
            identifier: nil,
            title: read(kAXTitleAttribute),
            accessibilityDescription: read(kAXDescriptionAttribute),
            help: includesHelp ? read(kAXHelpAttribute) : nil
        )
        guard identity.identifier != nil || identity.title != nil
            || identity.accessibilityDescription != nil || identity.help != nil
        else { return nil }
        return identity
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success,
              let value = valueRef as? String
        else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &valueRef) == .success,
              let valueRef, CFGetTypeID(valueRef) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        let value = unsafeDowncast(valueRef as AnyObject, to: AXValue.self)
        guard AXValueGetValue(value, .cgRect, &rect) else { return nil }
        return rect
    }
}
