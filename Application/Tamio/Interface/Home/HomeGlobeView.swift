//
//  HomeGlobeView.swift
//  Tamio (macOS)
//
//  Native Apple region visualization for the Home Fleet Overview:
//  - `3D Globe` mode:
//    * macOS 15+: Native RealityKit (`RealityView`) Metal PBR 3D Earth using
//      bundled public-domain NASA Blue Marble (day), NASA VIIRS Black Marble
//      (night city lights), topographic normal map, and ocean roughness mask,
//      with 3D geodesic tubes, glowing surface beacons, synchronized Rayleigh
//      atmospheric corona, crisp interactive SwiftUI region badges, inertia
//      drag-rotation, pinch-to-zoom, Option/Cmd-scroll zoom, and +/-/World controls.
//    * macOS 14 and large fleets: SceneKit redraws only when the scene changes.
//      It shares the bundled
//      NASA textures, zoom controls, and inertia drag-rotation.
//  - `Map` mode:
//    * Direct AppKit `MKMapView` with unrestricted full-world zoom-out (`MKMapRect.world`),
//      native pinch zoom, Option/Cmd-scroll zoom, pass-through Home scrolling,
//      and unified +/-/World overview controls.
//

import AppKit
import Foundation
import MachineStatusView
import MapKit
import Observation
import RealityKit
import SceneKit
import simd
import SwiftUI
import TamioDesign
import TamioModule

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

/// Keep animation work tied to a gesture or transition so both 3D renderers
/// can leave the scene untouched between interactions.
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

struct HomeGlobeMapView: View, Equatable {
    let regions: [FleetRegionSummary]
    let style: HomeGlobeStyle
    let selectedRegionCode: String?
    let resetToken: Int
    let isVisible: Bool
    let usesOnDemandGlobe: Bool
    let onSelectRegion: (String) -> Void

    nonisolated static func == (lhs: HomeGlobeMapView, rhs: HomeGlobeMapView) -> Bool {
        lhs.regions == rhs.regions
            && lhs.style == rhs.style
            && lhs.selectedRegionCode == rhs.selectedRegionCode
            && lhs.resetToken == rhs.resetToken
            && lhs.isVisible == rhs.isVisible
            && lhs.usesOnDemandGlobe == rhs.usesOnDemandGlobe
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
                InteractiveFlatEarthMapView(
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
                .strokeBorder(Color.rxHairline, lineWidth: 0.6)
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: style)
    }

    @ViewBuilder
    private var globeViewport: some View {
        if #available(macOS 15.0, *), !usesOnDemandGlobe {
            RealityKitEarthView(
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                resetToken: resetToken,
                zoomCommand: zoomCommand,
                isDark: colorScheme == .dark,
                reduceMotion: reduceMotion,
                isVisible: isVisible,
                onSelectRegion: onSelectRegion
            )
        } else {
            SceneKitEarthView(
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
            zoomPillButton(systemImage: "plus", help: String(localized: "Zoom In")) {
                issueZoom(.zoomIn)
            }
            Divider()
                .frame(height: 12)
                .opacity(0.35)
            zoomPillButton(systemImage: "minus", help: String(localized: "Zoom Out")) {
                issueZoom(.zoomOut)
            }
            Divider()
                .frame(height: 12)
                .opacity(0.35)
            zoomPillButton(systemImage: "globe", help: String(localized: "World Overview")) {
                if let selected = selectedRegionCode {
                    onSelectRegion(selected)
                }
                issueZoom(.worldOverview)
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 6, y: 2)
    }

    private func zoomPillButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func issueZoom(_ action: GlobeZoomAction) {
        zoomCommand = GlobeZoomCommand(id: nextZoomID, action: action)
        nextZoomID += 1
    }
}

// MARK: - macOS 15+ Native RealityKit PBR 3D Earth (NASA Blue & Black Marble)

@available(macOS 15.0, *)
@MainActor
@Observable
private final class RealityGlobeOverlayState {
    var earthScreenRadius: CGFloat = 95
}

@available(macOS 15.0, *)
@MainActor
private final class RealityGlobeEngine {
    static let fovDegrees: Double = 36.0
    static let minCameraZ: Double = 1.72
    static let defaultCameraZ: Double = 3.78
    static let focusCameraZ: Double = 2.65
    static let worldOverviewCameraZ: Double = 4.45
    static let maxCameraZ: Double = 6.20

    let overlayState = RealityGlobeOverlayState()

    // Scene entities (created once inside RealityView make closure)
    private var rootEntity: Entity?
    private var pitchEntity: Entity?
    private var yawEntity: Entity?
    private var earthMeshEntity: ModelEntity?
    private var arcsEntity: Entity?
    private var markersEntity: Entity?
    private var cameraEntity: PerspectiveCamera?
    private var keyLight: DirectionalLight?
    private var fillLight: DirectionalLight?
    private let motion = GlobeMotion()

    // Cached PBR materials (built once per appearance)
    private var darkMaterial: PhysicallyBasedMaterial?
    private var lightMaterial: PhysicallyBasedMaterial?

    // Continuous motion & camera state
    private var yaw: Double = -116.0 * .pi / 180.0
    private var pitch: Double = 18.0 * .pi / 180.0
    private var velocityYaw: Double = 0
    private var velocityPitch: Double = 0
    private var targetYaw: Double?
    private var targetPitch: Double?
    private var cameraZ: Double = defaultCameraZ
    private var targetCameraZ: Double = defaultCameraZ
    private var isDragging = false
    private var pinchBaseCameraZ: Double?

    // Synced inputs
    private var regions: [FleetRegionSummary] = []
    private var selectedCode: String?
    private var lastResetToken = 0
    private var lastZoomCommandID = 0
    private var lastIsDark: Bool?
    private var reduceMotion = false
    private var isVisible = true
    private var textureLoadTask: Task<Void, Never>?
    private var viewSize: CGSize = .zero
    private var lastCoronaState: (Double, CGFloat)?

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible {
            updateMotion()
        } else {
            motion.stop()
        }
    }

