// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import OmniWMIPC

@MainActor @Observable
final class WMController {
    var isEnabled: Bool = true
    var hotkeysEnabled: Bool = true
    private(set) var desiredEnabled: Bool = true
    private(set) var desiredHotkeysEnabled: Bool = true
    private(set) var accessibilityPermissionGranted = AccessibilityPermissionMonitor.shared.isGranted
    private(set) var focusFollowsMouseEnabled: Bool = false
    private(set) var moveMouseToFocusedWindowEnabled: Bool = false
    private(set) var displaySpacesMode: DisplaySpacesMode = .enabled
    private var displaySpacesAlertShown = false
    var pendingCrashReport: FatalCapture.PendingCrashReport?
    var diagnosticsIssues: [DiagnosticsIssue] = []

    @ObservationIgnored let desktopThemes = DesktopThemeCoordinator()
    let settings: SettingsStore
    @ObservationIgnored
    private var appliedBorderLayoutConfig: BorderLayoutConfig
    let workspaceManager: WorkspaceManager
    @ObservationIgnored
    let windowMarkRegistry = WindowMarkRegistry()
    let hotkeys = HotkeyCenter()
    private(set) var hotkeyRegistrationFailures: [HotkeyCommand: HotkeyRegistrationFailureReason] = [:]
    private(set) var systemHyperTriggerFailure: SystemHyperTriggerFailure?
    private(set) var windowSwitcherInputAvailable = false
    var keyboardModeKind = KeyboardModeKind.normal
    let secureInputMonitor = SecureInputMonitor()
    let secureInputIndicator = SecureInputIndicatorController()
    let lockScreenObserver = LockScreenObserver()
    @ObservationIgnored var lockScreenMedia: LockScreenMediaController?
    var isLockScreenActive: Bool = false {
        didSet {
            guard oldValue != isLockScreenActive else { return }
            // Overlap subscriptions during both handoffs so the adapter keeps its snapshot.
            if isLockScreenActive { lockScreenMedia?.setLocked(true) }
            workspaceBarManager.setShellLocked(isLockScreenActive)
            desktopThemes.refreshWallpaperPlayback()
            if !isLockScreenActive { lockScreenMedia?.setLocked(false) }
            publishPointerEdgeTopology()
            if isLockScreenActive {
                workspaceAutoNamingCoordinatorStorage?.suspend()
                windowSwitcherControllerStorage?.dismiss()
                hotkeys.cancelArmedKeyboardMode()
                layoutRefreshController.suspendForLockScreen()
                resetWorkspaceBarReveal()
                mouseEventHandler.handleInputSuppressionBegan()
            } else {
                layoutRefreshController.awaitPostUnlockTopologySample()
                if settings.workspaces.autoNameWorkspaces {
                    workspaceAutoNamingCoordinator.refreshAll()
                }
            }
        }
    }

    let axManager = AXManager()
    @ObservationIgnored
    private(set) lazy var shellAppWindowManager = ShellAppWindowManager(controller: self)
    @ObservationIgnored
    private(set) lazy var shellAppCatalog = ShellAppCatalog(
        configDirectory: settings.settingsFileURL.deletingLastPathComponent()
    )
    let traceCaptureCoordinator: RuntimeTraceCaptureCoordinator
    let appInfoCache = AppInfoCache()
    @ObservationIgnored
    private(set) lazy var resizeOverlay = ResizeOverlayController(
        currentFrame: { [weak self] in self?.axManager.lastAppliedFrame(for: $0.windowId) },
        monitorFrame: { [weak self] in self?.workspaceManager.monitor(for: $0)?.frame },
        icon: { [weak self] in self?.appInfoCache.info(for: $0.pid)?.icon },
        requestRelayout: { [weak self] in
            self?.layoutRefreshController.requestRelayout(reason: .staleLayoutPlan, affectedWorkspaceIds: [$0])
        }
    )
    @ObservationIgnored
    private(set) lazy var niriEdgePictures = makeEdgePictures()

