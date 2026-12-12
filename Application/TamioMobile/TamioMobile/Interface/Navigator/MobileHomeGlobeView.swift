//
//  MobileHomeGlobeView.swift
//  TamioMobile
//
//  Native iOS / iPadOS region visualization for the Home Fleet Overview:
//  - `3D Globe` mode:
//    * On-demand Metal SceneKit 3D Earth using bundled NASA Blue Marble (day)
//      and Black Marble (night city lights), Fresnel atmospheric glow, 3D
//      geodesic arcs, glowing beacons, billboard region badges, inertia drag
//      rotation, pinch-to-zoom, and +/-/World controls. Renders only during
//      interactions or data updates (0 FPS while idle) to prevent thermal
//      throttling during long Home sessions.
//  - `Map` mode:
//    * Interactive NASA 360° flat world map with automatic VPS fleet framing,
//      seamless horizontal wrapping, strictly in-place zoom down to 1.0x full
//      world, great-circle arcs, and clickable region badges.
//

import CoreLocation
import Foundation
import MachineStatusView
import SceneKit
import simd
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

// MARK: - Map Presentation Style

enum HomeGlobeStyle: String, CaseIterable, Identifiable, Sendable {
    case globe
    case map

    static let storageKey = "sb.moe.tamio.homeGlobeStyle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .globe: "3D Globe"
        case .map: "Map"
        }
    }
}

// Shared `FleetRegionSummary` & `FleetRegionCatalog` live in `MachineStatusView`.

// MARK: - Unified Zoom Command Channel

enum GlobeZoomAction: Equatable {
    case zoomIn
    case zoomOut
    case worldOverview
}

private struct GlobeZoomCommand: Equatable {
    let id: Int
    let action: GlobeZoomAction
}

/// Keeps animation work tied strictly to an active gesture or camera transition
/// so the 3D globe leaves Metal completely idle between interactions.
@MainActor
private final class GlobeMotion {
    private var task: Task<Void, Never>?

    func start(_ step: @escaping (TimeInterval) -> Bool) {
        guard task == nil else { return }
        task = Task { [weak self] in
            var lastFrame = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                let now = CACurrentMediaTime()
                guard step(now - lastFrame) else { break }
                lastFrame = now
            }
            self?.task = nil
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

// MARK: - Unified Globe / Map Switcher Container

struct MobileHomeGlobeMapView: View, Equatable {
    let regions: [FleetRegionSummary]
    let style: HomeGlobeStyle
    let selectedRegionCode: String?
    let resetToken: Int
    let isVisible: Bool
    let onSelectRegion: (String) -> Void

    nonisolated static func == (lhs: MobileHomeGlobeMapView, rhs: MobileHomeGlobeMapView) -> Bool {
        lhs.regions == rhs.regions
            && lhs.style == rhs.style
            && lhs.selectedRegionCode == rhs.selectedRegionCode
            && lhs.resetToken == rhs.resetToken
            && lhs.isVisible == rhs.isVisible
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoomCommand: GlobeZoomCommand?
    @State private var nextZoomID = 1

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if style == .globe {
                globeViewport
                    .transition(.opacity)
            } else {
                MobileInteractiveFlatEarthMapView(
                    regions: regions,
                    selectedRegionCode: selectedRegionCode,
                    resetToken: resetToken,
                    zoomCommand: zoomCommand,
                    isDark: colorScheme == .dark,
                    reduceMotion: reduceMotion,
                    onSelectRegion: onSelectRegion
                )
                .transition(.opacity)
            }

            zoomControlPill
                .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.6)
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: style)
    }

    private var globeViewport: some View {
        ZStack {
            MobileEarthSpaceBackdrop(isDark: colorScheme == .dark)

            MobileSceneKitEarthView(
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                resetToken: resetToken,
                zoomCommand: zoomCommand,
                isDark: colorScheme == .dark,
                reduceMotion: reduceMotion,
                isVisible: isVisible,
                onSelectRegion: onSelectRegion
            )
        }
    }

    private var zoomControlPill: some View {
        HStack(spacing: 1) {
            zoomPillButton(systemImage: "plus", label: String(localized: "Zoom In")) {
                issueZoom(.zoomIn)
            }
            Divider()
                .frame(height: 14)
                .opacity(0.35)
            zoomPillButton(systemImage: "minus", label: String(localized: "Zoom Out")) {
                issueZoom(.zoomOut)
            }
            Divider()
                .frame(height: 14)
                .opacity(0.35)
            zoomPillButton(systemImage: "globe", label: String(localized: "World Overview")) {
                if let selected = selectedRegionCode {
                    onSelectRegion(selected)
                }
                issueZoom(.worldOverview)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.20), radius: 6, y: 2)
    }

    private func zoomPillButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            HapticsPreference.impact()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func issueZoom(_ action: GlobeZoomAction) {
        zoomCommand = GlobeZoomCommand(id: nextZoomID, action: action)
        nextZoomID += 1
    }
}

private struct MobileEarthSpaceBackdrop: View {
    let isDark: Bool

    var body: some View {
        RadialGradient(
            colors: isDark
                ? [Color(red: 0.06, green: 0.11, blue: 0.21), Color(red: 0.025, green: 0.04, blue: 0.08)]
                : [Color(red: 0.85, green: 0.91, blue: 0.98), Color(red: 0.72, green: 0.82, blue: 0.94)],
            center: .center,
            startRadius: 36,
            endRadius: 240
        )
    }
}

// MARK: - On-Demand Metal SceneKit 3D Earth (0 FPS Idle, Full Gesture & Zoom Support)