    func attach(to content: inout RealityViewCameraContent, regions: [FleetRegionSummary], selectedCode: String?, isDark: Bool, reduceMotion: Bool) {
        self.regions = regions
        self.selectedCode = selectedCode
        self.reduceMotion = reduceMotion

        content.camera = .virtual

        let cam = PerspectiveCamera()
        cam.camera.fieldOfViewInDegrees = Float(Self.fovDegrees)
        cam.camera.near = 0.05
        cam.camera.far = 30.0
        cam.position = [0, 0, Float(cameraZ)]
        cam.look(at: [0, 0, 0], from: [0, 0, Float(cameraZ)], relativeTo: nil)
        content.add(cam)
        cameraEntity = cam

        // Balanced 3-point studio lighting so NASA continents & ocean reflections shine 24/7
        let key = DirectionalLight()
        key.light.color = NSColor(srgbRed: 1.0, green: 0.99, blue: 0.96, alpha: 1.0)
        key.light.intensity = isDark ? 2600 : 4400
        key.look(at: [0, 0, 0], from: [-2.4, 1.9, 3.6], relativeTo: nil)
        content.add(key)
        keyLight = key

        let fill = DirectionalLight()
        fill.light.color = NSColor(srgbRed: 0.72, green: 0.86, blue: 1.0, alpha: 1.0)
        fill.light.intensity = isDark ? 1550 : 2100
        fill.look(at: [0, 0, 0], from: [2.8, -1.2, 2.5], relativeTo: nil)
        content.add(fill)
        fillLight = fill

        let rim = DirectionalLight()
        rim.light.color = NSColor(srgbRed: 0.44, green: 0.78, blue: 1.0, alpha: 1.0)
        rim.light.intensity = 1750
        rim.look(at: [0, 0, 0], from: [0.0, 1.8, -2.6], relativeTo: nil)
        content.add(rim)

        let root = Entity()
        let pitchNode = Entity()
        let yawNode = Entity()

        let sphereMesh = MeshResource.generateSphere(radius: 1.0)
        let earthMat = immediateEarthMaterial(isDark: isDark)
        let earthEntity = ModelEntity(mesh: sphereMesh, materials: [earthMat])
        // RealityKit's generateSphere maps u=0.5 (lon 0°) to -X; +90° around Y aligns it to +Z.
        earthEntity.orientation = simd_quatf(angle: .pi / 2, axis: [0, 1, 0])
        yawNode.addChild(earthEntity)

        let arcs = Entity()
        let markers = Entity()
        yawNode.addChild(arcs)
        yawNode.addChild(markers)
        pitchNode.addChild(yawNode)
        root.addChild(pitchNode)
        content.add(root)

        rootEntity = root
        pitchEntity = pitchNode
        yawEntity = yawNode
        earthMeshEntity = earthEntity
        arcsEntity = arcs
        markersEntity = markers
        lastIsDark = isDark

        let initial = overviewAngles(for: regions)
        pitch = Double(initial.pitch)
        yaw = Double(initial.yaw)
        cameraZ = Self.defaultCameraZ
        targetCameraZ = Self.defaultCameraZ
        applyTransforms()
        rebuildOverlays()
        ensureEarthTexturesLoaded(isDark: isDark)

        updateMotion()
    }

    func detach() {
        textureLoadTask?.cancel()
        textureLoadTask = nil
        motion.stop()
    }

    func setViewSize(_ size: CGSize) {
        guard size != viewSize, size.width > 10, size.height > 10 else { return }
        viewSize = size
        updateCoronaIfNeeded(force: true)
    }

    func sync(
        regions: [FleetRegionSummary],
        selectedCode: String?,
        resetToken: Int,
        zoomCommand: GlobeZoomCommand?,
        isDark: Bool,
        reduceMotion: Bool
    ) {
        self.reduceMotion = reduceMotion

        if lastIsDark != isDark {
            lastIsDark = isDark
            earthMeshEntity?.model?.materials = [immediateEarthMaterial(isDark: isDark)]
            ensureEarthTexturesLoaded(isDark: isDark)
            keyLight?.light.intensity = isDark ? 2600 : 4400
            fillLight?.light.intensity = isDark ? 1550 : 2100
        }

        let hadNoRegions = self.regions.isEmpty
        let dataChanged = regions != self.regions || selectedCode != self.selectedCode
        self.regions = regions

        if dataChanged {
            let selectionChanged = selectedCode != self.selectedCode
            self.selectedCode = selectedCode
            rebuildOverlays()

            if selectionChanged {
                if let code = selectedCode, let region = regions.first(where: { $0.code == code }) {
                    let angles = EarthGeoMath.earthRigAngles(focusingLat: region.latitude, lon: region.longitude)
                    flyTo(pitch: Double(angles.pitch), yaw: Double(angles.yaw), cameraZ: Self.focusCameraZ)
                } else {
                    let focus = overviewAngles(for: regions)
                    flyTo(pitch: Double(focus.pitch), yaw: Double(focus.yaw), cameraZ: Self.defaultCameraZ)
                }
            }
        }

        if hadNoRegions, !regions.isEmpty, selectedCode == nil {
            let focus = overviewAngles(for: regions)
            flyTo(pitch: Double(focus.pitch), yaw: Double(focus.yaw), cameraZ: Self.defaultCameraZ)
        }

        if resetToken != lastResetToken {
            lastResetToken = resetToken
            if selectedCode == nil {
                let focus = overviewAngles(for: regions)
                flyTo(pitch: Double(focus.pitch), yaw: Double(focus.yaw), cameraZ: Self.defaultCameraZ)
            }
        }

        if let cmd = zoomCommand, cmd.id != lastZoomCommandID {
            lastZoomCommandID = cmd.id
            applyZoomAction(cmd.action)
        }
    }

    func applyZoomAction(_ action: GlobeZoomAction) {
        switch action {
        case .zoomIn:
            targetCameraZ = max(Self.minCameraZ, targetCameraZ * 0.76)
        case .zoomOut:
            targetCameraZ = min(Self.maxCameraZ, targetCameraZ * 1.32)
        case .worldOverview:
            let focus = overviewAngles(for: regions)
            flyTo(pitch: Double(focus.pitch), yaw: Double(focus.yaw), cameraZ: Self.worldOverviewCameraZ)
        }
        if reduceMotion {
            cameraZ = targetCameraZ
            applyTransforms()
            updateCoronaIfNeeded(force: true)
        } else {
            updateMotion()
        }
    }

    func handleDragChanged(dx: CGFloat, dy: CGFloat) {
        isDragging = true
        targetYaw = nil
        targetPitch = nil
        velocityYaw = 0
        velocityPitch = 0
        let zoomScale = min(1.15, max(0.42, (cameraZ - 1.0) / 2.6))
        let sens = 0.0085 * zoomScale
        yaw += Double(dx) * sens
        pitch = max(-1.18, min(1.18, pitch + Double(dy) * sens))
        applyTransforms()
    }

