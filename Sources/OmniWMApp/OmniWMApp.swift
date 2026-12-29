// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWM
import SwiftUI

@main
enum OmniWMEntry {
    @MainActor
    static func main() {
        DesktopScaleWorker.runIfRequested(
            executable: Bundle.main.executableURL?.path ?? CommandLine.arguments[0],
            arguments: Array(CommandLine.arguments.dropFirst())
        )
        OmniWMApp.main()
    }
}

struct OmniWMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var bootstrap: AppBootstrapState

    init() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-bundled-resources"]) {
            let resources = Bundle.omniWMResources
            guard resources.bundleURL.deletingLastPathComponent().path == Bundle.main.resourceURL?.path,
                  resources.url(forResource: "ShellDefault", withExtension: nil) != nil,
                  resources.url(forResource: "omniwm-config.d", withExtension: "luau") != nil
            else {
                FileHandle.standardError.write(Data("OmniWM: packaged resources are missing\n".utf8))
                exit(EXIT_FAILURE)
            }
            exit(EXIT_SUCCESS)
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--setup-power-helper"]) {
            do {
                try PowerModeHelperSetup.run()
                exit(EXIT_SUCCESS)
            } catch {
                FileHandle.standardError.write(Data(("Power mode helper: " + String(describing: error) + "\n").utf8))
                exit(EXIT_FAILURE)
            }
        }
        FormattingLocale.pinEnglish()
        AppRelaunch.awaitPredecessor()
        let bootstrap = AppBootstrapState()
        _bootstrap = State(wrappedValue: bootstrap)
        AppDelegate.sharedBootstrap = bootstrap
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { bootstrap.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!bootstrap.isReady)
            }
        }
    }
}
