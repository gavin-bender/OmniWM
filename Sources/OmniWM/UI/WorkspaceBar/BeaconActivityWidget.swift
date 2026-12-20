// SPDX-License-Identifier: GPL-2.0-only

import AppKit
import SwiftUI

/// Only compact, already formatted readings cross the helper boundary.
struct BeaconActivity: Decodable, Equatable {
    struct Choice: Decodable, Equatable, Identifiable {
        let id, label: String
    }

    struct Metric: Decodable, Equatable, Identifiable {
        let id, label, value: String
        let fraction: Double?
        let used: Double?
        let reset: String?
    }

    let displays: [UInt32]
    let expandedDisplay: UInt32?
    let kind, symbol, title, detail, value: String
    let choices: [Choice]
    let metrics: [Metric]
    let selected: String?
    let artwork: Data?
    let template: Bool?
    let playing: Bool?
    let fraction: Double?
    let provider: String?

    var metric: Metric? { metrics.first { $0.id == selected } }
}

@MainActor @Observable
final class BeaconActivityStore {
    var onExpansionChange: (() -> Void)?
    var current: BeaconActivity? {
        didSet {
            if oldValue?.expandedDisplay != current?.expandedDisplay { onExpansionChange?() }
        }
    }
    var theme = ShellTheme.native
}

/// stdout is a byte stream and can also contain diagnostics. A malformed or
/// oversized line must never prevent the next activity from being displayed.
struct BeaconActivityDecoder {
    private var line = Data()
    private var discard = false

    mutating func receive(_ bytes: Data) -> BeaconActivity? {
        var latest: BeaconActivity?
        for byte in bytes {
            if byte == 10 {
                if !discard, line.starts(with: "B1 ".utf8),
                   let frame = try? JSONDecoder().decode(BeaconActivity.self, from: line.dropFirst(3)) {
                    latest = frame
                }
                line.removeAll(keepingCapacity: true)
                discard = false
            } else if line.count < 65536 {
                line.append(byte)
            } else {
                discard = true
            }
        }
        return latest
    }
}

struct BeaconActivityWidget: View {
    let display: CGDirectDisplayID
    let activity: BeaconActivity
    let height: CGFloat
    let darkWallpaper: Bool?
    let theme: ShellTheme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false
    @State private var cover: NSImage?

    private var dark: Bool { darkWallpaper ?? (scheme == .dark) }
    private func color(_ role: ShellRole) -> Color {
        Color(nsColor: theme.resolvedColor(role, dark: dark))
    }

    private func tint(_ used: Double?) -> Color {
        if let used, used >= 0.95 { return .red }
        if let used, used >= 0.8 { return .orange }
        switch activity.provider {
        case "codex": return dark ? Color(red: 0.61, green: 0.72, blue: 1) : .blue
        case "claude": return .orange
        case "copilot", "opencode": return .teal
        default: return color(.accent)
        }
    }

    private var accent: Color { tint(activity.metric?.used) }
    private var description: String {
        [activity.title, activity.detail, activity.value].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func send(_ action: String) {
        BundledBeacon.shared.sendActivity(display, action)
    }

    var body: some View {
        Button {
            send("open")
        } label: {
            ViewThatFits(in: .horizontal) {
                reading(detail: true, title: true)
                reading(detail: false, title: true)
                reading(detail: false, title: false)
                mark
            }
            .padding(.horizontal, 7)
            .frame(height: max(16, height - 6))
            .contentShape(Rectangle())
            .background((hovered || activity.expandedDisplay == display) ? color(.foreground).opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .foregroundStyle(color(.foreground))
        .font(.system(size: min(13, height * 0.52), weight: .medium))
        .lineLimit(1)
        .accessibilityLabel(Text(verbatim: description))
        .onChange(of: activity.artwork, initial: true) { _, data in
            cover = data.flatMap { NSImage(data: $0) }
        }
        .onHover { hovered = $0 }
        .contextMenu {
            if activity.choices.count > 1 {
                ForEach(activity.choices) { choice in
                    Button { send("select " + choice.id) } label: {
                        menuItem(choice.label, selected: choice.id == activity.kind)
                    }
                }
                if !activity.metrics.isEmpty { Divider() }
            }
            ForEach(activity.metrics) { metric in
                Button { send("metric " + metric.id) } label: {
                    menuItem([metric.label, metric.value, metric.reset].compactMap { $0 }.joined(separator: " · "),
                             selected: metric.id == activity.selected)
                }
            }
        }
        .frame(minWidth: 0)
        .clipped()
    }

    @ViewBuilder private var mark: some View {
        let side = max(12, min(height - 9, 22))
        if let cover {
            Image(nsImage: cover)
                .renderingMode(activity.template == true ? .template : .original)
                .resizable().scaledToFit().frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 4)).foregroundStyle(accent)
        } else {
            Image(systemName: activity.symbol).foregroundStyle(accent)
        }
    }

    private func reading(detail: Bool, title: Bool) -> some View {
        HStack(spacing: 7) {
            mark
            if title, !activity.title.isEmpty {
                Text(verbatim: activity.title).frame(maxWidth: 172)
            }
            if activity.provider != nil { Circle().fill(.green).frame(width: 6, height: 6) }
            if detail, !activity.detail.isEmpty {
                Text(verbatim: activity.detail).opacity(0.78).frame(maxWidth: 120)
            }
            if detail, let fraction = activity.fraction {
                meter(fraction, tint: accent).frame(width: 42)
            }
            if !activity.value.isEmpty {
                Text(verbatim: activity.value).monospacedDigit().foregroundStyle(accent)
            }
            if activity.playing == true {
                TimelineView(.animation(minimumInterval: 1.0 / 12, paused: reduced)) { context in
                    HStack(spacing: 2) {
                        ForEach(0 ..< 5, id: \.self) { i in
                            let phase = reduced ? 0 : context.date.timeIntervalSinceReferenceDate * 6
                            Capsule().frame(width: 2, height: 9 + 5 * sin(phase + Double(i) * 2))
                        }
                    }.frame(height: 15).foregroundStyle(accent)
                }
            }
        }.fixedSize()
    }

    private func meter(_ fraction: Double, tint: Color) -> some View {
        GeometryReader { proxy in
            Capsule().fill(color(.foreground).opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
        }.frame(height: 5)
    }

    @ViewBuilder private func menuItem(_ text: String, selected: Bool) -> some View {
        if selected { Label(text, systemImage: "checkmark") }
        else { Text(verbatim: text) }
    }
}