    @ObservationIgnored
    let workspaceBarIconResolver: WorkspaceBarIconResolver
    var workspaceBarIconResolutionRevision: UInt64 = 0
    let eventIntake = EventIntake()
    let factResolver = FactResolver()
    let intentLedger = IntentLedger()
    let deadlineWheel = DeadlineWheel()
    @ObservationIgnored
    private(set) lazy var scratchpadStacking = ScratchpadStackingController(controller: self)
    @ObservationIgnored
    var scheduleScratchpadStackingContinuation: (@escaping @MainActor () -> Void) -> Void = { continuation in
        Task { @MainActor in
            await Task.yield()
            continuation()
        }
    }

    @ObservationIgnored
    private(set) lazy var eventInterpreter = EventInterpreter(controller: self)
    let focusPolicyEngine: FocusPolicyEngine
    let windowRuleEngine = WindowRuleEngine()

    @ObservationIgnored
    private(set) lazy var tabRailManager = TabRailManager(
        motionPolicy: motionPolicy, appInfoCache: appInfoCache, ownedWindowRegistry: ownedWindowRegistry
    )
    @ObservationIgnored
    lazy var nativeFullscreenPlaceholderManager: NativeFullscreenPlaceholderManager = {
        let manager = NativeFullscreenPlaceholderManager()
        manager.appInfoCache = appInfoCache
        manager.onActivate = { [weak self] originalToken in
            self?.activateNativeFullscreenPlaceholder(originalToken)
        }
        return manager
    }()

    @ObservationIgnored
    private(set) lazy var surfaceReconciler = SurfaceReconciler(controller: self)
    @ObservationIgnored
    private(set) lazy var workspaceBarManager: WorkspaceBarManager = .init(
        configDirectory: settings.settingsFileURL.deletingLastPathComponent(),
        motionPolicy: motionPolicy
    )
    @ObservationIgnored
    private var runtimeFrameJobCancellationSuppressionDepth: Int = 0
    @ObservationIgnored
    let floatDemotionTracker = FloatDemotionTracker()
    @ObservationIgnored
    var topBarMode: TopBarMode?
    var hiddenWorkspaceBarMonitorIds: Set<Monitor.ID> = []
    private(set) var immersiveWorkspaceIds: Set<WorkspaceDescriptor.ID> = []
    @ObservationIgnored
    var isWorkspaceBarRevealHeld = false
    @ObservationIgnored
    lazy var workspaceBarRevealMonitor: WorkspaceBarRevealMonitor = {
        let monitor = WorkspaceBarRevealMonitor()
        monitor.onRevealChanged = { [weak self] revealed in
            self?.setWorkspaceBarRevealHeld(revealed)
        }
        return monitor
    }()

    @ObservationIgnored
    let hiddenBarController: HiddenBarController
    @ObservationIgnored
    let appVolumeMixer: AppVolumeMixer
    @ObservationIgnored
    let mediaController = MediaController()
    @ObservationIgnored
    let calendarController = CalendarController()
    @ObservationIgnored
    private(set) lazy var quakeTerminalController: QuakeTerminalController = .init(
        settings: settings,
        motionPolicy: motionPolicy,
        captureRestoreTarget: { [weak self] in
            guard let self else { return nil }
            return self.captureQuakeTerminalRestoreTarget()
        },
        restoreFocusTarget: { [weak self] target in
            self?.restoreQuakeTerminalFocus(to: target)
        },
        focusedWindowScreenProvider: { [weak self] in
            self?.focusedManagedWindowScreenForQuakeTerminal()
        }
    )
    @ObservationIgnored
    var appliedQuakeTerminalSelection: QuakeTerminalProvider?
    @ObservationIgnored
    lazy var kittyQuickAccessTerminal: KittyQuickAccessTerminal = {
        let terminal = KittyQuickAccessTerminal(
            environment: .live,
            socketPath: KittyQuickAccessTerminal.defaultSocketPath(),
            context: { [weak self] in self?.kittyQuakeControlContext() }
        )
        terminal.onToggleFailure = { [weak self] problem in
            self?.presentQuakeTerminalFailure(
                title: String(localized: "Kitty Quake Terminal Unavailable"),
                message: problem.message
            )
        }
        return terminal
    }()

