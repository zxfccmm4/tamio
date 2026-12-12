//
//  AssistantDustMetalEngine.swift
//  AssistantUI
//
//  Cross-platform CAMetalLayer + 120Hz CADisplayLink renderer hosting active
//  Telegram-style fluid + instanced particle disintegrations on iOS & macOS.
//

import CoreGraphics
import Metal
import QuartzCore
import SwiftUI

#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

// MARK: - Pending Emission Request

struct AssistantDustEmission: Identifiable {
    let id = UUID()
    let frame: CGRect
    let image: CGImage
    let delay: TimeInterval
}

// MARK: - Metal Renderer

@MainActor
final class AssistantDustMetalRenderer {
    private final class DustItem {
        let frame: CGRect
        let texture: MTLTexture
        let particleColumns: Int
        let particleRows: Int
        let particleBuffer: MTLBuffer
        let startDelay: TimeInterval

        var elapsedDelay: TimeInterval = 0
        var phase: Float = 0
        var duration: Double = 0
        var isInitialized = false

        var particleCount: Int {
            particleColumns * particleRows
        }

        init?(device: MTLDevice, frame: CGRect, cgImage: CGImage, delay: TimeInterval) {
            guard frame.width >= 2, frame.height >= 2,
                  let texture = Self.makePremultipliedTexture(device: device, cgImage: cgImage)
            else {
                return nil
            }

            // 1 particle per point for normal cards & bubbles (exact Telegram density),
            // gracefully capping giant full-screen canvases around ~65k particles.
            let area = Double(frame.width * frame.height)
            let maxParticles = 65000.0
            let step = area > maxParticles ? sqrt(area / maxParticles) : 1.0
            let cols = max(8, Int((Double(frame.width) / step).rounded()))
            let rows = max(8, Int((Double(frame.height) / step).rounded()))
            let count = cols * rows

            // Matches `Particle` in AssistantDustMetalShaders.swift: 8 Float32s = 32 bytes.
            guard let buffer = device.makeBuffer(length: count * 32, options: .storageModePrivate) else {
                return nil
            }
            buffer.label = "AssistantDust.particles"

            self.frame = frame
            self.texture = texture
            particleColumns = cols
            particleRows = rows
            particleBuffer = buffer
            startDelay = delay
        }