    func handleDragEnded(velocityX: CGFloat, velocityY: CGFloat) {
        isDragging = false
        guard !reduceMotion else { return }
        let zoomScale = min(1.1, max(0.45, (cameraZ - 1.0) / 2.6))
        velocityYaw = max(-0.16, min(0.16, Double(velocityX) * 0.00018 * zoomScale))
        velocityPitch = max(-0.10, min(0.10, Double(velocityY) * 0.00018 * zoomScale))
        updateMotion()
    }

    func handlePinchChanged(magnification: CGFloat) {
        if pinchBaseCameraZ == nil {
            pinchBaseCameraZ = cameraZ
        }
        let base = pinchBaseCameraZ ?? cameraZ
        let clampedMag = max(0.25, min(4.0, Double(magnification)))
        let next = max(Self.minCameraZ, min(Self.maxCameraZ, base / clampedMag))
        cameraZ = next
        targetCameraZ = next
        applyTransforms()
        updateCoronaIfNeeded(force: true)
    }

    func handlePinchEnded() {
        pinchBaseCameraZ = nil
    }

    func handleModifierScroll(deltaY: CGFloat) {
        let factor = exp(Double(-deltaY) * 0.015)
        targetCameraZ = max(Self.minCameraZ, min(Self.maxCameraZ, targetCameraZ * factor))
        if reduceMotion {
            cameraZ = targetCameraZ
            applyTransforms()
            updateCoronaIfNeeded(force: true)
        } else {
            updateMotion()
        }
    }

    func regionCode(from tappedEntity: Entity) -> String? {
        var current: Entity? = tappedEntity
        while let node = current {
            if node.name.hasPrefix("region.") {
                return String(node.name.dropFirst("region.".count))
            }
            current = node.parent
        }
        return nil
    }

    private func flyTo(pitch targetP: Double, yaw targetY: Double, cameraZ targetZ: Double) {
        velocityYaw = 0
        velocityPitch = 0
        targetCameraZ = max(Self.minCameraZ, min(Self.maxCameraZ, targetZ))
        if reduceMotion {
            pitch = targetP
            yaw = targetY
            cameraZ = targetCameraZ
            targetPitch = nil
            targetYaw = nil
            applyTransforms()
            updateCoronaIfNeeded(force: true)
        } else {
            targetPitch = targetP
            targetYaw = targetY
            updateMotion()
        }
    }

    private var hasMotion: Bool {
        cameraZ != targetCameraZ
            || (!isDragging && (targetYaw != nil || abs(velocityYaw) > 0.00025 || abs(velocityPitch) > 0.00025))
    }

    private func updateMotion() {
        guard isVisible, hasMotion else { return }
        motion.start { [weak self] elapsed in self?.stepFrame(dt: elapsed) ?? false }
    }

    private func stepFrame(dt rawDt: TimeInterval) -> Bool {
        guard hasMotion else { return false }
        let dt = min(0.05, max(0.001, rawDt))

        if abs(cameraZ - targetCameraZ) > 0.0015 {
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
                if abs(dy) < 0.0018, abs(dp) < 0.0018 {
                    yaw = ty
                    pitch = tp
                    targetYaw = nil
                    targetPitch = nil
                }
            } else if abs(velocityYaw) > 0.00025 || abs(velocityPitch) > 0.00025 {
                yaw += velocityYaw
                pitch = max(-1.18, min(1.18, pitch + velocityPitch))
                let decay = pow(0.91, dt * 60.0)
                velocityYaw *= decay
                velocityPitch *= decay
            }
        }

