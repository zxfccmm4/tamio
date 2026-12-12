//
//  MobileSSHFlightOverlay.swift
//  TamioMobile
//
//  Cinematic 4K NASA 3D Earth airplane flight-route animation on SSH connect
//  for iPhone & iPad:
//  - Phase 0 (Whole Earth Reveal -> Dive-In): Opens showing the entire 4K NASA
//    Earth floating in a twinkling starfield with Rayleigh atmospheric glow,
//    then smoothly rotates and dives in to lock onto `My Location`.
//  - Phase 1 (Earth-Tracking Orbital Flight): Airplane lifts off at 0% and flies
//    along a true 3D spherical great-circle orbital arc wrapping around the
//    curved Earth while the 3D Earth rotates continuously underneath.
//  - Phase 2 (Touchdown Lock-On): Expanding emerald landing shockwave over the
//    destination VPS before revealing the live SSH terminal.
//  - Non-blocking (SSH handshake runs underneath); tap anywhere or Skip anytime.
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

// Shared `SSHGeoEndpoint` & `LocalGeoResolver` live in `MachineStatusView`.

// MARK: - Flight Coordinator (Per-Terminal Launch Trigger)

@MainActor
final class SSHFlightCoordinator: ObservableObject {
    static let shared = SSHFlightCoordinator()
    static let enabledKey = "sb.moe.tamio.sshFlightAnimationEnabled"

    struct Flight: Identifiable, Equatable {
        let id: UUID
        let contextID: UUID
        let origin: SSHGeoEndpoint
        var destination: SSHGeoEndpoint
        let remoteAddress: String
        let duration: TimeInterval
        let launchedAt: Date

        init(
            id: UUID = UUID(),
            contextID: UUID,
            origin: SSHGeoEndpoint,
            destination: SSHGeoEndpoint,
            remoteAddress: String,
            duration: TimeInterval,
            launchedAt: Date = Date()
        ) {
            self.id = id
            self.contextID = contextID
            self.origin = origin
            self.destination = destination
            self.remoteAddress = remoteAddress
            self.duration = duration
            self.launchedAt = launchedAt
        }
    }

    @Published private(set) var activeFlights: [UUID: Flight] = [:]

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    func launch(for machine: RDMachine, contextID: UUID) {
        guard Self.isEnabled else { return }
        let origin = LocalGeoResolver.currentOrigin()
        let dest = LocalGeoResolver.destination(for: machine, origin: origin)
        let flight = Flight(
            contextID: contextID,
            origin: origin,
            destination: dest,
            remoteAddress: machine.remoteAddress,
            duration: 1.95
        )
        activeFlights[contextID] = flight

        if !machine.isLocalOrPrivateAddress, !machine.remoteAddress.isEmpty, machine.geoLocation == nil {
            let machineID = machine.id
            let address = machine.remoteAddress
            let flightID = flight.id
            Task { [weak self] in
                guard let geo = await MachineGeoLocator.shared.lookupGeo(for: address) else { return }
                await MainActor.run {
                    let store = TamioStore.shared
                    var updatedMachine = machine
                    if var stored = store.machineGroup.machines.first(where: { $0.id == machineID }) {
                        let before = stored
                        if stored.regionCode == nil {
                            stored.setGeoLocation(geo, updateRegionCode: stored.explicitOrInferredRegionCode == nil)
                        } else if stored.regionCode == geo.regionCode {
                            stored.setGeoLocation(geo, updateRegionCode: false)
                        }
                        if stored != before {
                            store.machineGroup.insert(stored)
                        }
                        updatedMachine = stored
                    } else {
                        updatedMachine.setGeoLocation(geo, updateRegionCode: updatedMachine.explicitOrInferredRegionCode == nil)
                    }

                    guard let self,
                          var active = self.activeFlights[contextID],
                          active.id == flightID,
                          Date().timeIntervalSince(active.launchedAt) < FlightKinematics.wholeEarthDuration - 0.04
                    else { return }

                    let refined = LocalGeoResolver.destination(for: updatedMachine, origin: active.origin)
                    if refined != active.destination {
                        active.destination = refined
                        self.activeFlights[contextID] = active
                    }
                }
            }
        }
    }

    func dismiss(contextID: UUID) {
        activeFlights.removeValue(forKey: contextID)
    }
}

// MARK: - Flight Kinematics & Shared Frame Snapshot

private struct FlightFramePose {
    let phase: Phase
    let elapsed: Double
    let flightProgress: Double
    let pitch: Double
    let yaw: Double
    let cameraZ: Double
    let currentLat: Double
    let currentLon: Double
    let airplaneLocal: SIMD3<Float>
    let airplaneAheadLocal: SIMD3<Float>
    let airplaneBehindLocal: SIMD3<Float>
    let groundLocal: SIMD3<Float>
    let originLocal: SIMD3<Float>
    let destLocal: SIMD3<Float>
    let trailSamplesLocal: [SIMD3<Float>]

    enum Phase {
        case wholeEarthDive
        case inFlight
        case landed
    }
}

private struct FlightKinematics {
    static let fovDegrees: Double = 36.0
    static let wholeEarthDuration: Double = 0.56
    static let postLandingHold: Double = 0.56

