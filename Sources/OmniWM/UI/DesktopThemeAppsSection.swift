// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct DesktopThemeAppsSection: View {
    @Bindable var settings: AppThemingSettings
    let controller: WMController
    let showReview: (AppThemingReview) -> Void
    @State private var problem: String?
    @State private var copiedChatGPTVariant: String?

    private var apps: DesktopThemeApps {
        controller.appTheming.desktopApps
    }

    var body: some View {
        Section("Desktop theme apps") {
            ForEach(DesktopThemeApp.allCases) { app in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(app.name, isOn: Binding(
                        get: { settings.values[keyPath: app.setting].enabled },
                        set: { settings.values[keyPath: app.setting].enabled = $0 }
                    ))
                    description(app)
                    if settings.values[keyPath: app.setting].enabled {
                        Text(verbatim: apps
                            .status[app] ?? String(localized: "Choose a desktop theme to apply its colors."))
                            .foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                        if apps.selection != nil { actions(app) }
                        if app == .chatGPT, apps.canCopyChatGPTTheme, let copiedChatGPTVariant {
                            Text(verbatim: copiedChatGPTVariant).font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .alert("Desktop theme", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(verbatim: problem ?? "") }
        .onChange(of: apps.selection) { copiedChatGPTVariant = nil }
        .onChange(of: apps.canCopyChatGPTTheme) { copiedChatGPTVariant = nil }
    }

    @ViewBuilder private func description(_ app: DesktopThemeApp) -> some View {
        switch app {
        case .chatGPT:
            SettingsCaption(
                localized: "Picking a theme saves both palettes for ChatGPT’s next launch. Apply to Open ChatGPT briefly opens Appearance to recolor the current window."
            )
        case .appleTerminal:
            SettingsCaption(
                localized: "Updates background, text and cursor colors in the OmniWM Desktop profile and tabs using it. Allow Automation when macOS asks."
            )
        case .iTerm2:
            SettingsCaption(
                localized: "Select OmniWM Desktop from iTerm2’s Profiles menu once. iTerm2 watches the generated Dynamic Profile for changes."
            )
            Text(verbatim: DesktopTerminalProfile.iTermPath).font(.caption.monospaced()).textSelection(.enabled)
        case .vsCode, .cursor, .antigravity:
            SettingsCaption(
                localized: "Updates the editor, syntax highlighting, and workbench when you pick a desktop theme."
            )
            if let path = app.editorSettingsPath {
                Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func actions(_ app: DesktopThemeApp) -> some View {
        HStack {
            if app == .chatGPT {
                if apps.canApplyToOpenChatGPT {
                    Button("Apply to Open ChatGPT") { apps.applyToOpenChatGPT() }
                } else if !apps.canCopyChatGPTTheme, !apps.chatGPTConflict {
                    Button("Save Theme") { apps.apply(.chatGPT) }
                }
            } else {
                Button("Apply") { apps.apply(app) }
            }
            if app == .chatGPT, apps.canCopyChatGPTTheme {
                Menu("Copy Theme for ChatGPT") {
                    Button("Copy Light Theme") { copyChatGPTTheme(dark: false) }
                    Button("Copy Dark Theme") { copyChatGPTTheme(dark: true) }
                } primaryAction: {
                    if let selection = apps.selection { copyChatGPTTheme(dark: selection.dark) }
                }
            }
            if app == .chatGPT, apps.canRelaunchChatGPT {
                Button("Relaunch ChatGPT") {
                    Task {
                        do { try await apps.relaunchChatGPT() }
                        catch { problem = error.localizedDescription }
                    }
                }
            }
            if apps.fileConflicts.contains(app) {
                Button("Review and Replace…") {
                    do { if let review = try apps.fileReview(app) { showReview(review) } }
                    catch { problem = error.localizedDescription }
                }
            }
            if (app == .appleTerminal && apps.terminalConflict) || (app == .chatGPT && apps.chatGPTConflict) {
                Button("Use OmniWM Colors") { apps.adoptColors(app) }
            }
        }
    }

    private func copyChatGPTTheme(dark: Bool) {
        do {
            let text = try apps.chatGPTImportText(dark: dark)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                copiedChatGPTVariant = nil
                problem = String(localized: "Could not copy the theme to the clipboard.")
                return
            }
            copiedChatGPTVariant = dark
                ?
                String(
                    localized: "Dark theme copied. In ChatGPT Settings → Appearance, choose Import for the dark theme and paste."
                )
                :
                String(
                    localized: "Light theme copied. In ChatGPT Settings → Appearance, choose Import for the light theme and paste."
                )
        } catch {
            copiedChatGPTVariant = nil
            problem = error.localizedDescription
        }
    }
}
