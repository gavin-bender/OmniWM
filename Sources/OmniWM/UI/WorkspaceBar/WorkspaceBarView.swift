// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
struct WorkspaceBarView: View {
    let model: WorkspaceBarModel
    var slice: WorkspaceBarIslandSlice = .all
    @Bindable var motionPolicy: MotionPolicy
    var fitsOverflow = false
    var shellSurface: ((String) -> NSView?)?
    var shaderBackground: (() -> NSView?)?

    var body: some View {
        orientedContent
            .offset(y: model.isRetracted ? -Self.contentThickness(forBarHeight: model.snapshot.barHeight) : 0)
            .animation(
                Self.fullscreenFade(enabled: motionPolicy.animationsEnabled, at: motionPolicy.animationSpeed),
                value: model.isRetracted
            )
            .accessibilityHidden(model.isRetracted)
    }

    @ViewBuilder
    private var orientedContent: some View {
        if model.snapshot.orientation.isVertical, model.zones == nil {
            ScrollView(.vertical) {
                content.fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.hidden)
            .frame(width: model.snapshot.barHeight)
        } else {
            content
        }
    }

    private var content: some View {
        WorkspaceBarContentView(
            snapshot: model.snapshot,
            slice: slice,
            hiddenBarJoinEdge: slice == .secondary ? nil : model.hiddenBarJoinEdge,
            zones: model.zones,
            position: model.position,
            darkWallpaper: model.darkWallpaper[slice],
            beaconDisplay: model.beaconDisplay,
            showsItems: model.showsItems(in: slice),
            fitsOverflow: fitsOverflow,
            animationsEnabled: motionPolicy.animationsEnabled,
            animationSpeed: motionPolicy.animationSpeed,
            shellSurface: shellSurface,
            shaderBackground: shaderBackground
        )
        .padding(.bottom, model.displayedFullscreenBackgroundExtension)
        .background(alignment: .bottom) {
            Color.black
                .opacity(model.snapshot.fullscreenBackgroundExtension > 0 ? 1 : 0)
                .animation(
                    Self.fullscreenFade(enabled: motionPolicy.animationsEnabled, at: motionPolicy.animationSpeed),
                    value: model.snapshot.fullscreenBackgroundExtension > 0
                )
                .frame(height: model.displayedFullscreenBackgroundExtension)
                .allowsHitTesting(false)
        }
    }
}

extension WorkspaceBarView {
    static func fullscreenFadeDuration(at speed: Double) -> Double {
        0.22 / speed
    }

    static func fullscreenFade(enabled: Bool, at speed: Double) -> Animation? {
        enabled ? .easeInOut(duration: fullscreenFadeDuration(at: speed)) : nil
    }

    static func contentThickness(forBarHeight barHeight: CGFloat) -> CGFloat {
        max(16, barHeight - 4) + 4
    }

    static func barShape(
        joinedAt edge: PopupAttachment.Edge?,
        radius: CGFloat = WorkspaceBarGeometry.cornerRadius
    ) -> UnevenRoundedRectangle {
        return UnevenRoundedRectangle(
            topLeadingRadius: edge == .above || edge == .left ? 0 : radius,
            bottomLeadingRadius: edge == .below || edge == .left ? 0 : radius,
            bottomTrailingRadius: edge == .below || edge == .right ? 0 : radius,
            topTrailingRadius: edge == .above || edge == .right ? 0 : radius,
            style: .continuous
        )
    }
}

@MainActor
struct WorkspaceBarMeasurementView: View {
    let snapshot: WorkspaceBarSnapshot
    var slice: WorkspaceBarIslandSlice = .all

    var body: some View {
        WorkspaceBarContentView(snapshot: snapshot, slice: slice, animationsEnabled: false)
            .fixedSize(horizontal: !snapshot.orientation.isVertical, vertical: snapshot.orientation.isVertical)
    }
}

@MainActor
private struct WorkspaceBarContentView: View {
    let snapshot: WorkspaceBarSnapshot
    var slice: WorkspaceBarIslandSlice = .all
    var hiddenBarJoinEdge: PopupAttachment.Edge?
    var zones: WorkspaceBarZones?
    var position: WorkspaceBarPosition?
    var darkWallpaper: Bool?
    var beaconDisplay: CGDirectDisplayID?
    var showsItems = true
    var fitsOverflow = false
    let animationsEnabled: Bool
    var animationSpeed = 1.0
    var shellSurface: ((String) -> NSView?)?
    var shaderBackground: (() -> NSView?)?

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    private var barShape: UnevenRoundedRectangle {
        WorkspaceBarView.barShape(
            joinedAt: hiddenBarJoinEdge,
            radius: zones != nil || snapshot.baseBackgroundStyle == .solidBlack ? 0 : WorkspaceBarGeometry.cornerRadius
        )
    }