        applyTransforms()
        updateCoronaIfNeeded(force: false)
        return hasMotion
    }

    private func applyTransforms() {
        pitchEntity?.orientation = simd_quatf(angle: Float(pitch), axis: [1, 0, 0])
        yawEntity?.orientation = simd_quatf(angle: Float(yaw), axis: [0, 1, 0])
        cameraEntity?.position = [0, 0, Float(cameraZ)]
    }

    private func updateCoronaIfNeeded(force: Bool) {
        guard viewSize.height > 10 else { return }
        if !force, let prev = lastCoronaState,
           abs(prev.0 - cameraZ) < 0.001,
           prev.1 == viewSize.height
        {
            return
        }
        lastCoronaState = (cameraZ, viewSize.height)
        overlayState.earthScreenRadius = EarthGeoMath.projectedEarthRadius(
            cameraZ: cameraZ,
            fovDegrees: Self.fovDegrees,
            viewHeight: viewSize.height
        )
    }

    private func overviewAngles(for regions: [FleetRegionSummary]) -> (pitch: CGFloat, yaw: CGFloat) {
        let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
        if let center = EarthGeoMath.centroid(of: coords) {
            return EarthGeoMath.earthRigAngles(focusingLat: center.lat, lon: center.lon)
        }
        return EarthGeoMath.earthRigAngles(focusingLat: 22.0, lon: 118.0)
    }

    private func shortestAngleDelta(from current: Double, to target: Double) -> Double {
        var d = (target - current).truncatingRemainder(dividingBy: .pi * 2)
        if d > .pi { d -= .pi * 2 }
        if d < -.pi { d += .pi * 2 }
        return d
    }

    private func immediateEarthMaterial(isDark: Bool) -> PhysicallyBasedMaterial {
        if isDark, let cached = darkMaterial { return cached }
        if !isDark, let cached = lightMaterial { return cached }
        if let pack = EarthTextureCache.shared.cachedTextures(isDark: isDark) {
            return makeEarthMaterial(from: pack, isDark: isDark)
        }
        var placeholder = PhysicallyBasedMaterial()
        placeholder.metallic = .init(floatLiteral: 0.0)
        placeholder.roughness = .init(floatLiteral: 0.65)
        placeholder.baseColor = .init(tint: isDark
            ? NSColor(srgbRed: 0.08, green: 0.16, blue: 0.30, alpha: 1)
            : NSColor(srgbRed: 0.25, green: 0.52, blue: 0.82, alpha: 1))
        return placeholder
    }

    private func ensureEarthTexturesLoaded(isDark: Bool) {
        if isDark, darkMaterial != nil { return }
        if !isDark, lightMaterial != nil { return }
        textureLoadTask?.cancel()
        textureLoadTask = Task { @MainActor [weak self] in
            let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark)
            guard !Task.isCancelled, let self else { return }
            let mat = makeEarthMaterial(from: pack, isDark: isDark)
            if lastIsDark == isDark {
                earthMeshEntity?.model?.materials = [mat]
            }
        }
    }

    private func makeEarthMaterial(from pack: EarthTexturePack, isDark: Bool) -> PhysicallyBasedMaterial {
        if isDark, let cached = darkMaterial { return cached }
        if !isDark, let cached = lightMaterial { return cached }

        var mat = PhysicallyBasedMaterial()
        mat.metallic = .init(floatLiteral: 0.0)

        if let baseTex = try? TextureResource(image: pack.diffuse, options: .init(semantic: .color)) {
            mat.baseColor = .init(texture: .init(baseTex))
            if !isDark {
                mat.emissiveColor = .init(texture: .init(baseTex))
                mat.emissiveIntensity = 0.24
            }
        }
        if let normalCG = pack.normal,
           let normalTex = try? TextureResource(image: normalCG, options: .init(semantic: .normal))
        {
            mat.normal = .init(texture: .init(normalTex))
        }
        if let roughTex = try? TextureResource(image: pack.roughness, options: .init(semantic: .raw)) {
            mat.roughness = .init(texture: .init(roughTex))
        } else {
            mat.roughness = .init(floatLiteral: 0.65)
        }
        if isDark, let emitCG = pack.emission,
           let emitTex = try? TextureResource(image: emitCG, options: .init(semantic: .color))
        {
            mat.emissiveColor = .init(texture: .init(emitTex))
            mat.emissiveIntensity = 2.35
        }

        if isDark {
            darkMaterial = mat
        } else {
            lightMaterial = mat
        }
        return mat
    }

    private func rebuildOverlays() {
        guard let arcsRoot = arcsEntity, let markersRoot = markersEntity else { return }
        arcsRoot.children.removeAll()
        markersRoot.children.removeAll()

        // 3D elevated geodesic flight arcs between online regions
        let online = regions.filter(\.hasOnline)
        if online.count >= 2 {
            let anchor = online[0]
            var arcMat = UnlitMaterial(color: NSColor(srgbRed: 0.38, green: 0.80, blue: 1.0, alpha: 1.0))
            arcMat.blending = .transparent(opacity: .init(floatLiteral: 0.86))

            for target in online.dropFirst().prefix(6) {
                let pts = EarthGeoMath.geodesicPointsSIMD(
                    fromLat: anchor.latitude, fromLon: anchor.longitude,
                    toLat: target.latitude, toLon: target.longitude,
                    radius: 1.008,
                    liftHeight: 0.10,
                    steps: 36
                )
                if let tubeMesh = try? EarthGeoMath.makeRealityTubeMesh(points: pts, radius: 0.0038, radialSegments: 6) {
                    arcsRoot.addChild(ModelEntity(mesh: tubeMesh, materials: [arcMat]))
                }
            }
        }

        // 3D glowing beacons + 3D BillboardComponent pill badges welded directly to geographic coordinates
        for region in regions {
            let isSelected = region.code == selectedCode
            let tint: NSColor = region.hasOnline
                ? (isSelected
                    ? NSColor(srgbRed: 0.62, green: 0.56, blue: 1.0, alpha: 1.0)
                    : NSColor(srgbRed: 0.36, green: 0.84, blue: 1.0, alpha: 1.0))
                : NSColor.systemGray

            let pos = EarthGeoMath.positionSIMD(lat: region.latitude, lon: region.longitude, radius: 1.012)
            let outward = simd_normalize(pos)

            let markerRoot = Entity()
            markerRoot.name = "region.\(region.code)"
            markerRoot.position = pos

            let dotRadius: Float = isSelected ? 0.025 : 0.019
            let dotEntity = ModelEntity(mesh: .generateSphere(radius: dotRadius), materials: [UnlitMaterial(color: tint)])
            dotEntity.name = "region.\(region.code)"
            dotEntity.components.set(InputTargetComponent())
            dotEntity.components.set(CollisionComponent(shapes: [.generateSphere(radius: 0.048)]))
            markerRoot.addChild(dotEntity)

            if region.hasOnline {
                let haloMesh = MeshResource.generateSphere(radius: isSelected ? 0.044 : 0.032)
                var haloMat = UnlitMaterial(color: tint)
                haloMat.blending = .transparent(opacity: .init(floatLiteral: 0.30))
                markerRoot.addChild(ModelEntity(mesh: haloMesh, materials: [haloMat]))
            }

            // Crisp 4x-resolution 3D Billboard badge plane physically anchored to this geographic point.
            if let badge = Self.renderBadgeCGImage(
                   code: region.code,
                   countText: "\(region.onlineCount)/\(region.totalCount)",
                   tint: tint,
                   selected: isSelected
               ),
               let tex = try? TextureResource(image: badge.image, options: .init(semantic: .color))
            {
                let badgeHeight: Float = isSelected ? 0.135 : 0.115
                let badgeWidth: Float = badgeHeight * Float(badge.aspect)
                let planeMesh = MeshResource.generatePlane(width: badgeWidth, height: badgeHeight)
                var badgeMat = UnlitMaterial()
                badgeMat.color = .init(tint: .white, texture: .init(tex))
                badgeMat.blending = .transparent(opacity: .init(floatLiteral: 1.0))
                badgeMat.opacityThreshold = 0.04

                let badgeEntity = ModelEntity(mesh: planeMesh, materials: [badgeMat])
                badgeEntity.name = "region.\(region.code)"
                // Sit slightly outward along the surface normal so the pill never clips into the globe.
                badgeEntity.position = outward * (isSelected ? 0.115 : 0.095)
                badgeEntity.components.set(BillboardComponent())
                badgeEntity.components.set(InputTargetComponent())
                badgeEntity.components.set(CollisionComponent(shapes: [.generateBox(width: badgeWidth, height: badgeHeight, depth: 0.03)]))
                markerRoot.addChild(badgeEntity)
            }

            markersRoot.addChild(markerRoot)
        }
    }

    /// Renders a razor-sharp 4x Retina pill badge CGImage with transparent corners for RealityKit `BillboardComponent`.
    private static func renderBadgeCGImage(code: String, countText: String, tint: NSColor, selected: Bool) -> (image: CGImage, aspect: CGFloat)? {
        let codeFont = NSFont.monospacedSystemFont(ofSize: 34, weight: .bold)
        let countFont = NSFont.monospacedSystemFont(ofSize: 30, weight: .medium)
        let codeAttr: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: NSColor.white]
        let countAttr: [NSAttributedString.Key: Any] = [.font: countFont, .foregroundColor: NSColor.white.withAlphaComponent(0.78)]

        let codeSize = (code as NSString).size(withAttributes: codeAttr)
        let countSize = (countText as NSString).size(withAttributes: countAttr)
        let padX: CGFloat = 24
        let padY: CGFloat = 14
        let dotD: CGFloat = 18
        let gap: CGFloat = 14

        let w = Int(ceil(padX * 2 + dotD + gap + codeSize.width + gap * 0.8 + countSize.width))
        let h = Int(ceil(max(codeSize.height, countSize.height) + padY * 2))
        guard w > 4, h > 4 else { return nil }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let bounds = NSRect(x: 0, y: 0, width: w, height: h)
        let pillRect = bounds.insetBy(dx: 3, dy: 3)
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height * 0.5, yRadius: pillRect.height * 0.5)
        NSColor(srgbRed: 0.05, green: 0.07, blue: 0.12, alpha: 0.90).setFill()
        pill.fill()
        tint.withAlphaComponent(selected ? 0.98 : 0.72).setStroke()
        pill.lineWidth = selected ? 4.5 : 3.0
        pill.stroke()

        let dotRect = NSRect(x: padX, y: (bounds.height - dotD) * 0.5, width: dotD, height: dotD)
        tint.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let codeX = padX + dotD + gap
        (code as NSString).draw(at: NSPoint(x: codeX, y: (bounds.height - codeSize.height) * 0.5), withAttributes: codeAttr)
        let countX = codeX + codeSize.width + gap * 0.8
        (countText as NSString).draw(at: NSPoint(x: countX, y: (bounds.height - countSize.height) * 0.5), withAttributes: countAttr)

        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return (cg, CGFloat(w) / CGFloat(h))
    }
}