    let origin: SSHGeoEndpoint
    let destination: SSHGeoEndpoint
    let flightDuration: Double
    let distanceKm: Double
    let liftHeight: Float
    let cruiseCameraZ: Double
    let originDir: SIMD3<Float>
    let destDir: SIMD3<Float>
    let omega: Double
    let originAngles: (pitch: Double, yaw: Double)
    let startOverviewAngles: (pitch: Double, yaw: Double)
    let arcPoints3D: [SIMD3<Float>]
    let groundPoints3D: [SIMD3<Float>]

    var totalDuration: Double {
        Self.wholeEarthDuration + flightDuration + Self.postLandingHold
    }

    init(flight: SSHFlightCoordinator.Flight) {
        origin = flight.origin
        destination = flight.destination
        flightDuration = max(1.1, flight.duration)
        distanceKm = LocalGeoResolver.distanceKilometers(from: flight.origin.coordinate, to: flight.destination.coordinate)

        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let distRatio = min(1.0, max(0.0, distanceKm / 11000.0))
        liftHeight = Float(0.055 + shortBlend * 0.055 + distRatio * 0.17)
        cruiseCameraZ = 2.22 + shortBlend * 0.33 + distRatio * 0.68

        originDir = simd_normalize(EarthGeoMath.positionSIMD(lat: origin.latitude, lon: origin.longitude, radius: 1.0))
        destDir = simd_normalize(EarthGeoMath.positionSIMD(lat: destination.latitude, lon: destination.longitude, radius: 1.0))
        let dotVal = max(-1.0, min(1.0, Double(simd_dot(originDir, destDir))))
        omega = acos(dotVal)

        let oAng = EarthGeoMath.earthRigAngles(focusingLat: max(-62.0, min(62.0, origin.latitude - 5.8)), lon: origin.longitude)
        originAngles = (Double(oAng.pitch), Double(oAng.yaw))
        let startLon = origin.longitude - 24.0
        let startLat = max(-42.0, min(42.0, origin.latitude * 0.55))
        let sAng = EarthGeoMath.earthRigAngles(focusingLat: startLat, lon: startLon)
        startOverviewAngles = (Double(sAng.pitch), Double(sAng.yaw))

        arcPoints3D = EarthGeoMath.geodesicPointsSIMD(
            fromLat: origin.latitude, fromLon: origin.longitude,
            toLat: destination.latitude, toLon: destination.longitude,
            radius: 1.010,
            liftHeight: liftHeight,
            steps: 84
        )
        groundPoints3D = EarthGeoMath.geodesicPointsSIMD(
            fromLat: origin.latitude, fromLon: origin.longitude,
            toLat: destination.latitude, toLon: destination.longitude,
            radius: 1.004,
            liftHeight: 0.0,
            steps: 84
        )
    }

    func pose(at elapsed: Double) -> FlightFramePose {
        let t = max(0, elapsed)

        if t < Self.wholeEarthDuration {
            let u = easeInOutCubic(t / Self.wholeEarthDuration)
            let pitch = lerp(startOverviewAngles.pitch, originAngles.pitch, u)
            let yaw = lerpAngle(startOverviewAngles.yaw, originAngles.yaw, u)
            let cameraZ = lerp(4.15, 2.48, u)
            let planePt = sampleArc(at: 0)
            let aheadPt = sampleArc(at: 0.02)
            return FlightFramePose(
                phase: .wholeEarthDive,
                elapsed: t,
                flightProgress: 0,
                pitch: pitch,
                yaw: yaw,
                cameraZ: cameraZ,
                currentLat: origin.latitude,
                currentLon: origin.longitude,
                airplaneLocal: planePt,
                airplaneAheadLocal: aheadPt,
                airplaneBehindLocal: planePt,
                groundLocal: originDir * 1.005,
                originLocal: originDir * 1.012,
                destLocal: destDir * 1.012,
                trailSamplesLocal: []
            )
        }

        let flightElapsed = t - Self.wholeEarthDuration
        let rawFlight = max(0.0, min(1.0, flightElapsed / flightDuration))
        let p = easeInOutCubic(rawFlight)
        let landed = rawFlight >= 0.996

        let dir = slerpDir(at: p)
        let lat = asin(max(-1.0, min(1.0, Double(dir.y)))) * 180.0 / .pi
        let lon = atan2(Double(dir.x), Double(dir.z)) * 180.0 / .pi
        let archOblique = sin(p * .pi)
        let shortBlend = min(1.0, max(0.0, distanceKm / 400.0))
        let viewLat = max(-62.0, min(62.0, lat - (6.0 + 7.0 * shortBlend) * (0.45 + 0.55 * archOblique)))
        let viewLon = lon + (7.5 * shortBlend) * archOblique
        let angles = EarthGeoMath.earthRigAngles(focusingLat: viewLat, lon: viewLon)

        let cruiseArch = sin(p * .pi)
        let baseDescent = lerp(2.50, 2.30, p)
        let cameraZ = baseDescent + (cruiseCameraZ - 2.35) * cruiseArch

        let planePt = sampleArc(at: p)
        let aheadPt = sampleArc(at: min(1.0, p + 0.018))
        let behindPt = sampleArc(at: max(0.0, p - 0.018))

        var sparks: [SIMD3<Float>] = []
        if p > 0.01 {
            let count = 18
            sparks.reserveCapacity(count)
            for i in 0 ..< count {
                let back = Double(i + 1) / Double(count) * min(0.16, p)
                sparks.append(sampleArc(at: max(0.0, p - back)))
            }
        }

        return FlightFramePose(
            phase: landed ? .landed : .inFlight,
            elapsed: t,
            flightProgress: p,
            pitch: Double(angles.pitch),
            yaw: Double(angles.yaw),
            cameraZ: cameraZ,
            currentLat: lat,
            currentLon: lon,
            airplaneLocal: planePt,
            airplaneAheadLocal: aheadPt,
            airplaneBehindLocal: behindPt,
            groundLocal: dir * 1.005,
            originLocal: originDir * 1.012,
            destLocal: destDir * 1.012,
            trailSamplesLocal: sparks
        )
    }