    @ObservationIgnored
    lazy var footQuickAccessTerminal: FootQuickAccessTerminal = {
        let terminal = FootQuickAccessTerminal(
            environment: .live,
            socketPath: FootQuickAccessTerminal.defaultSocketPath(),
            context: { [weak self] in self?.footQuakeControlContext() }
        )
        terminal.onToggleFailure = { [weak self] problem in
            self?.presentQuakeTerminalFailure(
                title: String(localized: "foot Quake Terminal Unavailable"),
                message: problem.message
            )
        }
        return terminal
    }()

    @ObservationIgnored let appTheming = AppThemingHost()
    @ObservationIgnored let desktopThemeSystemColors = DesktopThemeSystemColors()
    @ObservationIgnored
    lazy var commandPaletteController: CommandPaletteController = .init(motionPolicy: motionPolicy)
    @ObservationIgnored var windowSwitcherControllerStorage: WindowSwitcherController?
    var windowSwitcherController: WindowSwitcherController {
        if let windowSwitcherControllerStorage { return windowSwitcherControllerStorage }
        let switcher = WindowSwitcherController(controller: self)
        windowSwitcherControllerStorage = switcher
        return switcher
    }

    @ObservationIgnored
    private(set) lazy var sponsorsWindowController: SponsorsWindowController = .init(
        motionPolicy: motionPolicy,
        ownedWindowRegistry: ownedWindowRegistry
    )

    var isTransferringWindow: Bool = false

    @ObservationIgnored
    private(set) lazy var mouseEventHandler = MouseEventHandler(controller: self)
    @ObservationIgnored
    private(set) lazy var mouseWarpHandler = MouseWarpHandler(controller: self)
    let pointerEdgeBarrier = PointerEdgeBarrier()
    @ObservationIgnored
    private(set) lazy var axEventHandler = AXEventHandler(controller: self)
    @ObservationIgnored
    private(set) lazy var placementResolver = PlacementResolver(workspaceManager: workspaceManager)
    @ObservationIgnored
    private(set) lazy var spaceTracker = SpaceTracker(controller: self)
    @ObservationIgnored
    private(set) lazy var commandHandler = CommandHandler(controller: self)
    @ObservationIgnored
    private(set) lazy var workspaceNavigationHandler = WorkspaceNavigationHandler(controller: self)
    @ObservationIgnored
    private(set) lazy var layoutRefreshController = LayoutRefreshController(controller: self)
    var niriLayoutHandler: NiriLayoutHandler {
        layoutRefreshController.niriHandler
    }

    var dwindleLayoutHandler: DwindleLayoutHandler {
        layoutRefreshController.dwindleHandler
    }

    @ObservationIgnored
    private(set) lazy var serviceLifecycleManager = ServiceLifecycleManager(controller: self)
    @ObservationIgnored
    private(set) var windowActionHandlerStorage: WindowActionHandler?
    var windowActionHandler: WindowActionHandler {
        if let windowActionHandlerStorage {
            return windowActionHandlerStorage
        }
        let handler = WindowActionHandler(controller: self)
        windowActionHandlerStorage = handler
        return handler
    }

    @ObservationIgnored var workspaceAutoNamingCoordinatorStorage: WorkspaceAutoNamingCoordinator?
    var workspaceAutoNamingCoordinator: WorkspaceAutoNamingCoordinator {
        if let workspaceAutoNamingCoordinatorStorage {
            return workspaceAutoNamingCoordinatorStorage
        }
        let coordinator = WorkspaceAutoNamingCoordinator(controller: self)
        workspaceAutoNamingCoordinatorStorage = coordinator
        return coordinator
    }