    var body: some View {
        let thickness = WorkspaceBarView.contentThickness(forBarHeight: snapshot.barHeight)
        widgets
            .opacity(showsItems ? 1 : 0)
            .animation(
                WorkspaceBarView.fullscreenFade(enabled: animationsEnabled, at: animationSpeed),
                value: showsItems
            )
            .allowsHitTesting(showsItems)
            .accessibilityHidden(!showsItems)
            .frame(
                width: snapshot.orientation.isVertical ? thickness : nil,
                height: snapshot.orientation.isVertical ? nil : thickness
            )
            // Center the configured widget row within the full island band before
            // drawing its gradient, so there are no uncovered strips at either edge.
            .frame(maxHeight: zones?.fillsIslandBand == true ? .infinity : nil)
            .background {
                ZStack {
                    background
                    Color.black
                        .opacity(snapshot.fullscreenBlackBackground ? 1 : 0)
                        .animation(
                            WorkspaceBarView.fullscreenFade(enabled: animationsEnabled, at: animationSpeed),
                            value: snapshot.fullscreenBlackBackground
                        )
                        .allowsHitTesting(false)
                }
            }
            .animation(
                animationsEnabled && hiddenBarJoinEdge == nil ? .easeOut(duration: 0.12) : nil,
                value: hiddenBarJoinEdge
            )
            .environment(\.layoutDirection, .leftToRight)
    }

    private var layoutZones: WorkspaceBarZones? {
        if let zones { return zones }
        return fitsOverflow ? WorkspaceBarZones(notch: nil, mode: .off) : nil
    }

    @ViewBuilder
    private var widgets: some View {
        if let zones = layoutZones {
            WorkspaceBarZoneLayout(zones: zones, vertical: snapshot.orientation.isVertical) {
                slots
                if let beaconDisplay, let activity = BundledBeacon.shared.activities.current,
                   activity.displays.contains(beaconDisplay) {
                    BeaconActivityWidget(
                        display: beaconDisplay, activity: activity, height: snapshot.barHeight,
                        darkWallpaper: darkWallpaper, theme: BundledBeacon.shared.activities.theme
                    )
                    .layoutValue(key: WorkspaceBarZoneLayout.Lane.self, value: .center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            snapshot.orientation.stack(spacing: 8) {
                slots
            }
            .padding(snapshot.orientation.isVertical ? .vertical : .horizontal, 4)
            .frame(maxWidth: snapshot.backgroundStyle == .solidBlack ? .infinity : nil, alignment: .leading)
        }
    }

    private var slots: some View {
        ForEach(ShellLane.allCases, id: \.self) { lane in
            ForEach(slice.shellWidgets(in: snapshot, lane: lane)) { widget in
                let vertical = snapshot.orientation.isVertical
                let resizes = widget.id == "battery" || widget.id == "battery-wifi"
                    || (!vertical && (widget.id == "media" || widget.id == "productivity"))
                ShellWidgetSlot(
                    widget: widget, view: shellSurface?(widget.id), cuttable: layoutZones != nil,
                    resizeDuration: animationsEnabled && resizes ? 0.24 / animationSpeed : nil,
                    vertical: vertical,
                    resizeAnchor: layoutZones?.resizeAnchor(for: lane, vertical: vertical)
                )
                .layoutValue(key: WorkspaceBarZoneLayout.Lane.self, value: lane)
                .layoutValue(key: WorkspaceBarZoneLayout.Priority.self, value: widget.priority)
                .layoutValue(key: WorkspaceBarZoneLayout.Stops.self, value: widget.stops)
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        let style = snapshot.baseBackgroundStyle
        let outline = style.outline(contrast: colorSchemeContrast, colorScheme: colorScheme)
        if style == .transparent {
            if darkWallpaper != false, snapshot.barContrast != nil || position?.usesNotch == true {
                let edge = position ?? .overlappingMenuBar
                let stops = ShellBarContrast.gradientStops(opacity: snapshot.backgroundOpacity)
                LinearGradient(
                    stops: stops.map { .init(color: Color(cgColor: $0.color), location: $0.location) },
                    startPoint: edge.gradientStart, endPoint: edge.gradientEnd
                )
                .clipShape(barShape)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else {
            WorkspaceBarSurfaceFill(
                shape: barShape,
                backgroundStyle: style,
                backgroundOpacity: snapshot.backgroundOpacity
            )
            shaderFill
            if let outline, zones == nil || style != .material {
                barShape.strokeBorder(outline.color, lineWidth: outline.width)
            }
        }
    }

    @ViewBuilder
    private var shaderFill: some View {
        let style = snapshot.baseBackgroundStyle
        if style != .solidBlack, style != .transparent, snapshot.barShader != nil, let view = shaderBackground?() {
            WorkspaceBarShaderBackground(view: view)
                .id(ObjectIdentifier(view))
                .clipShape(barShape)
                .opacity(snapshot.backgroundOpacity)
        }
    }
}

@MainActor
private struct WorkspaceBarShaderBackground: NSViewRepresentable {
    let view: NSView

    func makeNSView(context _: Context) -> NSView {
        view
    }

    func updateNSView(_: NSView, context _: Context) {}
}
