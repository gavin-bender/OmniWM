// SPDX-License-Identifier: GPL-2.0-only

import SwiftUI

struct StatusMenuDesktopScaleView: View {
    let scale: DesktopScale

    var body: some View {
        MenuSectionLabel(text: "ODYSSEY G95NC")
        ForEach(DesktopScale.Preset.allCases) { preset in
            MenuActionRow(
                icon: scale.preset == preset ? "checkmark" : "display",
                label: preset.menuLabel
            ) {
                scale.select(preset)
            }
            .disabled(scale.isChanging || scale.preset == preset)
            .accessibilityAddTraits(scale.preset == preset ? .isSelected : [])
        }
        if scale.hasSession {
            MenuDivider()
            MenuActionRow(icon: "arrow.uturn.backward", label: "Restore Native Display") {
                scale.restoreNative()
            }
            .disabled(scale.isChanging)
        }
        if scale.isChanging {
            MenuInfoRow(icon: "arrow.trianglehead.clockwise", label: "Changing display mode…")
        }
        if let message = scale.message {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
    }
}