private struct MobileSceneKitEarthView: UIViewRepresentable {
    let regions: [FleetRegionSummary]
    let selectedRegionCode: String?
    let resetToken: Int
    let zoomCommand: GlobeZoomCommand?
    let isDark: Bool
    let reduceMotion: Bool
    let isVisible: Bool
    let onSelectRegion: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectRegion: onSelectRegion)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: nil)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        // Render strictly on demand (when transforms, overlays, or materials change)
        // so sitting on Home costs 0 GPU frames/sec and never triggers thermal throttling.
        view.rendersContinuously = false
        view.isPlaying = false
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        context.coordinator.configure(view: view, isDark: isDark, regions: regions, reduceMotion: reduceMotion)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(tap)

        context.coordinator.update(
            regions: regions,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            zoomCommand: zoomCommand,
            isDark: isDark,
            reduceMotion: reduceMotion,
            isVisible: isVisible
        )
        return view
    }

    func updateUIView(_: SCNView, context: Context) {
        context.coordinator.onSelectRegion = onSelectRegion
        context.coordinator.update(
            regions: regions,
            selectedRegionCode: selectedRegionCode,
            resetToken: resetToken,
            zoomCommand: zoomCommand,
            isDark: isDark,
            reduceMotion: reduceMotion,
            isVisible: isVisible
        )
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.stopMotion()
        uiView.rendersContinuously = false
        uiView.isPlaying = false
        uiView.scene = nil
    }

    @MainActor
    private final class RenderState {
        static let minCameraZ: CGFloat = 1.62
        static let defaultCameraZ: CGFloat = 3.45
        static let maxCameraZ: CGFloat = 5.80

        private let motion = GlobeMotion()
        private let pitchNode: SCNNode
        private let yawNode: SCNNode
        private let cameraNode: SCNNode

        private var yaw: CGFloat = .init(-116.0 * .pi / 180.0)
        private var pitch: CGFloat = .init(18.0 * .pi / 180.0)
        private var velocityYaw: CGFloat = 0
        private var velocityPitch: CGFloat = 0
        private var targetYaw: CGFloat?
        private var targetPitch: CGFloat?
        private var cameraZ: CGFloat = defaultCameraZ
        private var targetCameraZ: CGFloat = defaultCameraZ
        private var isDragging = false
        private var reduceMotion = false
        private var isVisible = true

        init(pitchNode: SCNNode, yawNode: SCNNode, cameraNode: SCNNode) {
            self.pitchNode = pitchNode
            self.yawNode = yawNode
            self.cameraNode = cameraNode
        }

        func setInitial(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat, reduceMotion: Bool) {
            self.pitch = pitch
            self.yaw = yaw
            self.cameraZ = cameraZ
            targetCameraZ = cameraZ
            self.reduceMotion = reduceMotion
            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
        }

        func setFlags(reduceMotion: Bool, isVisible: Bool) {
            self.reduceMotion = reduceMotion
            self.isVisible = isVisible
            if isVisible {
                updateMotion()
            } else {
                motion.stop()
            }
        }

        func setTarget(pitch p: CGFloat, yaw y: CGFloat, cameraZ z: CGFloat) {
            velocityYaw = 0
            velocityPitch = 0
            let clampedZ = max(Self.minCameraZ, min(Self.maxCameraZ, z))
            targetCameraZ = clampedZ
            if reduceMotion {
                pitch = p
                yaw = y
                cameraZ = clampedZ
                targetPitch = nil
                targetYaw = nil
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: clampedZ)
            } else {
                targetPitch = p
                targetYaw = y
                updateMotion()
            }
        }

        func multiplyZoom(by factor: CGFloat, immediate: Bool = false) {
            let next = max(Self.minCameraZ, min(Self.maxCameraZ, (immediate ? cameraZ : targetCameraZ) * factor))
            targetCameraZ = next
            if immediate || reduceMotion {
                cameraZ = next
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
            } else {
                updateMotion()
            }
        }

        func handleDrag(dx: CGFloat, dy: CGFloat) {
            isDragging = true
            targetYaw = nil
            targetPitch = nil
            velocityYaw = 0
            velocityPitch = 0
            let zoomScale = min(1.15, max(0.42, (cameraZ - 1.0) / 2.6))
            let sens: CGFloat = 0.0085 * zoomScale
            yaw += dx * sens
            pitch = max(-1.18, min(1.18, pitch + dy * sens))
            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
        }

        func handleDragEnded(vx: CGFloat, vy: CGFloat) {
            isDragging = false
            guard !reduceMotion else { return }
            let zoomScale = min(1.1, max(0.45, (cameraZ - 1.0) / 2.6))
            velocityYaw = max(-0.14, min(0.14, vx * 0.00014 * zoomScale))
            velocityPitch = max(-0.08, min(0.08, vy * 0.00014 * zoomScale))
            updateMotion()
        }

        private var hasMotion: Bool {
            cameraZ != targetCameraZ
                || (!isDragging && (targetYaw != nil || abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003))
        }

        private func updateMotion() {
            guard isVisible, hasMotion else { return }
            motion.start { [weak self] elapsed in self?.stepFrame(elapsed) ?? false }
        }

        private func stepFrame(_ elapsed: TimeInterval) -> Bool {
            guard hasMotion else { return false }
            let dt = CGFloat(min(0.05, max(0.001, elapsed)))

            if abs(cameraZ - targetCameraZ) > 0.002 {
                cameraZ += (targetCameraZ - cameraZ) * min(1.0, dt * 7.5)
            } else {
                cameraZ = targetCameraZ
            }

            if !isDragging {
                if let ty = targetYaw, let tp = targetPitch {
                    let dy = shortestAngleDelta(from: yaw, to: ty)
                    let dp = tp - pitch
                    let step = min(1.0, dt * 6.5)
                    yaw += dy * step
                    pitch += dp * step
                    if abs(dy) < 0.002, abs(dp) < 0.002 {
                        yaw = ty
                        pitch = tp
                        targetYaw = nil
                        targetPitch = nil
                    }
                } else if abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003 {
                    yaw += velocityYaw
                    pitch = max(-1.18, min(1.18, pitch + velocityPitch))
                    let decay = pow(0.91, dt * 60.0)
                    velocityYaw *= decay
                    velocityPitch *= decay
                }
            }

            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: cameraZ)
            return hasMotion
        }

        private func applyImmediate(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat) {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            pitchNode.eulerAngles = SCNVector3(pitch, 0, 0)
            yawNode.eulerAngles = SCNVector3(0, yaw, 0)
            cameraNode.position = SCNVector3(0, 0, cameraZ)
            SCNTransaction.commit()
        }

        private func shortestAngleDelta(from current: CGFloat, to target: CGFloat) -> CGFloat {
            var d = (target - current).truncatingRemainder(dividingBy: .pi * 2)
            if d > .pi { d -= .pi * 2 }
            if d < -.pi { d += .pi * 2 }
            return d
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        private struct BadgeCacheKey: Hashable {
            let code: String
            let countText: String
            let hasOnline: Bool
            let selected: Bool
        }

        var onSelectRegion: (String) -> Void
        private weak var scnView: SCNView?
        private let pitchNode = SCNNode()
        private let yawNode = SCNNode()
        private let cameraNode = SCNNode()
        private let earthSphereNode = SCNNode()
        private let atmosphereNode = SCNNode()
        private let arcsContainer = SCNNode()
        private let markersContainer = SCNNode()
        private let keyLight = SCNLight()
        private let ambientLight = SCNLight()
        private let renderState: RenderState

        private var lastRegions: [FleetRegionSummary] = []
        private var lastSelectedCode: String?
        private var lastResetToken = 0
        private var lastZoomCommandID = 0
        private var lastIsDark: Bool?
        private var lastPanTranslation: CGPoint = .zero
        private var textureTask: Task<Void, Never>?
        private var badgeCache: [BadgeCacheKey: UIImage] = [:]

        init(onSelectRegion: @escaping (String) -> Void) {
            self.onSelectRegion = onSelectRegion
            renderState = RenderState(pitchNode: pitchNode, yawNode: yawNode, cameraNode: cameraNode)
        }

        func configure(view: SCNView, isDark: Bool, regions: [FleetRegionSummary], reduceMotion: Bool) {
            scnView = view
            let scene = SCNScene()
            scene.background.contents = UIColor.clear

            let camera = SCNCamera()
            camera.fieldOfView = 36
            camera.projectionDirection = .vertical
            camera.zNear = 0.05
            camera.zFar = 30
            cameraNode.camera = camera
            cameraNode.position = SCNVector3(0, 0, RenderState.defaultCameraZ)
            scene.rootNode.addChildNode(cameraNode)

            let keyNode = SCNNode()
            keyLight.type = .directional
            keyLight.intensity = isDark ? 1020 : 1240
            keyLight.color = UIColor(red: 1.0, green: 0.99, blue: 0.96, alpha: 1)
            keyNode.light = keyLight
            keyNode.eulerAngles = SCNVector3(-0.32, 0.42, 0)
            scene.rootNode.addChildNode(keyNode)

            let fillNode = SCNNode()
            let fill = SCNLight()
            fill.type = .directional
            fill.intensity = 460
            fill.color = UIColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 1)
            fillNode.light = fill
            fillNode.eulerAngles = SCNVector3(0.42, -0.82, 0)
            scene.rootNode.addChildNode(fillNode)

            let ambNode = SCNNode()
            ambientLight.type = .ambient
            ambientLight.intensity = isDark ? 560 : 680
            ambientLight.color = UIColor(red: 0.82, green: 0.90, blue: 1.0, alpha: 1)
            ambNode.light = ambientLight
            scene.rootNode.addChildNode(ambNode)

            let sphere = SCNSphere(radius: 1.0)
            sphere.segmentCount = 112
            earthSphereNode.geometry = sphere
            yawNode.addChildNode(earthSphereNode)

            let atmo = SCNSphere(radius: 1.015)
            atmo.segmentCount = 72
            let atmoMat = SCNMaterial()
            atmoMat.lightingModel = .constant
            atmoMat.diffuse.contents = UIColor.black
            atmoMat.isDoubleSided = false
            atmoMat.writesToDepthBuffer = false
            atmoMat.blendMode = .add
            atmoMat.shaderModifiers = [
                .fragment: """
                float ndotv = max(0.0, dot(normalize(_surface.normal), normalize(_surface.view)));
                float fresnel = pow(1.0 - ndotv, 2.8);
                float glow = fresnel * 0.68;
                _output.color = vec4(0.32 * glow, 0.72 * glow, 1.0 * glow, glow);
                """,
            ]
            atmo.firstMaterial = atmoMat
            atmosphereNode.geometry = atmo
            yawNode.addChildNode(atmosphereNode)

            yawNode.addChildNode(arcsContainer)
            yawNode.addChildNode(markersContainer)
            pitchNode.addChildNode(yawNode)
            scene.rootNode.addChildNode(pitchNode)

            applyTextures(isDark: isDark)
            lastIsDark = isDark

            let initialFocus = overviewAngles(for: regions)
            renderState.setInitial(
                pitch: initialFocus.pitch,
                yaw: initialFocus.yaw,
                cameraZ: RenderState.defaultCameraZ,
                reduceMotion: reduceMotion
            )

            view.scene = scene
            view.pointOfView = cameraNode
            rebuildOverlays(regions: regions, selectedCode: nil)
            lastRegions = regions
        }

        func update(
            regions: [FleetRegionSummary],
            selectedRegionCode: String?,
            resetToken: Int,
            zoomCommand: GlobeZoomCommand?,
            isDark: Bool,
            reduceMotion: Bool,
            isVisible: Bool
        ) {
            renderState.setFlags(reduceMotion: reduceMotion, isVisible: isVisible)

            if lastIsDark != isDark {
                lastIsDark = isDark
                keyLight.intensity = isDark ? 1020 : 1240
                ambientLight.intensity = isDark ? 560 : 680
                applyTextures(isDark: isDark)
            }

            let hadNoRegions = lastRegions.isEmpty
            let selectionChanged = selectedRegionCode != lastSelectedCode
            if regions != lastRegions || selectionChanged {
                rebuildOverlays(regions: regions, selectedCode: selectedRegionCode)
                lastRegions = regions
            }

            if hadNoRegions, !regions.isEmpty, selectedRegionCode == nil {
                let focus = overviewAngles(for: regions)
                renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
            }

            if selectionChanged {
                lastSelectedCode = selectedRegionCode
                if let code = selectedRegionCode, let region = regions.first(where: { $0.code == code }) {
                    let angles = EarthGeoMath.earthRigAngles(focusingLat: region.latitude, lon: region.longitude)
                    renderState.setTarget(pitch: angles.pitch, yaw: angles.yaw, cameraZ: 2.35)
                } else {
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
                }
            }

            if resetToken != lastResetToken {
                lastResetToken = resetToken
                if selectedRegionCode == nil {
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
                }
            }

            if let cmd = zoomCommand, cmd.id != lastZoomCommandID {
                lastZoomCommandID = cmd.id
                switch cmd.action {
                case .zoomIn:
                    renderState.multiplyZoom(by: 0.76)
                case .zoomOut:
                    renderState.multiplyZoom(by: 1.32)
                case .worldOverview:
                    let focus = overviewAngles(for: regions)
                    renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: 4.15)
                }
            }
        }

        func stopMotion() {
            textureTask?.cancel()
            textureTask = nil
            renderState.setFlags(reduceMotion: false, isVisible: false)
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let trans = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                lastPanTranslation = trans
            case .changed:
                let dx = trans.x - lastPanTranslation.x
                let dy = trans.y - lastPanTranslation.y
                lastPanTranslation = trans
                renderState.handleDrag(dx: dx, dy: dy)
            case .ended, .cancelled:
                let vel = gesture.velocity(in: gesture.view)
                renderState.handleDragEnded(vx: vel.x, vy: vel.y)
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed else { return }
            let scale = max(0.5, min(2.0, gesture.scale))
            renderState.multiplyZoom(by: 1.0 / scale, immediate: true)
            gesture.scale = 1.0
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = scnView else { return }
            let pt = gesture.location(in: view)
            let hits = view.hitTest(pt, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits {
                var node: SCNNode? = hit.node
                while let current = node {
                    if let name = current.name, name.hasPrefix("region.") {
                        HapticsPreference.impact()
                        onSelectRegion(String(name.dropFirst("region.".count)))
                        return
                    }
                    node = current.parent
                }
            }
        }

        private func overviewAngles(for regions: [FleetRegionSummary]) -> (pitch: CGFloat, yaw: CGFloat) {
            let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
            if let center = EarthGeoMath.centroid(of: coords) {
                return EarthGeoMath.earthRigAngles(focusingLat: center.lat, lon: center.lon)
            }
            return EarthGeoMath.earthRigAngles(focusingLat: 22.0, lon: 118.0)
        }

        private func applyTextures(isDark: Bool) {
            textureTask?.cancel()
            textureTask = nil
            if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark) {
                applyTexturePack(cached)
                return
            }
            let placeholder = SCNMaterial()
            placeholder.lightingModel = .phong
            placeholder.diffuse.contents = isDark
                ? UIColor(red: 0.08, green: 0.16, blue: 0.30, alpha: 1)
                : UIColor(red: 0.25, green: 0.52, blue: 0.82, alpha: 1)
            earthSphereNode.geometry?.materials = [placeholder]
            textureTask = Task { @MainActor [weak self] in
                let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark)
                guard !Task.isCancelled, let self, lastIsDark == isDark else { return }
                applyTexturePack(pack)
            }
        }

        private func applyTexturePack(_ pack: EarthTexturePack) {
            let mat = SCNMaterial()
            mat.lightingModel = .phong
            mat.diffuse.contents = pack.diffuse
            EarthGeoMath.configureCrispSampling(mat.diffuse)
            if let normal = pack.normal {
                mat.normal.contents = normal
                mat.normal.intensity = 0.55
                EarthGeoMath.configureCrispSampling(mat.normal)
            }
            mat.specular.contents = pack.specular
            mat.specular.intensity = 0.24
            EarthGeoMath.configureCrispSampling(mat.specular)
            mat.shininess = 0.18
            if let emission = pack.emission {
                mat.emission.contents = emission
                mat.emission.intensity = 1.65
                EarthGeoMath.configureCrispSampling(mat.emission)
            }
            earthSphereNode.geometry?.materials = [mat]
        }

        private func rebuildOverlays(regions: [FleetRegionSummary], selectedCode: String?) {
            markersContainer.childNodes.forEach { $0.removeFromParentNode() }
            arcsContainer.childNodes.forEach { $0.removeFromParentNode() }

            let online = regions.filter(\.hasOnline)
            if online.count >= 2 {
                let anchor = online[0]
                let arcMat = SCNMaterial()
                arcMat.lightingModel = .constant
                arcMat.diffuse.contents = UIColor(red: 0.42, green: 0.80, blue: 1.0, alpha: 0.88)

                for target in online.dropFirst().prefix(6) {
                    let pts = EarthGeoMath.geodesicPoints(
                        fromLat: anchor.latitude, fromLon: anchor.longitude,
                        toLat: target.latitude, toLon: target.longitude,
                        radius: 1.008,
                        liftHeight: 0.10,
                        steps: 36
                    )
                    let tube = EarthGeoMath.makeTubeGeometry(points: pts, radius: 0.0038, radialSegments: 6)
                    tube.materials = [arcMat]
                    arcsContainer.addChildNode(SCNNode(geometry: tube))
                }
            }

            let hitMat = SCNMaterial()
            hitMat.colorBufferWriteMask = []
            hitMat.writesToDepthBuffer = false

            for region in regions {
                let isSelected = region.code == selectedCode
                let root = SCNNode()
                root.name = "region.\(region.code)"
                let surfacePos = EarthGeoMath.position(lat: region.latitude, lon: region.longitude, radius: 1.012)
                root.position = surfacePos

                let tint: UIColor = region.hasOnline
                    ? (isSelected
                        ? UIColor(red: 0.58, green: 0.56, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0.36, green: 0.80, blue: 1.0, alpha: 1.0))
                    : UIColor.systemGray

                let dotGeo = SCNSphere(radius: isSelected ? 0.024 : 0.018)
                dotGeo.segmentCount = 16
                let dotMat = SCNMaterial()
                dotMat.lightingModel = .constant
                dotMat.diffuse.contents = tint
                dotGeo.materials = [dotMat]
                root.addChildNode(SCNNode(geometry: dotGeo))

                let hitGeo = SCNSphere(radius: 0.055)
                hitGeo.segmentCount = 8
                hitGeo.materials = [hitMat]
                root.addChildNode(SCNNode(geometry: hitGeo))

                if region.hasOnline {
                    let haloGeo = SCNSphere(radius: isSelected ? 0.042 : 0.032)
                    haloGeo.segmentCount = 16
                    let haloMat = SCNMaterial()
                    haloMat.lightingModel = .constant
                    haloMat.diffuse.contents = tint.withAlphaComponent(0.32)
                    haloMat.writesToDepthBuffer = false
                    haloGeo.materials = [haloMat]
                    root.addChildNode(SCNNode(geometry: haloGeo))
                }

                let countText = "\(region.onlineCount)/\(region.totalCount)"
                let labelImage = cachedBadgeImage(
                    code: region.code,
                    countText: countText,
                    hasOnline: region.hasOnline,
                    tint: tint,
                    selected: isSelected
                )
                let aspect = labelImage.size.width / max(1, labelImage.size.height)
                let planeHeight: CGFloat = isSelected ? 0.115 : 0.096
                let plane = SCNPlane(width: planeHeight * aspect, height: planeHeight)
                let planeMat = SCNMaterial()
                planeMat.lightingModel = .constant
                planeMat.diffuse.contents = labelImage
                planeMat.isDoubleSided = false
                planeMat.writesToDepthBuffer = false
                plane.materials = [planeMat]

                let labelNode = SCNNode(geometry: plane)
                let outward = EarthGeoMath.normalize(surfacePos)
                labelNode.position = SCNVector3(outward.x * 0.095, outward.y * 0.095 + 0.030, outward.z * 0.095)
                labelNode.renderingOrder = isSelected ? 20 : 10
                let billboard = SCNBillboardConstraint()
                billboard.freeAxes = .all
                labelNode.constraints = [billboard]
                root.addChildNode(labelNode)

                markersContainer.addChildNode(root)
            }
        }

        private func cachedBadgeImage(
            code: String,
            countText: String,
            hasOnline: Bool,
            tint: UIColor,
            selected: Bool
        ) -> UIImage {
            let key = BadgeCacheKey(code: code, countText: countText, hasOnline: hasOnline, selected: selected)
            if let cached = badgeCache[key] {
                return cached
            }
            if badgeCache.count >= 64 {
                badgeCache.removeAll(keepingCapacity: true)
            }
            let rendered = makeBadgeImage(code: code, countText: countText, tint: tint, selected: selected)
            badgeCache[key] = rendered
            return rendered
        }

        private func makeBadgeImage(code: String, countText: String, tint: UIColor, selected: Bool) -> UIImage {
            let codeFont = UIFont.monospacedSystemFont(ofSize: 24, weight: .bold)
            let countFont = UIFont.monospacedSystemFont(ofSize: 21, weight: .medium)
            let codeAttrs: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: UIColor.white]
            let countAttrs: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: UIColor.white.withAlphaComponent(0.78)]
            let codeSize = (code as NSString).size(withAttributes: codeAttrs)
            let countSize = (countText as NSString).size(withAttributes: countAttrs)
            let padX: CGFloat = 18
            let padY: CGFloat = 9
            let dotD: CGFloat = 12
            let gap: CGFloat = 10
            let size = CGSize(
                width: ceil(padX * 2 + dotD + gap + codeSize.width + gap * 0.8 + countSize.width),
                height: ceil(max(codeSize.height, countSize.height) + padY * 2)
            )

            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { _ in
                let bounds = CGRect(origin: .zero, size: size)
                let rect = bounds.insetBy(dx: 2, dy: 2)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height * 0.5)
                UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.90).setFill()
                path.fill()
                tint.withAlphaComponent(selected ? 0.98 : 0.72).setStroke()
                path.lineWidth = selected ? 3.2 : 2.0
                path.stroke()

                let dotRect = CGRect(x: padX, y: (bounds.height - dotD) * 0.5, width: dotD, height: dotD)
                tint.setFill()
                UIBezierPath(ovalIn: dotRect).fill()

                let codeX = padX + dotD + gap
                (code as NSString).draw(at: CGPoint(x: codeX, y: (bounds.height - codeSize.height) * 0.5), withAttributes: codeAttrs)
                let countX = codeX + codeSize.width + gap * 0.8
                (countText as NSString).draw(at: CGPoint(x: countX, y: (bounds.height - countSize.height) * 0.5), withAttributes: countAttrs)
            }
        }
    }
}