    private func slerpDir(at t: Double) -> SIMD3<Float> {
        let clamped = max(0.0, min(1.0, t))
        if omega < 0.0005 {
            return simd_normalize(originDir * Float(1 - clamped) + destDir * Float(clamped))
        }
        let sinO = sin(omega)
        let w1 = Float(sin((1 - clamped) * omega) / sinO)
        let w2 = Float(sin(clamped * omega) / sinO)
        return simd_normalize(originDir * w1 + destDir * w2)
    }

    private func sampleArc(at t: Double) -> SIMD3<Float> {
        let dir = slerpDir(at: t)
        let r = 1.010 + liftHeight * Float(sin(max(0.0, min(1.0, t)) * .pi))
        return dir * r
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private func lerpAngle(_ a: Double, _ b: Double, _ t: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: .pi * 2)
        if delta > .pi { delta -= .pi * 2 }
        if delta < -.pi { delta += .pi * 2 }
        return a + delta * t
    }

    private func easeInOutCubic(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

// MARK: - 4K Earth-Tracking SceneKit Flight Engine (UIKit)

@MainActor
private final class MobileSSHFlightSceneController: ObservableObject {
    weak var scnView: SCNView?
    private weak var pitchNode: SCNNode?
    private weak var yawNode: SCNNode?
    private weak var cameraNode: SCNNode?
    private weak var routeMaterial: SCNMaterial?
    private weak var groundNode: SCNNode?
    private weak var arcNode: SCNNode?
    private weak var destNode: SCNNode?
    private weak var destBeaconMaterial: SCNMaterial?
    private weak var destHaloMaterial: SCNMaterial?

    func attach(
        view: SCNView,
        pitchNode: SCNNode,
        yawNode: SCNNode,
        cameraNode: SCNNode,
        groundNode: SCNNode,
        arcNode: SCNNode,
        destNode: SCNNode,
        routeMaterial: SCNMaterial,
        destBeaconMaterial: SCNMaterial,
        destHaloMaterial: SCNMaterial
    ) {
        scnView = view
        self.pitchNode = pitchNode
        self.yawNode = yawNode
        self.cameraNode = cameraNode
        self.groundNode = groundNode
        self.arcNode = arcNode
        self.destNode = destNode
        self.routeMaterial = routeMaterial
        self.destBeaconMaterial = destBeaconMaterial
        self.destHaloMaterial = destHaloMaterial
    }

    func updateRoute(kinematics: FlightKinematics) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let groundSCN = kinematics.groundPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        if let mat = groundNode?.geometry?.firstMaterial {
            groundGeo.materials = [mat]
        }
        groundNode?.geometry = groundGeo

        let arcSCN = kinematics.arcPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let arcGeo = EarthGeoMath.makeTexturedTubeGeometry(points: arcSCN, radius: 0.0062, radialSegments: 8)
        if let routeMaterial {
            arcGeo.materials = [routeMaterial]
        }
        arcNode?.geometry = arcGeo

        let destPos = kinematics.destDir * 1.012
        destNode?.position = SCNVector3(destPos.x, destPos.y, destPos.z)
        SCNTransaction.commit()
    }

    func apply(pose: FlightFramePose) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        pitchNode?.eulerAngles = SCNVector3(Float(pose.pitch), 0, 0)
        yawNode?.eulerAngles = SCNVector3(0, Float(pose.yaw), 0)
        cameraNode?.position = SCNVector3(0, 0, Float(pose.cameraZ))
        routeMaterial?.setValue(NSNumber(value: Float(pose.flightProgress)), forKey: "u_progress")
        routeMaterial?.setValue(NSNumber(value: Float(pose.elapsed)), forKey: "u_time")

        if pose.phase == .landed {
            destBeaconMaterial?.diffuse.contents = UIColor(red: 0.24, green: 0.90, blue: 0.56, alpha: 1.0)
            destHaloMaterial?.diffuse.contents = UIColor(red: 0.24, green: 0.90, blue: 0.56, alpha: 0.42)
        }
        SCNTransaction.commit()
    }
}

private struct MobileSceneKitTrackingEarthView: UIViewRepresentable {
    let kinematics: FlightKinematics
    let pose: FlightFramePose
    let controller: MobileSSHFlightSceneController

    func makeUIView(context _: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: nil)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.isJitteringEnabled = false

