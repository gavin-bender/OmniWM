// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct AppearanceSettingsPage: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @Bindable var windowCornerPreferences: GlobalWindowCornerPreferences
    @Environment(SettingsNavigationModel.self) private var navigation

    private var selection: Binding<String> {
        Binding(get: { navigation.route.tab ?? "app" }, set: { navigation.selectTab($0) })
    }

    var body: some View {
        SettingsTabs(selection: selection, tabs: [("App & Motion", "app"), ("Window Borders", "borders")]) { tab in
            if tab == "borders" {
                BorderSettingsTab(settings: settings, controller: controller)
            } else {
                appAppearance
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }

    private var macOSIcons: some View {
        typealias Style = DesktopThemeSystemColorSettings.IconStyle
        return Section("macOS Icons, Widgets and Folders") {
            Picker("Icon style", selection: Binding(
                get: { settings.appTheming.values.systemColors.managedIconStyle },
                set: { settings.appTheming.values.systemColors.managedIconStyle = $0 }
            )) {
                Text("Managed by macOS").tag(nil as Style?)
                Text("Tinted").tag(Style.tinted as Style?)
                Text("Untinted").tag(Style.untinted as Style?)
            }
            .id("Icon style")
            SettingsCaption(
                "Tinted uses the selected desktop theme’s accent. Untinted uses light icons in Light mode and dark icons in Dark mode."
            )
            if settings.appTheming.values.systemColors.icons,
               case let .failed(message) = controller.desktopThemeSystemColors.results[.icons]
            {
                SettingsCaption(message)
            }
        }
    }

    private var appAppearance: some View {
        let animationsEnabled = Binding(
            get: { controller.motionPolicy.userAnimationsEnabled },
            set: { controller.setAnimationsEnabled($0) }
        )
        return Form {
            Section("Tabbed layout") {
                Picker("Tab bar position", selection: $settings.tabbedBar.position) {
                    Text("Top").tag(TabbedBarOptions.Position.top)
                    Text("Left").tag(TabbedBarOptions.Position.left)
                }
                .id("Tab bar position")
                Picker("Tab bar size", selection: $settings.tabbedBar.size) {
                    Text("Small").tag(TabbedBarOptions.Size.small)
                    Text("Medium").tag(TabbedBarOptions.Size.medium)
                    Text("Large").tag(TabbedBarOptions.Size.large)
                }
                .id("Tab bar size")
                Picker("Tab contents", selection: $settings.tabbedBar.content) {
                    Text("App icons and window titles").tag(TabbedBarOptions.Content.iconsAndTitles)
                    Text("App icons").tag(TabbedBarOptions.Content.icons)
                    Text("Window titles").tag(TabbedBarOptions.Content.titles)
                }
                .id("Tab contents")
            }
            .onChange(of: settings.tabbedBar) {
                controller.workspaceManager.invalidateAllLayouts()
                controller.layoutRefreshController.requestRelayout(reason: .layoutConfigChanged)
                controller.surfaceReconciler.noteWorldChanged()
            }
            Section("Appearance") {
                Picker("Tab Rails", selection: Binding(
                    get: { settings.tabRailMode },
                    set: { controller.setTabRailMode($0) }
                )) {
                    Text("Beside Windows").tag(TabRailMode.reserved)
                    Text("Over Windows").tag(TabRailMode.overlay)
                    Text("Hidden").tag(TabRailMode.hidden)
                }
                .id("Tab Rails")
                .settingsField(.appearanceTabRailMode)
                SettingsCaption(
                    "Over Windows and Hidden give grouped windows the rail’s width. Applies to Niri and Dwindle."
                )

                Toggle("Show app icons in tab rails", isOn: Binding(
                    get: { settings.tabRailAppIcons },
                    set: { controller.setTabRailAppIcons($0) }
                ))
                .id("Show app icons in tab rails")
                .disabled(settings.tabRailMode == .hidden)
                .settingsField(.appearanceTabRailAppIcons)
                SettingsCaption("Replaces compact markers with app icons. Applies to Niri and Dwindle.")

                Toggle("Enable Animations", isOn: animationsEnabled)
                    .id("Enable Animations")
                    .disabled(controller.motionPolicy.systemReducesMotion)
                    .settingsField(.generalAnimationsEnabled)
                SettingsCaption(
                    controller.motionPolicy.systemReducesMotion
                        ? "Off while macOS Reduce Motion is on."
                        : "Turns OmniWM-authored animations on or off live without relaunching."
                )

                Picker("Screen capture", selection: $settings.previewCaptureMode) {
                    Text("Wallpaper only").tag(PreviewCaptureMode.limited)
                    Text("Never").tag(PreviewCaptureMode.never)
                    Text("Live capture").tag(PreviewCaptureMode.continuous)
                }
                .id("Screen capture")
                SettingsCaption("Relaunch to apply. Wallpaper only samples the main wallpaper at launch and on palette scheme changes with existing permission. Never also skips that sample. Both use live parked windows where available and icons elsewhere. Live capture restores all screen-based previews.")

                Toggle("Capture-Free Workspace Swipes", isOn: Binding(
                    get: { settings.usesLiveWorkspaceSwipes },
                    set: { settings.captureFreeWorkspaceSwipes = $0 }
                ))
                    .id("Capture-Free Workspace Swipes")
                    .disabled(PreviewCaptureMode.requiresLiveSwipes)
                SettingsCaption(
                    "Drag to move live windows. Quick or repeated swipes switch on release. With a compatible yabai-sb Dock service, vertical swipes and horizontal column drags use the compositor."
                )

                Toggle("Slide Workspace Switches", isOn: $settings.slideWorkspaceSwitches)
                    .id("Slide Workspace Switches")
                    .disabled(!controller.motionPolicy.animationsEnabled)
                    .settingsField(.generalSlideWorkspaceSwitches)
                SettingsCaption(
                    "Animate workspace shortcuts using the same transition as a swipe. Enable Capture-Free Workspace Swipes to move live windows without Screen Recording."
                )

                Toggle("Slide switches from menu bar clicks", isOn: $settings.slideWorkspaceSwitchesFromMenuBar)
                    .id("Slide switches from menu bar clicks")
                    .disabled(!controller.motionPolicy.animationsEnabled)
                SettingsCaption(
                    "Animate workspace switches when you click a workspace or app icon in the menu bar."
                )

                Picker("Slide Direction", selection: $settings.workspaceSlideDirection) {
                    ForEach(WorkspaceSlideDirection.allCases) { direction in
                        Text(direction.displayName).tag(direction)
                    }
                }
                .id("Slide Direction")
                .disabled(!controller.motionPolicy.animationsEnabled || !settings.slideWorkspaceSwitches)
                .settingsField(.generalWorkspaceSlideDirection)
                SettingsCaption("Applies to the switches above. Trackpad swipes follow your fingers.")

                SettingsSliderRow(
                    field: .init(.generalAnimationSpeed),
                    label: "Tiling Animation Speed",
                    value: Binding(
                        get: { controller.motionPolicy.animationSpeed },
                        set: { controller.setAnimationSpeed($0) }
                    ),
                    range: AnimationSpeed.range,
                    step: 0.25,
                    valueText: "\(controller.motionPolicy.animationSpeed.formatted(.number.precision(.fractionLength(0 ... 2))))×",
                    resetAction: { controller.setAnimationSpeed(SettingsExport.defaults().animationSpeed) }
                )
                .id("Tiling Animation Speed")
                .disabled(!controller.motionPolicy.animationsEnabled)
                SettingsCaption(
                    "1× is the default. Higher values make window and workspace transitions faster."
                )

                AppWindowCornerSettings(preferences: windowCornerPreferences)
            }
            .id("Appearance")
            macOSIcons
        }
        .formStyle(.grouped)
    }
}