// MARK: - 4K NASA Interactive Flat World Map (Seamless 360° Full-World Zoom & In-Place Scaling)

private struct MobileInteractiveFlatEarthMapView: View {
    let regions: [FleetRegionSummary]
    let selectedRegionCode: String?
    let resetToken: Int
    let zoomCommand: GlobeZoomCommand?
    let isDark: Bool
    let reduceMotion: Bool
    let onSelectRegion: (String) -> Void

    private static let minZoom: Double = 1.0
    private static let maxZoom: Double = 10.0

    @State private var centerU: Double
    @State private var centerV: Double
    @State private var zoom: Double
    @State private var lastDragLocation: CGPoint?
    @State private var pinchBaseZoom: Double?
    @State private var lastZoomCommandID = 0
    @State private var lastResetToken = 0
    @State private var didFitNonEmptyRegions: Bool

    init(
        regions: [FleetRegionSummary],
        selectedRegionCode: String?,
        resetToken: Int,
        zoomCommand: GlobeZoomCommand?,
        isDark: Bool,
        reduceMotion: Bool,
        onSelectRegion: @escaping (String) -> Void
    ) {
        self.regions = regions
        self.selectedRegionCode = selectedRegionCode
        self.resetToken = resetToken
        self.zoomCommand = zoomCommand
        self.isDark = isDark
        self.reduceMotion = reduceMotion
        self.onSelectRegion = onSelectRegion

        let initial = Self.targetViewport(for: regions, selectedCode: selectedRegionCode)
        _centerU = State(initialValue: initial.u)
        _centerV = State(initialValue: initial.v)
        _zoom = State(initialValue: initial.zoom)
        _lastResetToken = State(initialValue: resetToken)
        _lastZoomCommandID = State(initialValue: zoomCommand?.id ?? 0)
        _didFitNonEmptyRegions = State(initialValue: !regions.isEmpty)
        _loadedMapImage = State(initialValue: EarthTextureCache.shared.cachedTextures(isDark: isDark)?.flatMap)
    }