        let scene = SCNScene()
        scene.background.contents = UIColor.clear

        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(FlightKinematics.fovDegrees)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 30.0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, Float(4.15))
        scene.rootNode.addChildNode(cameraNode)

        let keyNode = SCNNode()
        let key = SCNLight()
        key.type = .directional
        key.intensity = 1040
        key.color = UIColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1.0)
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.40, 0.78, 0)
        scene.rootNode.addChildNode(keyNode)

        let fillNode = SCNNode()
        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 440
        fill.color = UIColor(red: 0.66, green: 0.84, blue: 1.0, alpha: 1.0)
        fillNode.light = fill
        fillNode.eulerAngles = SCNVector3(0.42, -0.85, 0)
        scene.rootNode.addChildNode(fillNode)

        let ambNode = SCNNode()
        let amb = SCNLight()
        amb.type = .ambient
        amb.intensity = 520
        amb.color = UIColor(red: 0.78, green: 0.88, blue: 1.0, alpha: 1.0)
        ambNode.light = amb
        scene.rootNode.addChildNode(ambNode)

        let pitchNode = SCNNode()
        let yawNode = SCNNode()

        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = 112
        let pack = EarthTextureCache.shared.textures(isDark: true)
        let earthMat = SCNMaterial()
        earthMat.lightingModel = .phong
        earthMat.diffuse.contents = pack.diffuse
        EarthGeoMath.configureCrispSampling(earthMat.diffuse)
        if let normal = pack.normal {
            earthMat.normal.contents = normal
            earthMat.normal.intensity = 0.65
            EarthGeoMath.configureCrispSampling(earthMat.normal)
        }
        earthMat.specular.contents = pack.specular
        earthMat.specular.intensity = 0.22
        EarthGeoMath.configureCrispSampling(earthMat.specular)
        earthMat.shininess = 0.18
        if let emission = pack.emission {
            earthMat.emission.contents = emission
            earthMat.emission.intensity = 1.85
            EarthGeoMath.configureCrispSampling(earthMat.emission)
        }
        sphere.materials = [earthMat]
        yawNode.addChildNode(SCNNode(geometry: sphere))

        let atmo = SCNSphere(radius: 1.015)
        atmo.segmentCount = 84
        let atmoMat = SCNMaterial()
        atmoMat.lightingModel = .constant
        atmoMat.diffuse.contents = UIColor.black
        atmoMat.isDoubleSided = false
        atmoMat.writesToDepthBuffer = false
        atmoMat.blendMode = .add
        atmoMat.shaderModifiers = [
            .fragment: """
            float ndotv = max(0.0, dot(normalize(_surface.normal), normalize(_surface.view)));
            float fresnel = pow(1.0 - ndotv, 2.7);
            float glow = fresnel * 0.78;
            _output.color = vec4(0.30 * glow, 0.72 * glow, 1.0 * glow, glow);
            """,
        ]
        atmo.materials = [atmoMat]
        yawNode.addChildNode(SCNNode(geometry: atmo))

        let groundSCN = kinematics.groundPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let groundGeo = EarthGeoMath.makeTubeGeometry(points: groundSCN, radius: 0.0024, radialSegments: 6)
        let groundMat = SCNMaterial()
        groundMat.lightingModel = .constant
        groundMat.diffuse.contents = UIColor(red: 0.25, green: 0.72, blue: 1.0, alpha: 0.28)
        groundMat.writesToDepthBuffer = false
        groundGeo.materials = [groundMat]
        let groundNode = SCNNode(geometry: groundGeo)
        yawNode.addChildNode(groundNode)

        let arcSCN = kinematics.arcPoints3D.map { SCNVector3($0.x, $0.y, $0.z) }
        let arcGeo = EarthGeoMath.makeTexturedTubeGeometry(points: arcSCN, radius: 0.0062, radialSegments: 8)
        let routeMat = SCNMaterial()
        routeMat.lightingModel = .constant
        routeMat.diffuse.contents = EarthGeoMath.whiteTexelImage
        routeMat.writesToDepthBuffer = false
        routeMat.blendMode = .add
        routeMat.setValue(NSNumber(value: Float(0.0)), forKey: "u_progress")
        routeMat.setValue(NSNumber(value: Float(0.0)), forKey: "u_time")
        routeMat.shaderModifiers = [
            .fragment: """
            uniform float u_progress;
            uniform float u_time;
            #pragma body
            float u = _surface.diffuseTexcoord.x;
            if (u <= u_progress + 0.003) {
                float headDist = max(0.0, u_progress - u);
                float wake = smoothstep(0.0, 1.0, 1.0 - headDist * 1.15);
                float hotTip = exp(-headDist * 22.0);
                float pulse = 0.5 + 0.5 * sin(u * 28.0 - u_time * 9.0);
                float intensity = 0.42 + 0.44 * wake + 0.16 * pulse + hotTip * 1.35;
                vec3 violet = vec3(0.46, 0.50, 1.0);
                vec3 cyan = vec3(0.24, 0.86, 1.0);
                vec3 col = mix(violet, cyan, clamp(u * 1.15, 0.0, 1.0));
                col = mix(col, vec3(1.0, 1.0, 1.0), clamp(hotTip * 0.92, 0.0, 1.0));
                float alpha = clamp(0.95 * (0.38 + 0.62 * wake + hotTip), 0.0, 1.0);
                _output.color = vec4(col * intensity * alpha, alpha);
            } else {
                float dash = smoothstep(0.05, 0.35, sin(u * 140.0));
                float a = 0.30 * dash;
                _output.color = vec4(0.55 * a, 0.85 * a, 1.0 * a, a);
            }
            """,
        ]
        arcGeo.materials = [routeMat]
        let arcNode = SCNNode(geometry: arcGeo)
        arcNode.renderingOrder = 5
        yawNode.addChildNode(arcNode)

        let originNode = makeBeaconNode(
            at: kinematics.originDir * 1.012,
            color: UIColor(red: 0.28, green: 0.86, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(originNode.node)

        let destNode = makeBeaconNode(
            at: kinematics.destDir * 1.012,
            color: UIColor(red: 0.58, green: 0.54, blue: 1.0, alpha: 1.0)
        )
        yawNode.addChildNode(destNode.node)

        let initialPose = kinematics.pose(at: 0)
        pitchNode.eulerAngles = SCNVector3(Float(initialPose.pitch), 0, 0)
        yawNode.eulerAngles = SCNVector3(0, Float(initialPose.yaw), 0)
        pitchNode.addChildNode(yawNode)
        scene.rootNode.addChildNode(pitchNode)

        view.scene = scene
        view.pointOfView = cameraNode
        controller.attach(
            view: view,
            pitchNode: pitchNode,
            yawNode: yawNode,
            cameraNode: cameraNode,
            groundNode: groundNode,
            arcNode: arcNode,
            destNode: destNode.node,
            routeMaterial: routeMat,
            destBeaconMaterial: destNode.coreMat,
            destHaloMaterial: destNode.haloMat
        )
        return view
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator _: ()) {
        uiView.rendersContinuously = false
    }

    func updateUIView(_: SCNView, context _: Context) {
        controller.apply(pose: pose)
    }

    private func makeBeaconNode(at pos: SIMD3<Float>, color: UIColor) -> (node: SCNNode, coreMat: SCNMaterial, haloMat: SCNMaterial) {
        let root = SCNNode()
        root.position = SCNVector3(pos.x, pos.y, pos.z)

        let coreGeo = SCNSphere(radius: 0.017)
        coreGeo.segmentCount = 16
        let coreMat = SCNMaterial()
        coreMat.lightingModel = .constant
        coreMat.diffuse.contents = color
        coreGeo.materials = [coreMat]
        root.addChildNode(SCNNode(geometry: coreGeo))

        let haloGeo = SCNSphere(radius: 0.036)
        haloGeo.segmentCount = 16
        let haloMat = SCNMaterial()
        haloMat.lightingModel = .constant
        haloMat.diffuse.contents = color.withAlphaComponent(0.34)
        haloMat.writesToDepthBuffer = false
        haloMat.blendMode = .add
        haloGeo.materials = [haloMat]
        root.addChildNode(SCNNode(geometry: haloGeo))

        return (root, coreMat, haloMat)
    }
}