        private static func makePremultipliedTexture(device: MTLDevice, cgImage: CGImage) -> MTLTexture? {
            let maxDim = 2048
            var width = cgImage.width
            var height = cgImage.height
            guard width > 0, height > 0 else { return nil }

            // Zero-copy upload fast path when the snapshot is already an 8-bit
            // premultiplied BGRA or RGBA bitmap within texture bounds.
            if width <= maxDim,
               height <= maxDim,
               cgImage.bitsPerComponent == 8,
               cgImage.bitsPerPixel == 32,
               cgImage.bytesPerRow >= width * 4,
               cgImage.colorSpace?.model == .rgb,
               let directFormat = directMetalPixelFormat(for: cgImage),
               let rawData = cgImage.dataProvider?.data,
               CFDataGetLength(rawData) == cgImage.bytesPerRow * height,
               let bytePtr = CFDataGetBytePtr(rawData)
            {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: directFormat,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = .shaderRead
                if let texture = device.makeTexture(descriptor: desc) {
                    texture.replace(
                        region: MTLRegionMake2D(0, 0, width, height),
                        mipmapLevel: 0,
                        withBytes: bytePtr,
                        bytesPerRow: cgImage.bytesPerRow
                    )
                    return texture
                }
            }

            if width > maxDim || height > maxDim {
                let scale = Double(maxDim) / Double(max(width, height))
                width = max(1, Int(Double(width) * scale))
                height = max(1, Int(Double(height) * scale))
            }

            let bytesPerRow = width * 4
            var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            guard let ctx = CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }

            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: bytes,
                bytesPerRow: bytesPerRow
            )
            return texture
        }

        private static func directMetalPixelFormat(for cgImage: CGImage) -> MTLPixelFormat? {
            switch (cgImage.alphaInfo, cgImage.byteOrderInfo) {
            case (.premultipliedFirst, .order32Little):
                .bgra8Unorm
            case (.premultipliedLast, .order32Big), (.premultipliedLast, .orderDefault):
                .rgba8Unorm
            default:
                nil
            }
        }
    }

    /// Matches `ParticleFluidParams` in AssistantDustMetalShaders.swift.
    private struct ParticleFluidParams {
        var itemOrigin: SIMD2<Float>
        var itemSize: SIMD2<Float>
        var cellSize: Float
        var isEnabled: Float
    }

    private weak var metalLayer: CAMetalLayer?
    private let pipelines: AssistantDustMetalPipelines
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private var items: [DustItem] = []
    private var fluid: AssistantDustFluidSimulation?
    private var pendingSplats: [AssistantDustFluidSimulation.Splat] = []
    private var rng = SystemRandomNumberGenerator()
    private var lastTimestamp: CFTimeInterval?

    var animationSpeed: Float = 1.05
    var animateDown = false
    var onActiveChanged: ((Bool) -> Void)?

    var hasActiveItems: Bool { !items.isEmpty }

    init(metalLayer: CAMetalLayer, pipelines: AssistantDustMetalPipelines) {
        self.metalLayer = metalLayer
        self.pipelines = pipelines

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        renderPassDescriptor = passDesc

        metalLayer.device = pipelines.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = nil
        metalLayer.presentsWithTransaction = false
    }

    func enqueue(_ emissions: [AssistantDustEmission]) {
        guard !emissions.isEmpty else { return }
        let wasEmpty = items.isEmpty
        var addedAny = false
        for emission in emissions {
            guard let item = DustItem(
                device: pipelines.device,
                frame: emission.frame,
                cgImage: emission.image,
                delay: emission.delay
            ) else {
                continue
            }
            items.append(item)
            addedAny = true
        }
        guard addedAny else { return }

        if wasEmpty {
            lastTimestamp = nil
            onActiveChanged?(true)
        }
        // Render frame 0 once for the whole batch so cards are covered with zero flicker
        // and without stalling `nextDrawable()` per item.
        renderFrame(timestamp: CACurrentMediaTime(), forceZeroDelta: wasEmpty)
    }

    func enqueue(_ emission: AssistantDustEmission) {
        enqueue([emission])
    }

    func step(timestamp: CFTimeInterval) {
        renderFrame(timestamp: timestamp, forceZeroDelta: false)
    }

    func updateDrawableSize(bounds: CGRect, scale: CGFloat) {
        guard let metalLayer else { return }
        let clampedScale = max(1, min(scale, 3))
        if metalLayer.contentsScale != clampedScale {
            metalLayer.contentsScale = clampedScale
        }
        let target: CGSize
        if hasActiveItems {
            let w = max(1, (bounds.width * clampedScale).rounded())
            let h = max(1, (bounds.height * clampedScale).rounded())
            target = CGSize(width: w, height: h)
        } else {
            target = CGSize(width: 1, height: 1)
        }
        if metalLayer.drawableSize != target {
            metalLayer.drawableSize = target
        }
    }

    func prepareDrawableSizeForActiveEmission(bounds: CGRect, scale: CGFloat) {
        guard let metalLayer else { return }
        let clampedScale = max(1, min(scale, 3))
        if metalLayer.contentsScale != clampedScale {
            metalLayer.contentsScale = clampedScale
        }
        let target = CGSize(
            width: max(1, (bounds.width * clampedScale).rounded()),
            height: max(1, (bounds.height * clampedScale).rounded())
        )
        if metalLayer.drawableSize != target {
            metalLayer.drawableSize = target
        }
    }

    private func renderFrame(timestamp: CFTimeInterval, forceZeroDelta: Bool) {
        guard let metalLayer else { return }
        let bounds = metalLayer.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }

        let deltaTime: Double
        if forceZeroDelta {
            deltaTime = 0
            lastTimestamp = timestamp
        } else if let prev = lastTimestamp {
            let raw = timestamp - prev
            lastTimestamp = timestamp
            deltaTime = (raw <= 0.0005 || raw >= 0.1) ? (1.0 / 60.0) : raw
        } else {
            lastTimestamp = timestamp
            deltaTime = 0
        }

        let containerHeight = Float(bounds.height)
        var verticalDirection: Float = animateDown ? -1.0 : 1.0

        // Advance phases & generate fluid splats along each item's wandering sweep front.
        var removedAny = false
        for i in stride(from: items.count - 1, through: 0, by: -1) {
            let item = items[i]
            if item.elapsedDelay < item.startDelay {
                item.elapsedDelay += deltaTime
                continue
            }
            let prevPhase = item.phase
            item.phase += Float(deltaTime) * animationSpeed
            item.duration += deltaTime

            // Sweep finishes at phase 0.8; grains then live up to ~2.1s (4.1 sim time at 2x speed).
            if item.phase >= 4.0, item.duration >= (0.8 / Double(animationSpeed) + 2.1) {
                items.remove(at: i)
                removedAny = true
            } else if deltaTime > 0 {
                let itemOrigin = SIMD2<Float>(Float(item.frame.minX), containerHeight - Float(item.frame.maxY))
                let itemSize = SIMD2<Float>(Float(item.frame.width), Float(item.frame.height))
                AssistantDustFluidSimulation.appendDissolveSplats(
                    into: &pendingSplats,
                    itemOrigin: itemOrigin,
                    itemSize: itemSize,
                    previousPhase: prevPhase,
                    phase: item.phase,
                    verticalDirection: verticalDirection,
                    generator: &rng
                )
            }
        }

        if removedAny && items.isEmpty {
            fluid = nil
            pendingSplats.removeAll()
            clearAndReleaseDrawable(metalLayer: metalLayer)
            onActiveChanged?(false)
            return
        }

        guard !items.isEmpty else { return }

        let fluidSize = SIMD2<Float>(Float(bounds.width), Float(bounds.height))
        if fluid == nil || fluid?.matches(size: fluidSize) == false {
            fluid = AssistantDustFluidSimulation(device: pipelines.device, size: fluidSize)
        }

        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = pipelines.commandQueue.makeCommandBuffer()
        else {
            return
        }

        // Pass 1: Compute (Fluid solver + Particle init & advection)
        if let computeEncoder = commandBuffer.makeComputeCommandEncoder() {
            var simTimeStep = Float(deltaTime) * 2.0

            if let fluid, deltaTime > 0 {
                fluid.encode(
                    encoder: computeEncoder,
                    pipelines: pipelines,
                    timeStep: simTimeStep,
                    splats: pendingSplats
                )
                pendingSplats.removeAll(keepingCapacity: true)
            }

            let tgSize = MTLSize(width: 64, height: 1, depth: 1)

            var didBindInit = false
            for item in items where !item.isInitialized {
                item.isInitialized = true
                if !didBindInit {
                    didBindInit = true
                    computeEncoder.setComputePipelineState(pipelines.initializeParticle)
                    computeEncoder.setBytes(&verticalDirection, length: 4, index: 1)
                }
                var particleCount = SIMD2<UInt32>(UInt32(item.particleColumns), UInt32(item.particleRows))
                let tgCount = MTLSize(width: (item.particleCount + tgSize.width - 1) / tgSize.width, height: 1, depth: 1)
                computeEncoder.setBuffer(item.particleBuffer, offset: 0, index: 0)
                computeEncoder.setBytes(&particleCount, length: 8, index: 2)
                computeEncoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
            }

            if deltaTime > 0 {
                var didBindUpdate = false
                let streamTex = fluid?.streamFunctionTexture
                for item in items where item.elapsedDelay >= item.startDelay {
                    if !didBindUpdate {
                        didBindUpdate = true
                        computeEncoder.setComputePipelineState(pipelines.updateParticle)
                        computeEncoder.setBytes(&simTimeStep, length: 4, index: 3)
                        computeEncoder.setBytes(&verticalDirection, length: 4, index: 4)
                        if let streamTex {
                            computeEncoder.setTexture(streamTex, index: 0)
                        }
                    }
                    var particleCount = SIMD2<UInt32>(UInt32(item.particleColumns), UInt32(item.particleRows))
                    let tgCount = MTLSize(width: (item.particleCount + tgSize.width - 1) / tgSize.width, height: 1, depth: 1)
                    computeEncoder.setBuffer(item.particleBuffer, offset: 0, index: 0)
                    computeEncoder.setBytes(&particleCount, length: 8, index: 1)
                    var phase = item.phase
                    computeEncoder.setBytes(&phase, length: 4, index: 2)

                    var fluidParams = ParticleFluidParams(
                        itemOrigin: SIMD2<Float>(Float(item.frame.minX), containerHeight - Float(item.frame.maxY)),
                        itemSize: SIMD2<Float>(Float(item.frame.width), Float(item.frame.height)),
                        cellSize: fluid?.cellSize ?? 1.0,
                        isEnabled: fluid != nil ? 1.0 : 0.0
                    )
                    computeEncoder.setBytes(&fluidParams, length: MemoryLayout<ParticleFluidParams>.stride, index: 5)
                    if streamTex == nil {
                        computeEncoder.setTexture(item.texture, index: 0)
                    }
                    computeEncoder.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tgSize)
                }
            }
            computeEncoder.endEncoding()
        }

        // Pass 2: Render all instanced grains directly into the transparent CAMetalLayer
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture

        if let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
            renderEncoder.setRenderPipelineState(pipelines.renderPipeline)

            let containerW = Float(bounds.width)
            let containerH = Float(bounds.height)

            for item in items {
                let itemOriginY = containerH - Float(item.frame.maxY)
                var normalizedRect = SIMD4<Float>(
                    Float(item.frame.minX) / containerW,
                    itemOriginY / containerH,
                    Float(item.frame.width) / containerW,
                    Float(item.frame.height) / containerH
                )
                var size = SIMD2<Float>(Float(item.frame.width), Float(item.frame.height))
                var resolution = SIMD2<UInt32>(UInt32(item.particleColumns), UInt32(item.particleRows))

                renderEncoder.setVertexBytes(&normalizedRect, length: 16, index: 0)
                renderEncoder.setVertexBytes(&size, length: 8, index: 1)
                renderEncoder.setVertexBytes(&resolution, length: 8, index: 2)
                renderEncoder.setVertexBuffer(item.particleBuffer, offset: 0, index: 3)
                renderEncoder.setFragmentTexture(item.texture, index: 0)

                renderEncoder.drawPrimitives(
                    type: .triangleStrip,
                    vertexStart: 0,
                    vertexCount: 4,
                    instanceCount: item.particleCount
                )
            }

            renderEncoder.endEncoding()
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func clearAndReleaseDrawable(metalLayer: CAMetalLayer) {
        // Shrink to 1x1 before clearing so CAMetalLayer releases full-resolution
        // Retina IOSurface swapchain buffers while displaying pure transparency.
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = pipelines.commandQueue.makeCommandBuffer()
        else { return }
        renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) {
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

// MARK: - Platform Metal Host Views

private final class DisplayLinkProxy: NSObject {
    private let onTick: @MainActor (CADisplayLink) -> Void

    init(onTick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.onTick = onTick
    }

    @MainActor
    @objc func handleTick(_ link: CADisplayLink) {
        onTick(link)
    }
}

private final class DisplayLinkBox: @unchecked Sendable {
    var link: CADisplayLink?

    func invalidate() {
        link?.invalidate()
        link = nil
    }

    deinit {
        link?.invalidate()
    }
}

#if os(iOS)
    final class AssistantDustMetalHostView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }

        private var metalLayer: CAMetalLayer {
            // Guaranteed by `layerClass`.
            layer as! CAMetalLayer
        }

        private var renderer: AssistantDustMetalRenderer?
        private let displayLinkBox = DisplayLinkBox()
        private var lastProcessedSequence: UInt64 = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isOpaque = false
            metalLayer.isOpaque = false
            metalLayer.backgroundColor = nil
            metalLayer.drawableSize = CGSize(width: 1, height: 1)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func ensureRenderer(pipelines: AssistantDustMetalPipelines) -> AssistantDustMetalRenderer {
            if let renderer { return renderer }
            let r = AssistantDustMetalRenderer(metalLayer: metalLayer, pipelines: pipelines)
            r.onActiveChanged = { [weak self] active in
                self?.setDisplayLinkActive(active)
            }
            renderer = r
            return r
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let renderer, renderer.hasActiveItems else { return }
            let scale = window?.screen.scale ?? traitCollection.displayScale
            renderer.updateDrawableSize(bounds: bounds, scale: max(1, scale))
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                setDisplayLinkActive(false)
            } else if let renderer, renderer.hasActiveItems {
                let scale = window?.screen.scale ?? traitCollection.displayScale
                renderer.updateDrawableSize(bounds: bounds, scale: max(1, scale))
                setDisplayLinkActive(true)
            }
        }

        func drainPendingEmissions(from controller: AssistantDisintegrationController) {
            guard controller.emissionSequence != lastProcessedSequence else { return }
            lastProcessedSequence = controller.emissionSequence
            let pending = controller.takePendingEmissions()
            guard !pending.isEmpty, let pipelines = AssistantDustMetalPipelines.sharedIfReady else { return }
            let renderer = ensureRenderer(pipelines: pipelines)
            let scale = window?.screen.scale ?? traitCollection.displayScale
            renderer.prepareDrawableSizeForActiveEmission(bounds: bounds, scale: max(1, scale))
            renderer.enqueue(pending)
        }

        func tearDown() {
            setDisplayLinkActive(false)
        }

        private func setDisplayLinkActive(_ active: Bool) {
            if active {
                guard displayLinkBox.link == nil, window != nil else { return }
                let proxy = DisplayLinkProxy { [weak self] link in
                    guard let self else {
                        link.invalidate()
                        return
                    }
                    handleDisplayLink(link)
                }
                let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleTick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                displayLinkBox.link = link
            } else {
                displayLinkBox.invalidate()
            }
        }

        private func handleDisplayLink(_ link: CADisplayLink) {
            renderer?.step(timestamp: link.timestamp)
        }
    }

    struct AssistantDustMetalOverlayRepresentable: UIViewRepresentable {
        @Bindable var controller: AssistantDisintegrationController

        func makeUIView(context _: Context) -> AssistantDustMetalHostView {
            let view = AssistantDustMetalHostView()
            controller.metalOverlayView = view
            return view
        }

        func updateUIView(_ uiView: AssistantDustMetalHostView, context _: Context) {
            if controller.metalOverlayView !== uiView {
                controller.metalOverlayView = uiView
            }
            uiView.drainPendingEmissions(from: controller)
        }

        static func dismantleUIView(_ uiView: AssistantDustMetalHostView, coordinator _: ()) {
            uiView.tearDown()
        }
    }