    @State private var loadedMapImage: CGImage?

    var body: some View {
        let mapImage = loadedMapImage ?? EarthTextureCache.shared.cachedTextures(isDark: isDark)?.flatMap

        GeometryReader { geo in
            let size = geo.size
            let fitWorldWidth = max(1, min(size.width, size.height * 2.0))

            MobileFlatMapViewportSurface(
                mapImage: mapImage,
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                isDark: isDark,
                size: size,
                fitWorldWidth: fitWorldWidth,
                zoom: zoom,
                centerU: centerU,
                centerV: centerV,
                onSelectRegion: { code in
                    HapticsPreference.impact()
                    onSelectRegion(code)
                }
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        if let prev = lastDragLocation {
                            let mapW = fitWorldWidth * zoom
                            let mapH = mapW * 0.5
                            let dx = Double(value.location.x - prev.x)
                            let dy = Double(value.location.y - prev.y)
                            centerU -= dx / max(1, mapW)
                            centerV = Self.clampCenterV(centerV - dy / max(1, mapH), mapHeight: mapH, viewHeight: size.height)
                        }
                        lastDragLocation = value.location
                    }
                    .onEnded { _ in
                        lastDragLocation = nil
                        centerU = Self.wrapUnit(centerU)
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        if pinchBaseZoom == nil { pinchBaseZoom = zoom }
                        let base = pinchBaseZoom ?? zoom
                        let nextZoom = max(Self.minZoom, min(Self.maxZoom, base * Double(value.magnification)))
                        zoom = nextZoom
                        centerV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: size.height)
                    }
                    .onEnded { _ in
                        pinchBaseZoom = nil
                    }
            )
            .onAppear {
                if !didFitNonEmptyRegions, !regions.isEmpty {
                    didFitNonEmptyRegions = true
                    applyViewport(Self.targetViewport(for: regions, selectedCode: selectedRegionCode), animated: false)
                }
            }
            .task(id: isDark) {
                if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark)?.flatMap {
                    loadedMapImage = cached
                } else {
                    let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark)
                    loadedMapImage = pack.flatMap
                }
            }
            .onChange(of: regions) { _, newRegions in
                if !didFitNonEmptyRegions, !newRegions.isEmpty {
                    didFitNonEmptyRegions = true
                    applyViewport(Self.targetViewport(for: newRegions, selectedCode: selectedRegionCode), animated: !reduceMotion)
                }
            }
            .onChange(of: selectedRegionCode) { _, newCode in
                applyViewport(Self.targetViewport(for: regions, selectedCode: newCode), animated: !reduceMotion)
            }
            .onChange(of: resetToken) { _, newToken in
                guard newToken != lastResetToken else { return }
                lastResetToken = newToken
                if selectedRegionCode == nil {
                    applyViewport(Self.targetViewport(for: regions, selectedCode: nil), animated: !reduceMotion)
                }
            }
            .onChange(of: zoomCommand) { _, cmd in
                guard let cmd, cmd.id != lastZoomCommandID else { return }
                lastZoomCommandID = cmd.id
                applyZoomCommand(cmd.action, fitWorldWidth: fitWorldWidth, viewHeight: size.height)
            }
        }
    }

    private func applyZoomCommand(_ action: GlobeZoomAction, fitWorldWidth: Double, viewHeight: CGFloat) {
        let nextZoom: Double
        var nextV = centerV
        switch action {
        case .zoomIn:
            nextZoom = min(Self.maxZoom, zoom * 1.65)
        case .zoomOut:
            nextZoom = max(Self.minZoom, zoom / 1.65)
            nextV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: viewHeight)
        case .worldOverview:
            nextZoom = Self.minZoom
            nextV = 0.5
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)) {
            zoom = nextZoom
            centerV = nextV
        }
    }

    private func applyViewport(_ target: (u: Double, v: Double, zoom: Double), animated: Bool) {
        let unwrappedTargetU = centerU + Self.shortestDeltaU(from: Self.wrapUnit(centerU), to: target.u)
        if animated {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                centerU = unwrappedTargetU
                centerV = target.v
                zoom = target.zoom
            }
        } else {
            centerU = target.u
            centerV = target.v
            zoom = target.zoom
        }
    }

    fileprivate static func clampCenterV(_ v: Double, mapHeight: Double, viewHeight: CGFloat) -> Double {
        guard mapHeight > Double(viewHeight) else { return 0.5 }
        let halfVisibleV = (Double(viewHeight) * 0.5) / mapHeight
        return max(halfVisibleV, min(1.0 - halfVisibleV, v))
    }

    fileprivate static func u(forLon lon: Double) -> Double {
        wrapUnit((lon + 180.0) / 360.0)
    }

    fileprivate static func v(forLat lat: Double) -> Double {
        max(0.0, min(1.0, (90.0 - lat) / 180.0))
    }

    fileprivate static func wrapUnit(_ x: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: 1.0)
        return r < 0 ? r + 1.0 : r
    }

    fileprivate static func shortestDeltaU(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 1.0)
        if d > 0.5 { d -= 1.0 }
        if d < -0.5 { d += 1.0 }
        return d
    }

    private static func targetViewport(for regions: [FleetRegionSummary], selectedCode: String?) -> (u: Double, v: Double, zoom: Double) {
        if let code = selectedCode, let region = regions.first(where: { $0.code == code }) {
            return (u(forLon: region.longitude), v(forLat: region.latitude), 4.6)
        }
        guard !regions.isEmpty else {
            return (u(forLon: 118.0), v(forLat: 22.0), 1.35)
        }
        if regions.count == 1, let only = regions.first {
            return (u(forLon: only.longitude), v(forLat: only.latitude), 3.4)
        }
        let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
        let centroid = EarthGeoMath.centroid(of: coords) ?? (lat: regions[0].latitude, lon: regions[0].longitude)
        let cu = u(forLon: centroid.lon)
        let cv = v(forLat: centroid.lat)

        var maxDU = 0.0
        var maxDV = 0.0
        for r in regions {
            maxDU = max(maxDU, abs(shortestDeltaU(from: cu, to: u(forLon: r.longitude))))
            maxDV = max(maxDV, abs(v(forLat: r.latitude) - cv))
        }
        let zoomX = 0.64 / max(0.08, maxDU * 2.0)
        let zoomY = 0.62 / max(0.08, maxDV * 2.0)
        let fittedZoom = min(5.2, max(1.15, min(zoomX, zoomY)))
        return (cu, cv, fittedZoom)
    }
}