    @ObservationIgnored
    lazy var clipboardHistoryService = ClipboardHistoryService(configuration: clipboardHistoryConfiguration())
    @ObservationIgnored
    private(set) lazy var focusNotificationDispatcher = FocusNotificationDispatcher(controller: self)
    @ObservationIgnored
    var hasStartedServices = false
    @ObservationIgnored
    private(set) var isMouseWarpPolicyEnabled = false
    @ObservationIgnored
    let ownedWindowRegistry: OwnedWindowRegistry
    @ObservationIgnored
    let columnModeToast: ColumnModeToastController
    let keyboardModeIndicator: KeyboardModeIndicatorController
    @ObservationIgnored
    var warpMouseCursorPosition: (CGPoint) -> Void = { CGWarpMouseCursorPosition($0) }
    @ObservationIgnored
    var currentMouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    @ObservationIgnored
    var windowDispositionEvaluationForTests: ((WindowToken) -> WindowDecisionEvaluation?)?
    @ObservationIgnored
    weak var ipcApplicationBridge: IPCApplicationBridge?

    let animationClock = AnimationClock()
    let motionPolicy: MotionPolicy
    let diagnosticsDirectory: URL
    private let clipboardHistoryDirectory: URL
    let windowFocusOperations: WindowFocusOperations
    weak var statusBarController: StatusBarController?
    @ObservationIgnored
    var effectiveAppearanceObserver: NSKeyValueObservation?
    @ObservationIgnored
    var borderUsesDarkAppearance = false
    private(set) var desktopBorderThemeName: String?
    private(set) var desktopBorderGradient: BorderGradient?
    @ObservationIgnored var cachedMonitorLayout: MonitorLayoutCacheEntry?
    @ObservationIgnored var cachedInnerGap: InnerGapCacheEntry?
    @ObservationIgnored var cachedBorderConfig: BorderConfigCacheEntry?

    init(
        settings: SettingsStore,
        hiddenBarController: HiddenBarController? = nil,
        clipboardHistoryDirectory: URL = OmniWMStoragePaths.live.stateDirectory,
        diagnosticsDirectory: URL = OmniWMStoragePaths.live.diagnosticsDirectory,
        windowFocusOperations: WindowFocusOperations = .live,
        ownedWindowRegistry: OwnedWindowRegistry = .shared,
        workspaceBarIconResolver: WorkspaceBarIconResolver? = nil
    ) {
        self.settings = settings
        appliedBorderLayoutConfig = BorderLayoutConfig(
            enabled: settings.borders.enabled,
            width: CGFloat(settings.borders.width)
        )
        self.workspaceBarIconResolver = workspaceBarIconResolver
            ?? WorkspaceBarIconResolver(settingsFileURL: settings.settingsFileURL)
        motionPolicy = MotionPolicy(
            animationsEnabled: settings.animationsEnabled,
            animationSpeed: settings.animationSpeed
        )
        self.hiddenBarController = hiddenBarController ?? HiddenBarController(settings: settings)
        appVolumeMixer = AppVolumeMixer(settings: settings)
        self.clipboardHistoryDirectory = clipboardHistoryDirectory
        self.diagnosticsDirectory = diagnosticsDirectory
        traceCaptureCoordinator = RuntimeTraceCaptureCoordinator(diagnosticsDirectory: diagnosticsDirectory)
        self.windowFocusOperations = windowFocusOperations
        self.ownedWindowRegistry = ownedWindowRegistry
        columnModeToast = ColumnModeToastController(ownedWindowRegistry: ownedWindowRegistry)
        keyboardModeIndicator = KeyboardModeIndicatorController(ownedWindowRegistry: ownedWindowRegistry)
        workspaceManager = WorkspaceManager(settings: settings)
        focusPolicyEngine = FocusPolicyEngine()
        if self.workspaceBarIconResolver.synchronize(
            overrides: settings.workspaceBar.iconOverrides
        ) {
            workspaceBarIconResolutionRevision = 1
        }
        configureInputRouting()
        configureMotionCallbacks()
        configureSurfaceCallbacks()
        configureWorldCallbacks()
        configureFocusAndMenuCallbacks()
        installEffectiveAppearanceObserver()
    }
}