#elseif os(macOS)
    final class AssistantDustMetalHostView: NSView {
        private var metalLayer: CAMetalLayer?
        private var renderer: AssistantDustMetalRenderer?
        private let displayLinkBox = DisplayLinkBox()
        private var lastProcessedSequence: UInt64 = 0

        override var isFlipped: Bool { true }

        override func hitTest(_: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            let layer = CAMetalLayer()
            layer.isOpaque = false
            layer.backgroundColor = nil
            layer.drawableSize = CGSize(width: 1, height: 1)
            self.layer = layer
            metalLayer = layer
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func ensureRenderer(pipelines: AssistantDustMetalPipelines) -> AssistantDustMetalRenderer? {
            if let renderer { return renderer }
            guard let metalLayer else { return nil }
            let r = AssistantDustMetalRenderer(metalLayer: metalLayer, pipelines: pipelines)
            r.onActiveChanged = { [weak self] active in
                self?.setDisplayLinkActive(active)
            }
            renderer = r
            return r
        }

        override func layout() {
            super.layout()
            metalLayer?.frame = bounds
            guard let renderer, renderer.hasActiveItems else { return }
            let scale = window?.backingScaleFactor ?? 2.0
            renderer.updateDrawableSize(bounds: bounds, scale: scale)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                setDisplayLinkActive(false)
            } else {
                metalLayer?.frame = bounds
                if let renderer, renderer.hasActiveItems {
                    let scale = window?.backingScaleFactor ?? 2.0
                    renderer.updateDrawableSize(bounds: bounds, scale: scale)
                    setDisplayLinkActive(true)
                }
            }
        }

        func drainPendingEmissions(from controller: AssistantDisintegrationController) {
            guard controller.emissionSequence != lastProcessedSequence else { return }
            lastProcessedSequence = controller.emissionSequence
            let pending = controller.takePendingEmissions()
            guard !pending.isEmpty,
                  let pipelines = AssistantDustMetalPipelines.sharedIfReady,
                  let renderer = ensureRenderer(pipelines: pipelines)
            else { return }
            metalLayer?.frame = bounds
            let scale = window?.backingScaleFactor ?? 2.0
            renderer.prepareDrawableSizeForActiveEmission(bounds: bounds, scale: scale)
            renderer.enqueue(pending)
        }

        func tearDown() {
            setDisplayLinkActive(false)
        }

        private func setDisplayLinkActive(_ active: Bool) {
            if active {
                guard displayLinkBox.link == nil, window != nil else { return }
                let proxy = DisplayLinkProxy { [weak self] link in
                    guard let self else {
                        link.invalidate()
                        return
                    }
                    handleDisplayLink(link)
                }
                let link = displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleTick(_:)))
                link.add(to: .main, forMode: .common)
                displayLinkBox.link = link
            } else {
                displayLinkBox.invalidate()
            }
        }

        private func handleDisplayLink(_ link: CADisplayLink) {
            renderer?.step(timestamp: link.timestamp)
        }
    }

    struct AssistantDustMetalOverlayRepresentable: NSViewRepresentable {
        @Bindable var controller: AssistantDisintegrationController

        func makeNSView(context _: Context) -> AssistantDustMetalHostView {
            let view = AssistantDustMetalHostView()
            controller.metalOverlayView = view
            return view
        }

        func updateNSView(_ nsView: AssistantDustMetalHostView, context _: Context) {
            if controller.metalOverlayView !== nsView {
                controller.metalOverlayView = nsView
            }
            nsView.drainPendingEmissions(from: controller)
        }

        static func dismantleNSView(_ nsView: AssistantDustMetalHostView, coordinator _: ()) {
            nsView.tearDown()
        }
    }
#endif