private struct MobileFlatMapViewportSurface: View, Animatable {
    let mapImage: CGImage?
    let regions: [FleetRegionSummary]
    let selectedRegionCode: String?
    let isDark: Bool
    let size: CGSize
    let fitWorldWidth: Double
    var zoom: Double
    var centerU: Double
    var centerV: Double
    let onSelectRegion: (String) -> Void

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(zoom, AnimatablePair(centerU, centerV)) }
        set {
            zoom = newValue.first
            centerU = newValue.second.first
            centerV = newValue.second.second
        }
    }

    var body: some View {
        let mapW = fitWorldWidth * zoom
        let mapH = mapW * 0.5
        let wrappedU = MobileInteractiveFlatEarthMapView.wrapUnit(centerU)
        let clampedV = MobileInteractiveFlatEarthMapView.clampCenterV(centerV, mapHeight: mapH, viewHeight: size.height)

        ZStack {
            isDark
                ? Color(red: 0.035, green: 0.068, blue: 0.145)
                : Color(red: 0.50, green: 0.72, blue: 0.92)

            Canvas { context, canvasSize in
                let baseOriginX = canvasSize.width * 0.5 - wrappedU * mapW
                let originY = canvasSize.height * 0.5 - clampedV * mapH
                if let mapImage {
                    let resolved = context.resolve(Image(decorative: mapImage, scale: 1.0))
                    for tile in -1 ... 1 {
                        let tx = baseOriginX + Double(tile) * mapW
                        if tx + mapW < -2 || tx > canvasSize.width + 2 { continue }
                        context.draw(resolved, in: CGRect(x: tx, y: originY, width: mapW, height: mapH))
                    }
                }

                let gridColor = isDark
                    ? Color(red: 0.52, green: 0.78, blue: 1.0).opacity(0.085)
                    : Color(red: 0.18, green: 0.36, blue: 0.60).opacity(0.11)
                var grid = Path()
                for lon in stride(from: -150.0, through: 180.0, by: 30.0) {
                    let pt = screenPoint(lat: 0, lon: lon, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, viewSize: canvasSize)
                    if pt.x >= -2, pt.x <= canvasSize.width + 2 {
                        grid.move(to: CGPoint(x: pt.x, y: max(0, originY)))
                        grid.addLine(to: CGPoint(x: pt.x, y: min(canvasSize.height, originY + mapH)))
                    }
                }
                for lat in stride(from: -60.0, through: 60.0, by: 30.0) {
                    let y = originY + MobileInteractiveFlatEarthMapView.v(forLat: lat) * mapH
                    if y >= -2, y <= canvasSize.height + 2 {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: canvasSize.width, y: y))
                    }
                }
                context.stroke(grid, with: .color(gridColor), lineWidth: 0.65)

                let online = regions.filter(\.hasOnline)
                if online.count >= 2 {
                    let anchor = online[0]
                    for target in online.dropFirst().prefix(6) {
                        let pts3D = EarthGeoMath.geodesicPointsSIMD(
                            fromLat: anchor.latitude, fromLon: anchor.longitude,
                            toLat: target.latitude, toLon: target.longitude,
                            radius: 1.0,
                            liftHeight: 0.0,
                            steps: 36
                        )
                        var arc = Path()
                        var prevScreen: CGPoint?
                        for v3 in pts3D {
                            let lat = asin(max(-1.0, min(1.0, Double(v3.y)))) * 180.0 / .pi
                            let lon = atan2(Double(v3.x), Double(v3.z)) * 180.0 / .pi
                            let pt = screenPoint(lat: lat, lon: lon, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, viewSize: canvasSize)
                            if let prev = prevScreen, abs(pt.x - prev.x) < mapW * 0.45 {
                                arc.addLine(to: pt)
                            } else {
                                arc.move(to: pt)
                            }
                            prevScreen = pt
                        }
                        context.stroke(
                            arc,
                            with: .color(Color.rxSeries2.opacity(isDark ? 0.35 : 0.25)),
                            style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                        )
                        context.stroke(
                            arc,
                            with: .color(Color.rxSeries2.opacity(0.90)),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 4])
                        )
                    }
                }

                for region in regions {
                    let pt = screenPoint(lat: region.latitude, lon: region.longitude, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, viewSize: canvasSize)
                    let selected = region.code == selectedRegionCode
                    let dotColor: Color = region.hasOnline ? (selected ? .rxAccent : .rxSeries2) : .secondary
                    if region.hasOnline {
                        let haloR: CGFloat = selected ? 11 : 8
                        context.fill(
                            Path(ellipseIn: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2)),
                            with: .color(dotColor.opacity(0.28))
                        )
                    }
                    let coreR: CGFloat = selected ? 4.2 : 3.2
                    context.fill(
                        Path(ellipseIn: CGRect(x: pt.x - coreR, y: pt.y - coreR, width: coreR * 2, height: coreR * 2)),
                        with: .color(dotColor)
                    )
                }
            }

            ForEach(regions) { region in
                let pt = screenPoint(lat: region.latitude, lon: region.longitude, wrappedU: wrappedU, clampedV: clampedV, mapW: mapW, mapH: mapH, viewSize: size)
                let selected = region.code == selectedRegionCode
                if pt.x > -40, pt.x < size.width + 40, pt.y > -20, pt.y < size.height + 20 {
                    Button {
                        onSelectRegion(region.code)
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(region.hasOnline ? (selected ? Color.rxAccent : Color.rxSeries2) : Color.secondary)
                                .frame(width: 5.5, height: 5.5)
                            Text(region.code)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                            Text("\(region.onlineCount)/\(region.totalCount)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.76))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color(red: 0.06, green: 0.08, blue: 0.13).opacity(0.86), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                (selected ? Color.rxAccent : Color.rxSeries2).opacity(selected ? 0.95 : 0.58),
                                lineWidth: selected ? 1.2 : 0.7
                            )
                        )
                        .shadow(color: Color.black.opacity(0.32), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                    .position(x: pt.x, y: pt.y - 17)
                    .zIndex(selected ? 10 : 1)
                }
            }
        }
    }

    private func screenPoint(
        lat: Double, lon: Double,
        wrappedU: Double, clampedV: Double,
        mapW: Double, mapH: Double,
        viewSize: CGSize
    ) -> CGPoint {
        let du = MobileInteractiveFlatEarthMapView.shortestDeltaU(from: wrappedU, to: MobileInteractiveFlatEarthMapView.u(forLon: lon))
        let dv = MobileInteractiveFlatEarthMapView.v(forLat: lat) - clampedV
        return CGPoint(
            x: Double(viewSize.width) * 0.5 + du * mapW,
            y: Double(viewSize.height) * 0.5 + dv * mapH
        )
    }
}