// MARK: - Deterministic Starfield

private struct MobileSpaceStar: Identifiable {
    let id: Int
    let xFrac: Double
    let yFrac: Double
    let radius: CGFloat
    let phase: Double
    let speed: Double
    let brightness: Double
    let tint: Color

    static let field: [MobileSpaceStar] = {
        var stars: [MobileSpaceStar] = []
        stars.reserveCapacity(110)
        var seed: UInt64 = 0x5A17_BEEF_1337
        func nextUnit() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((seed >> 33) & 0xFFFF) / Double(0xFFFF)
        }
        let palette: [Color] = [
            Color(red: 0.86, green: 0.93, blue: 1.0),
            Color(red: 0.72, green: 0.86, blue: 1.0),
            Color(red: 0.98, green: 0.95, blue: 0.88),
            Color(red: 0.78, green: 0.98, blue: 1.0),
        ]
        for i in 0 ..< 110 {
            let colorIdx = Int(nextUnit() * Double(palette.count)) % palette.count
            stars.append(MobileSpaceStar(
                id: i,
                xFrac: nextUnit(),
                yFrac: nextUnit(),
                radius: CGFloat(0.55 + nextUnit() * 1.45),
                phase: nextUnit() * .pi * 2,
                speed: 1.1 + nextUnit() * 2.8,
                brightness: 0.22 + nextUnit() * 0.68,
                tint: palette[colorIdx]
            ))
        }
        return stars
    }()
}

// MARK: - Main Cinematic SSH Flight Overlay View (iPhone & iPad)

struct MobileSSHFlightOverlayView: View {
    let flight: SSHFlightCoordinator.Flight
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var controller = MobileSSHFlightSceneController()

    @State private var kinematics: FlightKinematics
    @State private var startDate: Date?
    @State private var dismissScheduled = false
    @State private var dismissTask: Task<Void, Never>?