@available(macOS 15.0, *)
private struct RealityKitEarthView: View {
    let regions: [FleetRegionSummary]
    let selectedRegionCode: String?
    let resetToken: Int
    let zoomCommand: GlobeZoomCommand?
    let isDark: Bool
    let reduceMotion: Bool
    let isVisible: Bool
    let onSelectRegion: (String) -> Void

    @State private var engine = RealityGlobeEngine()
    @State private var lastDragLocation: CGPoint?
    @State private var isHovering = false
    @State private var scrollMonitor: Any?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Deep space backdrop + synchronized Rayleigh atmospheric corona
                EarthSpaceBackdrop(
                    overlayState: engine.overlayState,
                    isDark: isDark
                )

                // Native Metal PBR RealityKit 3D Earth with 3D-anchored Billboard badges
                RealityView { content in
                    engine.attach(
                        to: &content,
                        regions: regions,
                        selectedCode: selectedRegionCode,
                        isDark: isDark,
                        reduceMotion: reduceMotion
                    )
                } update: { _ in
                    engine.sync(
                        regions: regions,
                        selectedCode: selectedRegionCode,
                        resetToken: resetToken,
                        zoomCommand: zoomCommand,
                        isDark: isDark,
                        reduceMotion: reduceMotion
                    )
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            if let prev = lastDragLocation {
                                engine.handleDragChanged(
                                    dx: value.location.x - prev.x,
                                    dy: value.location.y - prev.y
                                )
                            }
                            lastDragLocation = value.location
                        }
                        .onEnded { value in
                            lastDragLocation = nil
                            engine.handleDragEnded(
                                velocityX: value.velocity.width,
                                velocityY: value.velocity.height
                            )
                        }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            engine.handlePinchChanged(magnification: value.magnification)
                        }
                        .onEnded { _ in
                            engine.handlePinchEnded()
                        }
                )
                .simultaneousGesture(
                    SpatialTapGesture()
                        .targetedToAnyEntity()
                        .onEnded { value in
                            if let code = engine.regionCode(from: value.entity) {
                                onSelectRegion(code)
                            }
                        }
                )
            }
            .onAppear {
                engine.setViewSize(geo.size)
                installModifierScrollMonitor()
            }
            .onChange(of: geo.size) { _, newSize in
                engine.setViewSize(newSize)
            }
            .onChange(of: isVisible, initial: true) { _, visible in
                engine.setVisible(visible)
            }
            .onHover { hovering in
                isHovering = hovering
            }
            .onDisappear {
                engine.setVisible(false)
                removeModifierScrollMonitor()
                engine.detach()
            }
        }
    }

    private func installModifierScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isHovering else { return event }
            let mods = event.modifierFlags.intersection([.option, .command])
            guard !mods.isEmpty else { return event }
            engine.handleModifierScroll(deltaY: event.scrollingDeltaY)
            return nil
        }
    }

    private func removeModifierScrollMonitor() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
    }
}

@available(macOS 15.0, *)
private struct EarthSpaceBackdrop: View {
    let overlayState: RealityGlobeOverlayState
    let isDark: Bool

    var body: some View {
        let r = max(40, overlayState.earthScreenRadius)
        ZStack {
            RadialGradient(
                colors: isDark
                    ? [Color(red: 0.06, green: 0.11, blue: 0.21), Color(red: 0.025, green: 0.04, blue: 0.08)]
                    : [Color(red: 0.85, green: 0.91, blue: 0.98), Color(red: 0.72, green: 0.82, blue: 0.94)],
                center: .center,
                startRadius: r * 0.4,
                endRadius: max(220, r * 2.2)
            )

            // Horizon-matched Rayleigh atmospheric corona behind the Earth silhouette
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: Color(red: 0.30, green: 0.68, blue: 1.0).opacity(0.0), location: 0.72),
                            .init(color: Color(red: 0.34, green: 0.74, blue: 1.0).opacity(isDark ? 0.56 : 0.42), location: 0.87),
                            .init(color: Color(red: 0.24, green: 0.60, blue: 1.0).opacity(isDark ? 0.20 : 0.14), location: 0.94),
                            .init(color: Color.clear, location: 1.0),
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: r * 1.15
                    )
                )
                .frame(width: r * 2.30, height: r * 2.30)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - macOS 14 Seamless SceneKit Fallback (Exact Same NASA Textures + Full Zoom)

private final class TamioGlobeSCNView: SCNView {
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnded: ((CGFloat, CGFloat) -> Void)?
    var onTapPoint: ((CGPoint) -> Void)?
    var onZoomScale: ((CGFloat) -> Void)?