extension WMController {
    var isHyperTriggerActive: Bool {
        hotkeys.isHyperTriggerActive
    }

    private struct BorderLayoutConfig: Equatable {
        let enabled: Bool
        let width: CGFloat

        func clearance(scale: CGFloat) -> CGFloat {
            BorderConfig.layoutClearance(enabled: enabled, width: width, scale: scale)
        }
    }

    func setEnabled(_ enabled: Bool) {
        desiredEnabled = enabled
        if enabled {
            serviceLifecycleManager.start()
        } else {
            serviceLifecycleManager.stopRestoringWindows()
        }
        reconcileEnabledAndHotkeysState()
    }

    func setHotkeysEnabled(_ enabled: Bool) {
        desiredHotkeysEnabled = enabled
        reconcileEnabledAndHotkeysState()
    }

    func updateAccessibilityPermissionGranted(_ granted: Bool) {
        accessibilityPermissionGranted = granted
        reconcileEnabledAndHotkeysState()
    }

    func updateDisplaySpacesMode(_ mode: DisplaySpacesMode) {
        guard displaySpacesMode != mode else { return }
        displaySpacesMode = mode
        if mode == .disabled, !displaySpacesAlertShown {
            displaySpacesAlertShown = true
            presentSeparateSpacesAlert()
        }
    }

    func reconcileEnabledAndHotkeysState() {
        isEnabled = desiredEnabled && accessibilityPermissionGranted
            && !serviceLifecycleManager.isStoppingForUser && !serviceLifecycleManager.quitRequested
        if hasStartedServices {
            mouseEventHandler.syncTapFilterSnapshot()
            serviceLifecycleManager.reconcileNativeNavigationGestures()
        }

        let shouldEnableHotkeys = desiredHotkeysEnabled
            && isEnabled
            && hasStartedServices
        hotkeysEnabled = shouldEnableHotkeys
        if shouldEnableHotkeys {
            hotkeys.start()
        } else {
            hotkeys.stop()
        }
        refreshHotkeyPresentation()
    }

    func updateDesktopThemeBorder(name: String?, gradient: BorderGradient?) {
        desktopBorderThemeName = gradient == nil ? nil : name
        guard desktopBorderGradient != gradient else { return }
        desktopBorderGradient = gradient
        cachedBorderConfig = nil
        surfaceReconciler.noteBorderChanged()
        updateOverviewSettings()
    }

    func borderSettingsChanged() {
        let current = BorderLayoutConfig(
            enabled: settings.borders.enabled,
            width: CGFloat(settings.borders.width)
        )
        if !current.enabled {
            surfaceReconciler.cleanupBorder()
        }
        let previous = appliedBorderLayoutConfig
        appliedBorderLayoutConfig = current
        let clearanceChanged = workspaceManager.monitors.contains { monitor in
            let scale = backingScaleFactor(for: monitor)
            return previous.clearance(scale: scale) != current.clearance(scale: scale)
        }
        if clearanceChanged {
            workspaceManager.invalidateAllLayouts()
            layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
            surfaceReconciler.noteWorldChanged()
        } else {
            surfaceReconciler.noteBorderChanged()
        }
        updateOverviewSettings()
    }

    func setFocusFollowsMouse(_ enabled: Bool) {
        focusFollowsMouseEnabled = enabled
        mouseEventHandler.reconcileMouseMoveSubscription()
        surfaceReconciler.noteWorldChanged()
        guard !enabled,
              let request = intentLedger.activeManagedRequest,
              request.origin == .focusFollowsMouse
        else {
            return
        }
        cancelManagedFocusRequestAndRestoreSource(request)
    }

