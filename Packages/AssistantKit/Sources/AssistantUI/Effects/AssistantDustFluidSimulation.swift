//
//  AssistantDustFluidSimulation.swift
//  AssistantUI
//
//  Coarse 2D GPU Stable Fluids simulation (Stam 1999) with curl + stream-function
//  projection, matching Telegram's DustFluidSimulation. Particles advect along
//  the stream function's level lines so they swirl smoothly in incompressible
//  eddies instead of moving in rigid straight lines.
//

import Foundation
import Metal

@MainActor
final class AssistantDustFluidSimulation {
    struct Splat {
        var position: SIMD2<Float>
        var force: SIMD2<Float>
        var radius: Float
        var padding: Float = 0.0

        init(position: SIMD2<Float>, force: SIMD2<Float>, radius: Float) {
            self.position = position
            self.force = force
            self.radius = radius
        }
    }

    private struct Params {
        var timeStep: Float
        var velocityDissipation: Float
        var pressureScale: Float
    }

    private static let preferredCellSize: Float = 3.0
    private static let maxGridDimension: Float = 256.0
    private static let maxSplatCount = 128

    private static let velocityDissipation: Float = 0.2
    private static let pressureDecay: Float = 0.8
    private static let pressureIterations = 20
    /// Semi-Lagrangian advection is unconditionally stable; sizing `maxStep` for
    /// 2x simulation speed at 60Hz avoids forced 2-3x substeps on normal frames.
    private static let maxStep: Float = 1.0 / 28.0
    private static let streamFunctionIterations = 30

    static let sweepDuration: Float = 0.8
    static let releaseWindow: Float = 0.8
    private static let areaPerSplat: Float = 700.0
    private static let initialSplatCount: Int = 3

    let size: SIMD2<Float>
    let cellSize: Float
    let gridWidth: Int
    let gridHeight: Int

    private var velocity0: MTLTexture
    private var velocity1: MTLTexture
    private var pressure0: MTLTexture
    private var pressure1: MTLTexture
    private let divergence: MTLTexture
    private let curl: MTLTexture
    private var stream0: MTLTexture
    private var stream1: MTLTexture
    private var gridSplatsBuffer: [Splat] = []
    private var isCleared = false

    var streamFunctionTexture: MTLTexture {
        stream0
    }

    private static func computeGridParameters(for size: SIMD2<Float>) -> (cellSize: Float, width: Int, height: Int)? {
        guard size.x > 0, size.y > 0 else { return nil }
        let cellSize = max(Self.preferredCellSize, max(size.x, size.y) / Self.maxGridDimension)
        let gridWidth = max(1, Int((size.x / cellSize).rounded(.up)))
        let gridHeight = max(1, Int((size.y / cellSize).rounded(.up)))
        return (cellSize, gridWidth, gridHeight)
    }

    func matches(size targetSize: SIMD2<Float>) -> Bool {
        guard let target = Self.computeGridParameters(for: targetSize) else { return false }
        return target.width == gridWidth
            && target.height == gridHeight
            && abs(target.cellSize - cellSize) < 0.01
    }

    init?(device: MTLDevice, size: SIMD2<Float>) {
        guard let params = Self.computeGridParameters(for: size) else { return nil }
        self.size = size
        cellSize = params.cellSize
        gridWidth = params.width
        gridHeight = params.height

        func makeTexture(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: params.width,
                height: params.height,
                mipmapped: false
            )
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            let tex = device.makeTexture(descriptor: desc)
            tex?.label = label
            return tex
        }

        guard let v0 = makeTexture(.rg16Float, "AssistantDustFluid.velocity0"),
              let v1 = makeTexture(.rg16Float, "AssistantDustFluid.velocity1"),
              let p0 = makeTexture(.r16Float, "AssistantDustFluid.pressure0"),
              let p1 = makeTexture(.r16Float, "AssistantDustFluid.pressure1"),
              let div = makeTexture(.r16Float, "AssistantDustFluid.divergence"),
              let curl = makeTexture(.r16Float, "AssistantDustFluid.curl"),
              let sf0 = makeTexture(.r32Float, "AssistantDustFluid.stream0"),
              let sf1 = makeTexture(.r32Float, "AssistantDustFluid.stream1")
        else {
            return nil
        }