    private var lastLocation: NSPoint?
    private var lastDelta: CGPoint = .zero
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        lastLocation = convert(event.locationInWindow, from: nil)
        lastDelta = .zero
        dragged = false
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if let prev = lastLocation {
            let dx = loc.x - prev.x
            let dy = loc.y - prev.y
            if abs(dx) > 0.5 || abs(dy) > 0.5 {
                dragged = true
                lastDelta = CGPoint(x: dx, y: dy)
                onDragDelta?(dx, dy)
            }
        }
        lastLocation = loc
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        let loc = convert(event.locationInWindow, from: nil)
        if !dragged {
            onTapPoint?(loc)
        } else {
            onDragEnded?(lastDelta.x, lastDelta.y)
        }
        lastLocation = nil
        dragged = false
    }

    override func magnify(with event: NSEvent) {
        let factor = CGFloat(exp(-event.magnification))
        onZoomScale?(factor)
    }

    /// Forward plain vertical scroll to the enclosing Home ScrollView; Option/Cmd+scroll zooms!
    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.option, .command])
        if !mods.isEmpty {
            let factor = CGFloat(exp(Double(-event.scrollingDeltaY) * 0.015))
            onZoomScale?(factor)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

private struct SceneKitEarthView: NSViewRepresentable {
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

    func makeNSView(context: Context) -> TamioGlobeSCNView {
        let view = TamioGlobeSCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        // 4x MSAA keeps the whole 60-card page below 60 fps while scrolling;
        // 2x retains useful edge quality for the textured globe at much lower
        // render cost.
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = false
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        context.coordinator.setupScene(in: view, isDark: isDark, regions: regions, reduceMotion: reduceMotion)

        view.onDragDelta = { [weak coord = context.coordinator] dx, dy in
            coord?.handleDrag(dx: dx, dy: dy)
        }
        view.onDragEnded = { [weak coord = context.coordinator] vx, vy in
            coord?.handleDragEnded(vx: vx, vy: vy)
        }
        view.onZoomScale = { [weak coord = context.coordinator] factor in
            coord?.handleZoomFactor(factor)
        }
        view.onTapPoint = { [weak coord = context.coordinator, weak view] pt in
            guard let view else { return }
            coord?.handleTap(at: pt, in: view)
        }
        return view
    }

    static func dismantleNSView(_: TamioGlobeSCNView, coordinator: Coordinator) {
        coordinator.stopMotion()
    }

    func updateNSView(_: TamioGlobeSCNView, context: Context) {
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

    @MainActor
    private final class RenderState {
        static let minCameraZ: CGFloat = 1.48
        static let defaultCameraZ: CGFloat = 3.30
        static let maxCameraZ: CGFloat = 5.60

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
        private var targetCameraZ: CGFloat = defaultCameraZ
        private var currentCameraZ: CGFloat = defaultCameraZ
        private var isUserDragging = false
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
            targetCameraZ = cameraZ
            currentCameraZ = cameraZ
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

        func setTarget(pitch: CGFloat, yaw: CGFloat, cameraZ: CGFloat) {
            let instant = reduceMotion
            let clampedZ = max(Self.minCameraZ, min(Self.maxCameraZ, cameraZ))
            targetPitch = instant ? nil : pitch
            targetYaw = instant ? nil : yaw
            targetCameraZ = clampedZ
            velocityYaw = 0
            velocityPitch = 0
            if instant {
                self.pitch = pitch
                self.yaw = yaw
                currentCameraZ = clampedZ
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: clampedZ)
            } else {
                updateMotion()
            }
        }

        func multiplyZoom(by factor: CGFloat) {
            targetCameraZ = max(Self.minCameraZ, min(Self.maxCameraZ, targetCameraZ * factor))
            if reduceMotion {
                currentCameraZ = targetCameraZ
                applyImmediate(pitch: pitch, yaw: yaw, cameraZ: currentCameraZ)
            } else {
                updateMotion()
            }
        }

        func handleDrag(dx: CGFloat, dy: CGFloat) {
            isUserDragging = true
            targetYaw = nil
            targetPitch = nil
            velocityYaw = 0
            velocityPitch = 0
            let sens: CGFloat = 0.0085 * min(1.15, max(0.42, (currentCameraZ - 1.0) / 2.3))
            yaw += dx * sens
            pitch = max(-1.18, min(1.18, pitch - dy * sens))
            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: currentCameraZ)
        }

        func handleDragEnded(vx: CGFloat, vy: CGFloat) {
            isUserDragging = false
            guard !reduceMotion else { return }
            velocityYaw = max(-0.18, min(0.18, vx * 0.008))
            velocityPitch = max(-0.12, min(0.12, -vy * 0.008))
            updateMotion()
        }

        private var hasMotion: Bool {
            currentCameraZ != targetCameraZ
                || (!isUserDragging && (targetYaw != nil || abs(velocityYaw) > 0.0003 || abs(velocityPitch) > 0.0003))
        }

        private func updateMotion() {
            guard isVisible, hasMotion else { return }
            motion.start { [weak self] elapsed in self?.stepFrame(elapsed) ?? false }
        }

        private func stepFrame(_ elapsed: TimeInterval) -> Bool {
            guard hasMotion else { return false }
            let dt = CGFloat(min(0.05, max(0.001, elapsed)))
            if abs(currentCameraZ - targetCameraZ) > 0.002 {
                currentCameraZ += (targetCameraZ - currentCameraZ) * min(1.0, dt * 7.0)
            } else {
                currentCameraZ = targetCameraZ
            }

            if !isUserDragging {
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

            applyImmediate(pitch: pitch, yaw: yaw, cameraZ: currentCameraZ)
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
    final class Coordinator {
        var onSelectRegion: (String) -> Void

        private let scene = SCNScene()
        private let pitchNode = SCNNode()
        private let yawNode = SCNNode()
        private let earthSphereNode = SCNNode()
        private let atmosphereNode = SCNNode()
        private let markersContainer = SCNNode()
        private let arcsContainer = SCNNode()
        private let cameraNode = SCNNode()
        private let ambientLight = SCNLight()
        private let renderState: RenderState

        private var lastRegions: [FleetRegionSummary] = []
        private var lastSelectedCode: String?
        private var lastResetToken = 0
        private var lastZoomCommandID = 0
        private var lastIsDark: Bool?

        init(onSelectRegion: @escaping (String) -> Void) {
            self.onSelectRegion = onSelectRegion
            renderState = RenderState(pitchNode: pitchNode, yawNode: yawNode, cameraNode: cameraNode)
        }

        func setupScene(in view: TamioGlobeSCNView, isDark: Bool, regions: [FleetRegionSummary], reduceMotion: Bool) {
            scene.background.contents = NSColor.clear

            let camera = SCNCamera()
            camera.fieldOfView = 36
            camera.zNear = 0.05
            camera.zFar = 30
            cameraNode.camera = camera
            cameraNode.position = SCNVector3(0, 0, RenderState.defaultCameraZ)
            scene.rootNode.addChildNode(cameraNode)

            let keyLightNode = SCNNode()
            let keyLight = SCNLight()
            keyLight.type = .directional
            keyLight.intensity = 1050
            keyLight.color = NSColor(srgbRed: 1.0, green: 0.99, blue: 0.96, alpha: 1.0)
            keyLightNode.light = keyLight
            keyLightNode.eulerAngles = SCNVector3(-0.32, 0.42, 0)
            scene.rootNode.addChildNode(keyLightNode)

            let fillLightNode = SCNNode()
            let fillLight = SCNLight()
            fillLight.type = .directional
            fillLight.intensity = 460
            fillLight.color = NSColor(srgbRed: 0.72, green: 0.86, blue: 1.0, alpha: 1.0)
            fillLightNode.light = fillLight
            fillLightNode.eulerAngles = SCNVector3(0.42, -0.82, 0)
            scene.rootNode.addChildNode(fillLightNode)

            let ambientNode = SCNNode()
            ambientLight.type = .ambient
            ambientLight.intensity = isDark ? 560 : 680
            ambientLight.color = NSColor(srgbRed: 0.82, green: 0.90, blue: 1.0, alpha: 1.0)
            ambientNode.light = ambientLight
            scene.rootNode.addChildNode(ambientNode)

            let sphere = SCNSphere(radius: 1.0)
            sphere.segmentCount = 128
            earthSphereNode.geometry = sphere
            yawNode.addChildNode(earthSphereNode)

            let atmo = SCNSphere(radius: 1.015)
            atmo.segmentCount = 72
            let atmoMat = SCNMaterial()
            atmoMat.lightingModel = .constant
            atmoMat.diffuse.contents = NSColor.black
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

            let initialFocus = overviewAngles(for: regions)
            renderState.setInitial(pitch: initialFocus.pitch, yaw: initialFocus.yaw, cameraZ: RenderState.defaultCameraZ, reduceMotion: reduceMotion)

            view.scene = scene
            view.pointOfView = cameraNode
            rebuildOverlays(regions: regions, selectedCode: nil)
            lastRegions = regions
            lastIsDark = isDark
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
                applyTextures(isDark: isDark)
                ambientLight.intensity = isDark ? 560 : 680
                lastIsDark = isDark
            }

            let hadNoRegions = lastRegions.isEmpty
            if regions != lastRegions || selectedRegionCode != lastSelectedCode {
                rebuildOverlays(regions: regions, selectedCode: selectedRegionCode)
                lastRegions = regions
            }

            if hadNoRegions, !regions.isEmpty, selectedRegionCode == nil {
                let focus = overviewAngles(for: regions)
                renderState.setTarget(pitch: focus.pitch, yaw: focus.yaw, cameraZ: RenderState.defaultCameraZ)
            }

            if selectedRegionCode != lastSelectedCode {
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

        private func overviewAngles(for regions: [FleetRegionSummary]) -> (pitch: CGFloat, yaw: CGFloat) {
            let coords = regions.map { (lat: $0.latitude, lon: $0.longitude) }
            if let center = EarthGeoMath.centroid(of: coords) {
                return EarthGeoMath.earthRigAngles(focusingLat: center.lat, lon: center.lon)
            }
            return EarthGeoMath.earthRigAngles(focusingLat: 22.0, lon: 118.0)
        }

        func handleDrag(dx: CGFloat, dy: CGFloat) { renderState.handleDrag(dx: dx, dy: dy) }
        func handleDragEnded(vx: CGFloat, vy: CGFloat) { renderState.handleDragEnded(vx: vx, vy: vy) }
        func handleZoomFactor(_ factor: CGFloat) { renderState.multiplyZoom(by: factor) }
        func stopMotion() { renderState.setFlags(reduceMotion: false, isVisible: false) }

        func handleTap(at point: CGPoint, in view: SCNView) {
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits {
                var node: SCNNode? = hit.node
                while let current = node {
                    if let name = current.name, name.hasPrefix("region.") {
                        onSelectRegion(String(name.dropFirst("region.".count)))
                        return
                    }
                    node = current.parent
                }
            }
        }

        private func applyTextures(isDark: Bool) {
            if let cached = EarthTextureCache.shared.cachedTextures(isDark: isDark) {
                applyTexturePack(cached)
                return
            }
            let placeholder = SCNMaterial()
            placeholder.lightingModel = .phong
            placeholder.diffuse.contents = isDark
                ? NSColor(srgbRed: 0.08, green: 0.16, blue: 0.30, alpha: 1)
                : NSColor(srgbRed: 0.25, green: 0.52, blue: 0.82, alpha: 1)
            earthSphereNode.geometry?.materials = [placeholder]
            Task { @MainActor [weak self] in
                let pack = await EarthTextureCache.shared.loadTexturesAsync(isDark: isDark)
                guard let self, lastIsDark == isDark else { return }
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
                for target in online.dropFirst().prefix(6) {
                    let pts = EarthGeoMath.geodesicPoints(
                        fromLat: anchor.latitude, fromLon: anchor.longitude,
                        toLat: target.latitude, toLon: target.longitude,
                        radius: 1.008,
                        liftHeight: 0.10,
                        steps: 36
                    )
                    let tube = EarthGeoMath.makeTubeGeometry(points: pts, radius: 0.0038, radialSegments: 6)
                    let mat = SCNMaterial()
                    mat.lightingModel = .constant
                    mat.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.80, blue: 1.0, alpha: 0.88)
                    tube.materials = [mat]
                    arcsContainer.addChildNode(SCNNode(geometry: tube))
                }
            }

            for region in regions {
                let isSelected = region.code == selectedCode
                let root = SCNNode()
                root.name = "region.\(region.code)"
                let surfacePos = EarthGeoMath.position(lat: region.latitude, lon: region.longitude, radius: 1.012)
                root.position = surfacePos

                let tint: NSColor = region.hasOnline
                    ? (isSelected
                        ? NSColor(srgbRed: 0.58, green: 0.56, blue: 1.0, alpha: 1.0)
                        : NSColor(srgbRed: 0.36, green: 0.80, blue: 1.0, alpha: 1.0))
                    : NSColor.systemGray

                let dotGeo = SCNSphere(radius: isSelected ? 0.024 : 0.018)
                dotGeo.segmentCount = 16
                let dotMat = SCNMaterial()
                dotMat.lightingModel = .constant
                dotMat.diffuse.contents = tint
                dotGeo.materials = [dotMat]
                root.addChildNode(SCNNode(geometry: dotGeo))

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

                let labelImage = makeBadgeImage(code: region.code, countText: "\(region.onlineCount)/\(region.totalCount)", tint: tint, selected: isSelected)
                let aspect = labelImage.size.width / max(1, labelImage.size.height)
                let planeHeight: CGFloat = isSelected ? 0.105 : 0.088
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

        private func makeBadgeImage(code: String, countText: String, tint: NSColor, selected: Bool) -> NSImage {
            let text = "\(code) \(countText)"
            let font = NSFont.monospacedSystemFont(ofSize: 22, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let padX: CGFloat = 18
            let padY: CGFloat = 8
            let dotSpace: CGFloat = 18
            let size = NSSize(width: ceil(textSize.width + padX * 2 + dotSpace), height: ceil(textSize.height + padY * 2))

            return NSImage(size: size, flipped: false) { bounds in
                let rect = bounds.insetBy(dx: 2, dy: 2)
                let path = NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.5, yRadius: rect.height * 0.5)
                NSColor(srgbRed: 0.07, green: 0.09, blue: 0.14, alpha: 0.90).setFill()
                path.fill()
                tint.withAlphaComponent(selected ? 0.98 : 0.68).setStroke()
                path.lineWidth = selected ? 3.2 : 2.0
                path.stroke()

                let dotRect = NSRect(x: padX - 2, y: (bounds.height - 11) * 0.5, width: 11, height: 11)
                tint.setFill()
                NSBezierPath(ovalIn: dotRect).fill()

                (text as NSString).draw(at: NSPoint(x: padX + dotSpace, y: (bounds.height - textSize.height) * 0.5), withAttributes: attrs)
                return true
            }
        }
    }
}

// MARK: - 4K NASA Interactive Flat World Map (Seamless 360° Full-World Zoom & In-Place Scaling)

private struct InteractiveFlatEarthMapView: View {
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
    @State private var isHovering = false
    @State private var scrollMonitor: Any?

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

            FlatMapViewportSurface(
                mapImage: mapImage,
                regions: regions,
                selectedRegionCode: selectedRegionCode,
                isDark: isDark,
                size: size,
                fitWorldWidth: fitWorldWidth,
                zoom: zoom,
                centerU: centerU,
                centerV: centerV,
                onSelectRegion: onSelectRegion
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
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
                installModifierScrollMonitor(fitWorldWidth: fitWorldWidth, viewHeight: size.height)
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
            .onHover { isHovering = $0 }
            .onDisappear { removeModifierScrollMonitor() }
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
            // Strictly in-place zoom in — centerU & centerV stay locked!
            nextZoom = min(Self.maxZoom, zoom * 1.65)
        case .zoomOut:
            // Strictly in-place zoom out all the way to 1.0x complete 360° world — ZERO horizontal pan!
            nextZoom = max(Self.minZoom, zoom / 1.65)
            nextV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: viewHeight)
        case .worldOverview:
            // Show complete 360° full world while staying centered on the user's current/VPS longitude!
            nextZoom = Self.minZoom
            nextV = 0.5
        }
        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)) {
            zoom = nextZoom
            centerV = nextV
        }
    }

    private func applyViewport(_ target: (u: Double, v: Double, zoom: Double), animated: Bool) {
        // Choose shortest wrapped delta around longitude so animating across the Pacific never spins the long way.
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

    private func installModifierScrollMonitor(fitWorldWidth: Double, viewHeight: CGFloat) {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard isHovering else { return event }
            let mods = event.modifierFlags.intersection([.option, .command])
            guard !mods.isEmpty else { return event }
            let factor = exp(Double(event.scrollingDeltaY) * 0.015)
            let nextZoom = max(Self.minZoom, min(Self.maxZoom, zoom * factor))
            zoom = nextZoom
            centerV = Self.clampCenterV(centerV, mapHeight: fitWorldWidth * nextZoom * 0.5, viewHeight: viewHeight)
            return nil
        }
    }

    private func removeModifierScrollMonitor() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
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

    /// Computes exact viewport centering and zoom to frame either the selected region or ALL existing VPS regions.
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
        // Leave comfortable margin so all VPS markers & badges sit cleanly inside the frame.
        let zoomX = 0.64 / max(0.08, maxDU * 2.0)
        let zoomY = 0.62 / max(0.08, maxDV * 2.0)
        let fittedZoom = min(5.2, max(1.15, min(zoomX, zoomY)))
        return (cu, cv, fittedZoom)
    }
}