    func setMoveMouseToFocusedWindow(_ enabled: Bool) {
        moveMouseToFocusedWindowEnabled = enabled
        if !enabled { mouseWarpHandler.cancelFocusAnimation() }
    }

    func toggleImmersiveMode() -> Bool {
        guard let monitor = monitorForInteraction(), let workspace = desktopWorkspace(on: monitor) else { return false }
        immersiveWorkspaceIds.formSymmetricDifference([workspace.id])
        workspaceManager.invalidateNiriCachedPrimarySpans(for: workspace.id)
        layoutRefreshController.requestLayoutCommandRelayout(affectedWorkspaceIds: [workspace.id])
        surfaceReconciler.noteWorldChanged()
        return true
    }

    func refreshHotkeyFailureSnapshots() {
        hotkeyRegistrationFailures = hotkeys.registrationFailures
        systemHyperTriggerFailure = hotkeys.systemHyperTriggerFailure
        windowSwitcherInputAvailable = hotkeys.isWindowSwitcherAvailable
    }

    func handleRuntimeInvalidation(
        workspaceId: WorkspaceDescriptor.ID?,
        domains: InvalidationDomain,
        surfaceScope: SessionSurfaceInvalidationScope
    ) {
        pruneEdgePictures()
        layoutRefreshController.workspaceSwipe.handleInvalidation(workspaceId: workspaceId, domains: domains)
        surfaceReconciler.noteInvalidation(surfaceScope)
        if surfaceScope == .full, settings.workspaces.autoNameWorkspaces,
           domains.contains(.workspace) || domains.contains(.focus)
        {
            workspaceAutoNamingCoordinator.workspaceChanged(workspaceId)
        }
        guard domains.contains(.workspace) || domains.contains(.fullscreen) else { return }
        guard runtimeFrameJobCancellationSuppressionDepth == 0 else { return }
        cancelPendingFrameJobsForInvalidation(workspaceId: workspaceId)
    }

    func withRuntimeFrameJobCancellationSuppressed<T>(_ body: () throws -> T) rethrows -> T {
        runtimeFrameJobCancellationSuppressionDepth += 1
        defer { runtimeFrameJobCancellationSuppressionDepth -= 1 }
        return try body()
    }

    #if DEBUG
        func testFloatingSpawnMonitorId(pid: pid_t) -> Monitor.ID? {
            placementResolver.floatingSpawnMonitorId(pid: pid)
        }
    #endif

    func clipboardHistoryConfiguration() -> ClipboardHistoryConfiguration {
        ClipboardHistoryConfiguration(
            isEnabled: settings.clipboard.historyEnabled,
            maxItems: settings.clipboard.maxItems,
            maxItemBytes: settings.clipboard.maxItemBytes,
            maxTotalBytes: settings.clipboard.maxTotalBytes,
            storageDirectory: clipboardHistoryDirectory,
            ignoredTypes: settings.clipboard.ignoredTypes
        )
    }

    @discardableResult
    func syncMouseWarpPolicy(for monitors: [Monitor]? = nil) -> Bool {
        let effectiveMonitors = monitors ?? workspaceManager.monitors
        let shouldEnable = shouldUseMouseWarp(for: effectiveMonitors)
        publishPointerEdgeTopology()
        mouseEventHandler.reconcileMouseMoveSubscription()
        guard shouldEnable != isMouseWarpPolicyEnabled else {
            return shouldEnable
        }
        if shouldEnable {
            mouseWarpHandler.setup()
        } else {
            mouseWarpHandler.cleanup()
        }

        isMouseWarpPolicyEnabled = shouldEnable
        return shouldEnable
    }

    func resetMouseWarpPolicy() {
        pointerEdgeBarrier.stop()
        mouseWarpHandler.cleanup()
        isMouseWarpPolicyEnabled = false
    }
}
