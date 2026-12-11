// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceAutoNamingTests: XCTestCase {
    func testPromptBuildingAndNameSanitization() {
        let snapshot = WorkspaceContentSnapshot(
            workspaceRawName: "1",
            windows: [
                WorkspaceWindowContent(appName: "Xcode", title: "WorkspaceAutoNamer.swift", isFocused: true),
                WorkspaceWindowContent(appName: "Safari", title: "Apple Developer\nDocumentation", isFocused: false)
            ]
        )

        XCTAssertEqual(
            WorkspaceAutoNamer.buildPrompt(for: snapshot),
            "[Focused] App: Xcode; Title: WorkspaceAutoNamer.swift\nApp: Safari; Title: Apple Developer Documentation"
        )

        XCTAssertEqual(WorkspaceAutoNamer.sanitizeGeneratedName("  \"Auth Fix\"  ", workspaceRawName: "1"), "Auth Fix")
        XCTAssertEqual(WorkspaceAutoNamer.sanitizeGeneratedName("Workspace 1: Swift Dev", workspaceRawName: "1"), "Swift Dev")
        XCTAssertEqual(WorkspaceAutoNamer.sanitizeGeneratedName("1 · Mail", workspaceRawName: "1"), "Mail")
        XCTAssertEqual(WorkspaceAutoNamer.sanitizeGeneratedName("Mail & Docs", workspaceRawName: "1"), "Mail & Docs")
        XCTAssertNil(WorkspaceAutoNamer.sanitizeGeneratedName("1", workspaceRawName: "1"))
        XCTAssertNil(WorkspaceAutoNamer.sanitizeGeneratedName("Line one\nLine two", workspaceRawName: "1"))
        XCTAssertNil(WorkspaceAutoNamer.sanitizeGeneratedName("Too many words in one label", workspaceRawName: "1"))
        XCTAssertNil(WorkspaceAutoNamer.sanitizeGeneratedName("Coding...", workspaceRawName: "1"))
        XCTAssertNil(WorkspaceAutoNamer.sanitizeGeneratedName("name@example.com", workspaceRawName: "1"))
    }

    func testDisplayNamesPreserveManualNamesAndRespectGlobalOptIn() {
        let settings = WorkspaceSettings()
        settings.configurations = [
            WorkspaceConfiguration(name: "1"),
            WorkspaceConfiguration(name: "2", displayName: "Mail")
        ]
        settings.automaticNames = ["1": "Auth Fix", "2": "Ignored Auto"]

        XCTAssertFalse(settings.autoNameWorkspaces)
        XCTAssertEqual(settings.displayName(for: "1"), "1")
        XCTAssertEqual(settings.displayName(for: "2"), "Mail")

        settings.autoNameWorkspaces = true
        XCTAssertEqual(settings.displayName(for: "1"), "Auth Fix")
        XCTAssertEqual(settings.displayName(for: "2"), "Mail")
        XCTAssertNil(settings.manualDisplayName(for: "1"))
        XCTAssertEqual(settings.manualDisplayName(for: "2"), "Mail")
    }

    func testBackgroundNamingUpdatesOnCachedTitleChangesAndClearsOnEmptyWorkspace() async throws {
        let fixture = try makeFixture()
        let controller = fixture.controller
        let token = addWindow(pid: 800_001, windowId: 800_101, to: fixture.ws1, controller: controller)
        let windowId = UInt32(token.windowId)
        AXWindowService.cacheObservedTitle("Working Draft", windowId: windowId)
        defer { AXWindowService.invalidateCachedTitle(windowId: windowId) }

        var snapshots: [WorkspaceContentSnapshot] = []
        let coordinator = installCoordinator(controller) { snapshot in
            snapshots.append(snapshot)
            return snapshot.windows.first?.title == "Working Draft" ? "Editing" : "Review"
        }

        controller.setAutoNameWorkspacesEnabled(true)
        try await waitUntil { controller.settings.workspaces.displayName(for: "1") == "Editing" }
        coordinator.refreshAll(immediate: true)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.windows.first?.title, "Working Draft")

        coordinator.windowTitleChanged(windowId: windowId, title: "Review Comments")
        try await waitUntil { controller.settings.workspaces.displayName(for: "1") == "Review" }
        XCTAssertEqual(snapshots.count, 2)

        _ = controller.workspaceManager.removeWindow(pid: token.pid, windowId: token.windowId)
        XCTAssertEqual(controller.settings.workspaces.displayName(for: "1"), "1")
    }

    func testExplicitReplacementRequiresOptInAndModelAndKeepsManualNameUntilSuccess() async throws {
        @MainActor
        final class Model {
            var isAvailable = false
            var result: String?
            var attempts = 0
        }

        let fixture = try makeFixture()
        let controller = fixture.controller
        _ = addWindow(pid: 800_002, windowId: 800_102, to: fixture.ws2, controller: controller)
        let model = Model()
        _ = installCoordinator(controller, isModelAvailable: { model.isAvailable }) { _ in
            model.attempts += 1
            return model.result
        }

        XCTAssertEqual(controller.setAutomaticWorkspaceName(forWorkspaceNamed: "2"), .ignoredDisabled)
        XCTAssertFalse(controller.settings.workspaces.autoNameWorkspaces)
        controller.setAutoNameWorkspacesEnabled(true)
        XCTAssertEqual(controller.setAutomaticWorkspaceName(forWorkspaceNamed: "2"), .ignoredDisabled)
        XCTAssertEqual(model.attempts, 0)
        XCTAssertEqual(controller.settings.workspaces.manualDisplayName(for: "2"), "Manual")

        model.isAvailable = true
        XCTAssertEqual(controller.setAutomaticWorkspaceName(forWorkspaceNamed: "2"), .executed)
        try await waitUntil { model.attempts == 1 }
        XCTAssertEqual(controller.settings.workspaces.manualDisplayName(for: "2"), "Manual")
        XCTAssertTrue(controller.settings.workspaces.automaticNames.isEmpty)

        model.result = "Mail & Docs"
        XCTAssertEqual(controller.setAutomaticWorkspaceName(forWorkspaceNamed: "2"), .executed)
        XCTAssertEqual(controller.settings.workspaces.manualDisplayName(for: "2"), "Manual")
        try await waitUntil { controller.settings.workspaces.displayName(for: "2") == "Mail & Docs" }
        XCTAssertNil(controller.settings.workspaces.manualDisplayName(for: "2"))
    }

    func testLockCancelsPendingManualReplacement() async throws {
        let fixture = try makeFixture()
        let controller = fixture.controller
        _ = addWindow(pid: 800_002, windowId: 800_102, to: fixture.ws2, controller: controller)
        var pendingResult: CheckedContinuation<String?, Never>?
        var completed = false
        _ = installCoordinator(controller) { _ in
            let value = await withCheckedContinuation { pendingResult = $0 }
            completed = true
            return value
        }

        controller.setAutoNameWorkspacesEnabled(true)
        XCTAssertEqual(controller.setAutomaticWorkspaceName(forWorkspaceNamed: "2"), .executed)
        try await waitUntil { pendingResult != nil }
        controller.isLockScreenActive = true
        pendingResult?.resume(returning: "Unwanted Result")

        try await waitUntil { completed }
        XCTAssertEqual(controller.settings.workspaces.manualDisplayName(for: "2"), "Manual")
        XCTAssertTrue(controller.settings.workspaces.automaticNames.isEmpty)
    }

    func testPersistedDisableClearsGeneratedNames() async throws {
        let fixture = try makeFixture()
        let controller = fixture.controller
        _ = addWindow(pid: 800_001, windowId: 800_101, to: fixture.ws1, controller: controller)
        _ = installCoordinator(controller) { _ in "Editing" }

        controller.setAutoNameWorkspacesEnabled(true)
        try await waitUntil { controller.settings.workspaces.displayName(for: "1") == "Editing" }

        var export = controller.settings.toExport()
        export.workspaceAutoNameWorkspaces = false
        controller.settings.applyExport(export)
        controller.applyPersistedSettings(controller.settings, startServices: false)

        XCTAssertTrue(controller.settings.workspaces.automaticNames.isEmpty)
        XCTAssertEqual(controller.settings.workspaces.displayName(for: "1"), "1")
        XCTAssertEqual(controller.settings.workspaces.displayName(for: "2"), "Manual")
    }

    private func installCoordinator(
        _ controller: WMController,
        isModelAvailable: @escaping @MainActor () -> Bool = { true },
        generateName: @escaping WorkspaceAutoNamingCoordinator.NameGenerator
    ) -> WorkspaceAutoNamingCoordinator {
        let coordinator = WorkspaceAutoNamingCoordinator(
            controller: controller,
            isModelAvailable: isModelAvailable,
            generateName: generateName,
            debounceDuration: .milliseconds(10)
        )
        controller.workspaceAutoNamingCoordinatorStorage = coordinator
        return coordinator
    }

    func testSettingsTOMLCodecRoundTripsAutoNameWorkspaces() throws {
        var export = SettingsExport.defaults()
        XCTAssertFalse(export.workspaceAutoNameWorkspaces)

        for enabled in [false, true] {
            export.workspaceAutoNameWorkspaces = enabled
            let data = try SettingsTOMLCodec.encode(export)
            XCTAssertEqual(try SettingsTOMLCodec.decode(data), export)
            XCTAssertFalse(
                SettingsTOMLCodec.unknownKeyPaths(in: data).contains("general.workspaceAutoNameWorkspaces")
            )
        }
    }

    private func makeFixture() throws -> (
        controller: WMController,
        ws1: WorkspaceDescriptor.ID,
        ws2: WorkspaceDescriptor.ID
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceAutoNamingTests-\(UUID().uuidString)", isDirectory: true)
        let monitor = Monitor(
            id: .init(displayId: 800_000),
            displayId: 800_000,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Main"
        )
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        settings.animationsEnabled = false
        settings.hotkeysEnabled = false
        settings.workspaceBar.enabled = false
        settings.island.enabled = false
        settings.workspaces.configurations = [
            WorkspaceConfiguration(name: "1", monitorAssignment: .specificDisplay(OutputId(from: monitor))),
            WorkspaceConfiguration(
                name: "2",
                displayName: "Manual",
                monitorAssignment: .specificDisplay(OutputId(from: monitor))
            )
        ]
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.workspaceManager.applySettings()
        controller.hasStartedServices = true

        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(named: "1"))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(named: "2"))
        return (controller, ws1, ws2)
    }

    private func addWindow(
        pid: pid_t,
        windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) -> WindowToken {
        controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