/// Animatable rendering layer so the 4K NASA Canvas, great-circle arcs, and SwiftUI badges
/// interpolate in exact lockstep at 60/120fps during zoom and focus transitions.
private struct FlatMapViewportSurface: View, Animatable {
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
        let wrappedU = InteractiveFlatEarthMapView.wrapUnit(centerU)
        let clampedV = InteractiveFlatEarthMapView.clampCenterV(centerV, mapHeight: mapH, viewHeight: size.height)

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

                // Subtle cartographic graticule grid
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
                    let y = originY + InteractiveFlatEarthMapView.v(forLat: lat) * mapH
                    if y >= -2, y <= canvasSize.height + 2 {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: canvasSize.width, y: y))
                    }
                }
                context.stroke(grid, with: .color(gridColor), lineWidth: 0.65)

                // Great-circle geodesic arcs between online VPS regions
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

                // Surface beacon glows at each VPS region's coordinates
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
                        .padding(.vertical, 3)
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
                    .position(x: pt.x, y: pt.y - 16)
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
        let du = InteractiveFlatEarthMapView.shortestDeltaU(from: wrappedU, to: InteractiveFlatEarthMapView.u(forLon: lon))
        let dv = InteractiveFlatEarthMapView.v(forLat: lat) - clampedV
        return CGPoint(
            x: Double(viewSize.width) * 0.5 + du * mapW,
            y: Double(viewSize.height) * 0.5 + dv * mapH
        )
    }
}