    init(flight: SSHFlightCoordinator.Flight, onDismiss: @escaping () -> Void) {
        self.flight = flight
        self.onDismiss = onDismiss
        _kinematics = State(initialValue: FlightKinematics(flight: flight))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
            let elapsed: Double = {
                guard let startDate else { return 0 }
                return max(0, timeline.date.timeIntervalSince(startDate))
            }()
            let pose = kinematics.pose(at: elapsed)

            ZStack(alignment: .bottom) {
                spaceAndCoronaLayer(pose: pose)
                    .allowsHitTesting(false)

                MobileSceneKitTrackingEarthView(
                    kinematics: kinematics,
                    pose: pose,
                    controller: controller
                )
                .allowsHitTesting(false)

                flightEffectsLayer(pose: pose)
                    .allowsHitTesting(false)

                flightStatusBar(pose: pose)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 18)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            dismissFlight(withTapHaptic: true)
        }
        .onAppear {
            if reduceMotion {
                onDismiss()
                return
            }
            beginFlightLifecycle()
        }
        .onChange(of: flight.destination) { _, _ in
            let updated = FlightKinematics(flight: flight)
            kinematics = updated
            controller.updateRoute(kinematics: updated)
        }
        .onDisappear {
            dismissTask?.cancel()
            dismissTask = nil
            HapticsPreference.stopSSHFlight()
        }
    }

    private func spaceAndCoronaLayer(pose: FlightFramePose) -> some View {
        GeometryReader { geo in
            let r = max(60, EarthGeoMath.projectedEarthRadius(
                cameraZ: pose.cameraZ,
                fovDegrees: FlightKinematics.fovDegrees,
                viewHeight: geo.size.height
            ))

            ZStack {
                RadialGradient(
                    colors: [
                        Color(red: 0.045, green: 0.085, blue: 0.175),
                        Color(red: 0.018, green: 0.028, blue: 0.060),
                    ],
                    center: .center,
                    startRadius: r * 0.35,
                    endRadius: max(geo.size.width, geo.size.height) * 0.72
                )

                Canvas { context, size in
                    let parallaxX = pose.yaw * 28.0
                    let parallaxY = pose.pitch * 22.0
                    for star in MobileSpaceStar.field {
                        var sx = (star.xFrac * size.width + parallaxX).truncatingRemainder(dividingBy: size.width)
                        var sy = (star.yFrac * size.height + parallaxY).truncatingRemainder(dividingBy: size.height)
                        if sx < 0 { sx += size.width }
                        if sy < 0 { sy += size.height }
                        let twinkle = 0.52 + 0.48 * sin(pose.elapsed * star.speed + star.phase)
                        let alpha = star.brightness * twinkle
                        context.fill(
                            Path(ellipseIn: CGRect(x: sx - star.radius, y: sy - star.radius, width: star.radius * 2, height: star.radius * 2)),
                            with: .color(star.tint.opacity(alpha))
                        )
                    }
                }

                Circle()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: Color(red: 0.28, green: 0.70, blue: 1.0).opacity(0.0), location: 0.70),
                                .init(color: Color(red: 0.32, green: 0.76, blue: 1.0).opacity(0.62), location: 0.86),
                                .init(color: Color(red: 0.22, green: 0.56, blue: 1.0).opacity(0.22), location: 0.94),
                                .init(color: Color.clear, location: 1.0),
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: r * 1.18
                        )
                    )
                    .frame(width: r * 2.36, height: r * 2.36)
            }
        }
    }

    private func flightEffectsLayer(pose: FlightFramePose) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let originProj = EarthGeoMath.projectLocalPoint(
                pose.originLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let destProj = EarthGeoMath.projectLocalPoint(
                pose.destLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let planeProj = EarthGeoMath.projectLocalPoint(
                pose.airplaneLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let aheadProj = EarthGeoMath.projectLocalPoint(
                pose.airplaneAheadLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let behindProj = EarthGeoMath.projectLocalPoint(
                pose.airplaneBehindLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )
            let groundProj = EarthGeoMath.projectLocalPoint(
                pose.groundLocal,
                pitch: pose.pitch, yaw: pose.yaw,
                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
            )

            let headingRad = atan2(
                Double(aheadProj.point.y - behindProj.point.y),
                Double(aheadProj.point.x - behindProj.point.x)
            )
            let landed = pose.phase == .landed

            ZStack {
                Canvas { context, _ in
                    if originProj.visibility > 0.08 {
                        for ringIdx in 0 ..< 2 {
                            let phase = (pose.elapsed * 1.45 + Double(ringIdx) * 0.5).truncatingRemainder(dividingBy: 1.0)
                            let radius = CGFloat(6 + phase * 24)
                            let alpha = (1.0 - phase) * 0.72 * originProj.visibility
                            context.stroke(
                                Path(ellipseIn: CGRect(x: originProj.point.x - radius, y: originProj.point.y - radius, width: radius * 2, height: radius * 2)),
                                with: .color(Color.rxSeries2.opacity(alpha)),
                                lineWidth: 1.6
                            )
                        }
                    }

                    if destProj.visibility > 0.08 {
                        let color: Color = landed ? .rxSuccess : .rxAccent
                        let ringCount = landed ? 3 : 2
                        for ringIdx in 0 ..< ringCount {
                            let phase = (pose.elapsed * (landed ? 1.9 : 1.3) + Double(ringIdx) / Double(ringCount)).truncatingRemainder(dividingBy: 1.0)
                            let radius = CGFloat(7 + phase * (landed ? 38 : 22))
                            let alpha = (1.0 - phase) * (landed ? 0.95 : 0.62) * destProj.visibility
                            context.stroke(
                                Path(ellipseIn: CGRect(x: destProj.point.x - radius, y: destProj.point.y - radius, width: radius * 2, height: radius * 2)),
                                with: .color(color.opacity(alpha)),
                                lineWidth: landed ? 2.2 : 1.4
                            )
                        }

                        // Target lock-on rotating reticle as the plane approaches or lands
                        if pose.flightProgress > 0.68 || landed {
                            let lockProgress = landed ? 1.0 : min(1.0, (pose.flightProgress - 0.68) / 0.30)
                            let lockRadius = CGFloat(24.0 - 9.0 * lockProgress)
                            let spin = pose.elapsed * (landed ? 0.7 : 2.2)
                            let lockAlpha = (0.35 + 0.55 * lockProgress) * destProj.visibility
                            for seg in 0 ..< 4 {
                                let startAngle = spin + Double(seg) * (.pi / 2.0) + 0.18
                                let endAngle = startAngle + (.pi / 2.0) - 0.36
                                var arc = Path()
                                arc.addArc(
                                    center: destProj.point,
                                    radius: lockRadius,
                                    startAngle: .radians(startAngle),
                                    endAngle: .radians(endAngle),
                                    clockwise: false
                                )
                                context.stroke(
                                    arc,
                                    with: .color((landed ? Color.rxSuccess : Color.rxSeries2).opacity(lockAlpha)),
                                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
                                )
                            }
                        }
                    }

                    if pose.phase != .wholeEarthDive {
                        let shadowR = CGFloat(4.5 + sin(pose.flightProgress * .pi) * 6.0)
                        context.fill(
                            Path(ellipseIn: CGRect(x: groundProj.point.x - shadowR, y: groundProj.point.y - shadowR * 0.55, width: shadowR * 2, height: shadowR * 1.1)),
                            with: .color(Color.black.opacity(0.36))
                        )
                    }

                    if !pose.trailSamplesLocal.isEmpty {
                        let total = Double(pose.trailSamplesLocal.count)
                        for (idx, sampleLocal) in pose.trailSamplesLocal.enumerated() {
                            let sp = EarthGeoMath.projectLocalPoint(
                                sampleLocal,
                                pitch: pose.pitch, yaw: pose.yaw,
                                cameraZ: pose.cameraZ, fovDegrees: FlightKinematics.fovDegrees, viewSize: size
                            )
                            guard sp.visibility > 0.05 else { continue }
                            let decay = 1.0 - Double(idx) / total
                            let r = CGFloat(1.2 + decay * 3.4)
                            let shimmer = 0.65 + 0.35 * sin(pose.elapsed * 18.0 + Double(idx) * 1.4)
                            let c = idx < 4 ? Color.white : Color.rxSeries2
                            context.fill(
                                Path(ellipseIn: CGRect(x: sp.point.x - r, y: sp.point.y - r, width: r * 2, height: r * 2)),
                                with: .color(c.opacity(decay * decay * 0.85 * shimmer))
                            )
                        }
                    }
                }

                if originProj.visibility > 0.06 {
                    endpointBadge(
                        flag: flight.origin.flag,
                        title: flight.origin.subtitle,
                        tint: .rxSeries2
                    )
                    .position(x: clampX(originProj.point.x, in: size.width), y: max(40, originProj.point.y - 26))
                    .opacity(originProj.visibility)
                }

                if destProj.visibility > 0.06 {
                    endpointBadge(
                        flag: flight.destination.flag,
                        title: flight.destination.label,
                        tint: landed ? .rxSuccess : .rxAccent
                    )
                    .position(x: clampX(destProj.point.x, in: size.width), y: max(40, destProj.point.y - 26))
                    .opacity(destProj.visibility)
                }

                let planeAppear = pose.phase == .wholeEarthDive
                    ? max(0.0, min(1.0, (pose.elapsed - 0.16) / 0.28))
                    : 1.0
                if planeAppear > 0.01 {
                    let cruiseScale = 1.0 + 0.36 * sin(pose.flightProgress * .pi)
                    ZStack {
                        // Subtle jet contrail cone behind the aircraft heading
                        if pose.phase == .inFlight {
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.65),
                                    Color.rxSeries2.opacity(0.32),
                                    Color.clear,
                                ],
                                startPoint: .trailing,
                                endPoint: .leading
                            )
                            .frame(width: 34, height: 6)
                            .blur(radius: 1.6)
                            .offset(x: -20)
                            .rotationEffect(.radians(headingRad))
                        }

                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        (landed ? Color.rxSuccess : Color.rxSeries2).opacity(0.78),
                                        (landed ? Color.rxSuccess : Color.rxAccent).opacity(0.28),
                                        Color.clear,
                                    ],
                                    center: .center,
                                    startRadius: 2,
                                    endRadius: 28
                                )
                            )
                            .frame(width: 56, height: 56)

                        Image(systemName: "airplane")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: (landed ? Color.rxSuccess : Color.rxSeries2).opacity(0.95), radius: 8)
                            .shadow(color: Color.black.opacity(0.65), radius: 4, y: 3)
                            .rotationEffect(.radians(headingRad))
                            .scaleEffect(cruiseScale)
                    }
                    .opacity(planeAppear)
                    .position(planeProj.point)
                }
            }
        }
    }

    private func endpointBadge(flag: String?, title: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6.5, height: 6.5)
            if let flag {
                Text(flag).font(.caption2)
            }
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color(red: 0.05, green: 0.07, blue: 0.12).opacity(0.86), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.80), lineWidth: 0.9))
        .shadow(color: tint.opacity(0.28), radius: 8, y: 2)
    }

    private func flightStatusBar(pose: FlightFramePose) -> some View {
        let landed = pose.phase == .landed
        let statusTitle = switch pose.phase {
        case .wholeEarthDive: String(localized: "Acquiring Origin")
        case .inFlight: String(localized: "Connecting via SSH…")
        case .landed: String(localized: "Connected")
        }
        let coordText = formatCoord(lat: pose.currentLat, lon: pose.currentLon)
        let pctText = "\(Int((pose.flightProgress * 100).rounded()))%"

        return VStack(spacing: 11) {
            if sizeClass == .regular {
                HStack(spacing: 12) {
                    originBlock
                    Spacer(minLength: 8)
                    centerStatusBlock(statusTitle: statusTitle, coordText: coordText, landed: landed)
                    Spacer(minLength: 8)
                    destinationBlock
                    skipButton
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    originBlock
                    miniRouteTrack(progress: pose.flightProgress, landed: landed)
                    destinationBlock
                    skipButton
                }

                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(landed ? Color.green : Color.rxSeries2)
                            .frame(width: 6, height: 6)
                            .shadow(color: (landed ? Color.green : Color.rxSeries2).opacity(0.8), radius: 4)
                        Text(statusTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    Spacer(minLength: 4)
                    Text(coordText)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if flight.destination.isLocal {
                        Text(String(localized: "Local"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    } else if kinematics.distanceKm >= 1 {
                        Text(String(format: "%.0f km", kinematics.distanceKm))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(pctText)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(landed ? Color.green : Color.rxSeries2)
                }
            }

            GeometryReader { geo in
                let fillWidth = max(6, geo.size.width * CGFloat(pose.flightProgress))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.rxAccent, Color.rxSeries2, landed ? Color.rxSuccess : Color.white],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                        .shadow(color: (landed ? Color.rxSuccess : Color.rxSeries2).opacity(0.70), radius: 5)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .shadow(color: landed ? Color.rxSuccess : Color.rxSeries2, radius: 4)
                        .offset(x: max(0, fillWidth - 4))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        )
        .shadow(color: Color.black.opacity(0.35), radius: 20, y: 8)
        .frame(maxWidth: 620)
    }

    private func miniRouteTrack(progress: Double, landed: Bool) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let clamped = max(0.0, min(1.0, progress))
            let planeX = max(7, min(w - 7, w * CGFloat(clamped)))
            ZStack(alignment: .leading) {
                Path { path in
                    path.move(to: CGPoint(x: 4, y: geo.size.height / 2))
                    path.addLine(to: CGPoint(x: max(4, w - 4), y: geo.size.height / 2))
                }
                .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(Color.primary.opacity(0.22))

                Capsule()
                    .fill(landed ? Color.green : Color.rxSeries2)
                    .frame(width: planeX, height: 1.6)

                Image(systemName: landed ? "checkmark.circle.fill" : "airplane")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(landed ? Color.green : Color.white)
                    .shadow(color: (landed ? Color.green : Color.rxSeries2).opacity(0.9), radius: 3)
                    .position(x: planeX, y: geo.size.height / 2)
            }
        }
        .frame(minWidth: 34, maxWidth: 80, minHeight: 16, maxHeight: 16)
    }

    private var originBlock: some View {
        HStack(spacing: 5) {
            if let flag = flight.origin.flag {
                Text(flag).font(.callout)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(flight.origin.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(flight.origin.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var destinationBlock: some View {
        HStack(spacing: 5) {
            VStack(alignment: sizeClass == .regular ? .trailing : .leading, spacing: 1) {
                Text(flight.destination.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(flight.destination.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let flag = flight.destination.flag {
                Text(flag).font(.callout)
            }
        }
    }

    private func centerStatusBlock(statusTitle: String, coordText: String, landed: Bool) -> some View {
        VStack(spacing: 2.5) {
            HStack(spacing: 5) {
                Image(systemName: landed ? "checkmark.circle.fill" : "airplane.departure")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(landed ? Color.green : Color.rxSeries2)
                    .contentTransition(.symbolEffect(.replace))
                Text(statusTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 8) {
                Text(coordText)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                if flight.destination.isLocal {
                    Text(String(localized: "Local"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else if kinematics.distanceKm >= 1 {
                    Text(String(format: "%.0f km", kinematics.distanceKm))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var skipButton: some View {
        Button {
            dismissFlight(withTapHaptic: true)
        } label: {
            Text(String(localized: "Skip"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func formatCoord(lat: Double, lon: Double) -> String {
        let latDir = lat >= 0 ? "N" : "S"
        let lonDir = lon >= 0 ? "E" : "W"
        return String(format: "%.1f°%@  %.1f°%@", abs(lat), latDir, abs(lon), lonDir)
    }

    private func clampX(_ x: CGFloat, in width: CGFloat) -> CGFloat {
        min(max(78, x), max(78, width - 78))
    }

    private func beginFlightLifecycle() {
        guard !dismissScheduled else { return }
        dismissScheduled = true
        startDate = Date()
        HapticsPreference.playSSHFlight(
            diveDuration: FlightKinematics.wholeEarthDuration,
            flightDuration: kinematics.flightDuration
        )
        let total = kinematics.totalDuration
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(total))
            guard !Task.isCancelled else { return }
            HapticsPreference.stopSSHFlight()
            onDismiss()
        }
    }

    private func dismissFlight(withTapHaptic: Bool) {
        dismissTask?.cancel()
        dismissTask = nil
        HapticsPreference.stopSSHFlight()
        if withTapHaptic {
            HapticsPreference.impact()
        }
        onDismiss()
    }
}