        velocity0 = v0
        velocity1 = v1
        pressure0 = p0
        pressure1 = p1
        divergence = div
        self.curl = curl
        stream0 = sf0
        stream1 = sf1
    }

    func encode(
        encoder: MTLComputeCommandEncoder,
        pipelines: AssistantDustMetalPipelines,
        timeStep: Float,
        splats: [Splat]
    ) {
        let tgSize = MTLSize(width: 8, height: 8, depth: 1)
        let tgCount = MTLSize(
            width: (gridWidth + tgSize.width - 1) / tgSize.width,
            height: (gridHeight + tgSize.height - 1) / tgSize.height,
            depth: 1
        )

        @inline(__always)
        func dispatch2(_ pipeline: MTLComputePipelineState, _ t0: MTLTexture, _ t1: MTLTexture) {
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(t0, index: 0)
            encoder.setTexture(t1, index: 1)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
        }

        @inline(__always)
        func dispatch3(_ pipeline: MTLComputePipelineState, _ t0: MTLTexture, _ t1: MTLTexture, _ t2: MTLTexture) {
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(t0, index: 0)
            encoder.setTexture(t1, index: 1)
            encoder.setTexture(t2, index: 2)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
        }

        if !isCleared {
            isCleared = true
            encoder.setComputePipelineState(pipelines.fluidClearHalf)
            encoder.setTexture(velocity0, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(velocity1, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(pressure0, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(pressure1, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(divergence, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(curl, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)

            encoder.setComputePipelineState(pipelines.fluidClearFloat)
            encoder.setTexture(stream0, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            encoder.setTexture(stream1, index: 0)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
        }

        if !splats.isEmpty {
            gridSplatsBuffer.removeAll(keepingCapacity: true)
            let invCell = 1.0 / cellSize
            for splat in splats.suffix(Self.maxSplatCount) {
                gridSplatsBuffer.append(
                    Splat(
                        position: splat.position * invCell,
                        force: splat.force * invCell,
                        radius: splat.radius * invCell
                    )
                )
            }
            var splatCount = UInt32(gridSplatsBuffer.count)
            gridSplatsBuffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    encoder.setBytes(base, length: raw.count, index: 0)
                }
            }
            encoder.setBytes(&splatCount, length: MemoryLayout<UInt32>.stride, index: 1)
            dispatch2(pipelines.fluidSplat, velocity0, velocity1)
            swap(&velocity0, &velocity1)
        }

        guard timeStep > 0 else { return }

        let stepCount = min(4, max(1, Int((timeStep / Self.maxStep).rounded(.up))))
        var params = Params(
            timeStep: timeStep / Float(stepCount),
            velocityDissipation: Self.velocityDissipation,
            pressureScale: Self.pressureDecay
        )

        for _ in 0 ..< stepCount {
            dispatch2(pipelines.fluidDivergence, velocity0, divergence)

            encoder.setComputePipelineState(pipelines.fluidPressure)
            encoder.setTexture(divergence, index: 1)
            for i in 0 ..< Self.pressureIterations {
                if i == 0 {
                    params.pressureScale = Self.pressureDecay
                    encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
                } else if i == 1 {
                    params.pressureScale = 1.0
                    encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
                }
                encoder.setTexture(pressure0, index: 0)
                encoder.setTexture(pressure1, index: 2)
                encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
                swap(&pressure0, &pressure1)
            }

            dispatch3(pipelines.fluidGradientSubtract, pressure0, velocity0, velocity1)
            swap(&velocity0, &velocity1)

            encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
            dispatch2(pipelines.fluidAdvect, velocity0, velocity1)
            swap(&velocity0, &velocity1)
        }

        dispatch2(pipelines.fluidCurl, velocity0, curl)
        encoder.setComputePipelineState(pipelines.fluidStreamFunction)
        encoder.setTexture(curl, index: 1)
        for _ in 0 ..< Self.streamFunctionIterations {
            encoder.setTexture(stream0, index: 0)
            encoder.setTexture(stream1, index: 2)
            encoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            swap(&stream0, &stream1)
        }
    }

    static func sweepProgress(phase: Float) -> Float {
        max(0, min(1, phase / sweepDuration))
    }

    static func appendDissolveSplats(
        into result: inout [Splat],
        itemOrigin: SIMD2<Float>,
        itemSize: SIMD2<Float>,
        previousPhase: Float,
        phase: Float,
        verticalDirection: Float,
        generator: inout some RandomNumberGenerator
    ) {
        let prevProgress = sweepProgress(phase: previousPhase)
        let progress = sweepProgress(phase: phase)
        if progress <= prevProgress, previousPhase > 0 {
            return
        }

        func makeSplat(xFraction: Float, magnitude: ClosedRange<Float>, spread: Float) -> Splat {
            let pos = itemOrigin + SIMD2<Float>(
                xFraction * itemSize.x,
                Float.random(in: 0 ... 1, using: &generator) * itemSize.y
            )
            let angle = Float.pi * 0.5 + Float.random(in: -spread ... spread, using: &generator)
            let force = SIMD2<Float>(cos(angle), sin(angle) * verticalDirection)
                * Float.random(in: magnitude, using: &generator)
            return Splat(position: pos, force: force, radius: Float.random(in: 10 ... 18, using: &generator))
        }

        if previousPhase <= 0 {
            for _ in 0 ..< initialSplatCount {
                result.append(makeSplat(xFraction: Float.random(in: 0 ... 1, using: &generator), magnitude: 9 ... 22, spread: .pi))
            }
        }

        let totalCount = max(4.0, itemSize.x * itemSize.y / areaPerSplat)
        let count = Int(totalCount * progress) - Int(totalCount * prevProgress)
        if count > 0 {
            let windowPos = -releaseWindow + (1.0 + releaseWindow) * progress
            let lower = max(0, windowPos)
            let upper = min(1, windowPos + releaseWindow)
            for _ in 0 ..< count {
                let xFrac = lower < upper ? Float.random(in: lower ... upper, using: &generator) : lower
                result.append(makeSplat(xFraction: xFrac, magnitude: 22 ... 56, spread: .pi * 0.3))
            }
        }
    }
}
