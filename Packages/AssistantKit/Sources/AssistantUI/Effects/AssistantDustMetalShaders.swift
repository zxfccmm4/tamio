//
//  AssistantDustMetalShaders.swift
//  AssistantUI
//
//  Runtime-compiled Metal shaders implementing a Telegram-inspired GPU dust
//  disintegration pipeline:
//  - 2D Stable Fluids velocity solver with curl & stream-function projection
//    (incompressible swirling eddies that never clump)
//  - Per-point instanced particle simulation with pre-break loosening shiver,
//    two-octave Perlin wandering release front, RK2 midpoint fluid advection,
//    coherent patch lifetimes, square -> disc -> 1px grain dwindling, air-hang
//    deceleration, and firework-crackle warm-white glint + Gaussian bloom
//

import Foundation
import Metal

// MARK: - Compiled Pipeline Cache

final class AssistantDustMetalPipelines: @unchecked Sendable {
    private enum CacheState {
        case uninitialized
        case loaded(AssistantDustMetalPipelines?)
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var state: CacheState = .uninitialized
        var warmUpStarted = false
    }

    private static let storage = Storage()

    /// Returns the compiled Metal pipelines synchronously, compiling on demand if
    /// background warmup has not finished yet.
    static var shared: AssistantDustMetalPipelines? {
        if let ready = storage.lock.withLock({ () -> AssistantDustMetalPipelines?? in
            if case let .loaded(pipelines) = storage.state {
                return pipelines
            }
            return nil
        }) {
            return ready
        }

        let built = buildDefault()
        return storage.lock.withLock {
            if case let .loaded(existing) = storage.state {
                return existing
            }
            storage.state = .loaded(built)
            return built
        }
    }

    /// Non-blocking accessor used on hot UI paths so triggering a deletion never
    /// stalls the main thread compiling Metal shaders.
    static var sharedIfReady: AssistantDustMetalPipelines? {
        storage.lock.withLock {
            if case let .loaded(pipelines) = storage.state {
                return pipelines
            }
            return nil
        }
    }

    /// Compiles the runtime Metal library and all 12 pipeline states once on a
    /// background utility thread. Safe to call repeatedly.
    static func warmUpAsync() {
        let shouldLaunch = storage.lock.withLock { () -> Bool in
            if case .loaded = storage.state { return false }
            if storage.warmUpStarted { return false }
            storage.warmUpStarted = true
            return true
        }
        guard shouldLaunch else { return }

        Task.detached(priority: .utility) {
            let built = buildDefault()
            storage.lock.withLock {
                if case .uninitialized = storage.state {
                    storage.state = .loaded(built)
                }
            }
        }
    }

    private static func buildDefault() -> AssistantDustMetalPipelines? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return AssistantDustMetalPipelines(device: device)
    }

    let device: MTLDevice
    let commandQueue: MTLCommandQueue

    // Particle compute + render pipelines
    let initializeParticle: MTLComputePipelineState
    let updateParticle: MTLComputePipelineState
    let renderPipeline: MTLRenderPipelineState

    // Fluid simulation compute pipelines
    let fluidClearHalf: MTLComputePipelineState
    let fluidClearFloat: MTLComputePipelineState
    let fluidSplat: MTLComputePipelineState
    let fluidCurl: MTLComputePipelineState
    let fluidDivergence: MTLComputePipelineState
    let fluidPressure: MTLComputePipelineState
    let fluidGradientSubtract: MTLComputePipelineState
    let fluidStreamFunction: MTLComputePipelineState
    let fluidAdvect: MTLComputePipelineState

    private init?(device: MTLDevice) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        commandQueue = queue

        let options = MTLCompileOptions()
        options.fastMathEnabled = true
        guard let library = try? device.makeLibrary(source: Self.metalSource, options: options) else {
            return nil
        }

        func makeCompute(_ name: String) -> MTLComputePipelineState? {
            guard let fn = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: fn)
        }

        guard let initFn = makeCompute("dustEffectInitializeParticle"),
              let updateFn = makeCompute("dustEffectUpdateParticle"),
              let clearHalf = makeCompute("dustFluidClearHalf"),
              let clearFloat = makeCompute("dustFluidClearFloat"),
              let splat = makeCompute("dustFluidSplat"),
              let curl = makeCompute("dustFluidCurl"),
              let divergence = makeCompute("dustFluidDivergence"),
              let pressure = makeCompute("dustFluidPressure"),
              let gradientSubtract = makeCompute("dustFluidGradientSubtract"),
              let streamFunction = makeCompute("dustFluidStreamFunction"),
              let advect = makeCompute("dustFluidAdvect"),
              let vertexFn = library.makeFunction(name: "dustEffectVertex"),
              let fragmentFn = library.makeFunction(name: "dustEffectFragment")
        else {
            return nil
        }

        let renderDesc = MTLRenderPipelineDescriptor()
        renderDesc.vertexFunction = vertexFn
        renderDesc.fragmentFunction = fragmentFn
        renderDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        renderDesc.colorAttachments[0].isBlendingEnabled = true
        renderDesc.colorAttachments[0].rgbBlendOperation = .add
        renderDesc.colorAttachments[0].alphaBlendOperation = .add
        renderDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        renderDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        renderDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        renderDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let renderPSO = try? device.makeRenderPipelineState(descriptor: renderDesc) else {
            return nil
        }

        initializeParticle = initFn
        updateParticle = updateFn
        renderPipeline = renderPSO
        fluidClearHalf = clearHalf
        fluidClearFloat = clearFloat
        fluidSplat = splat
        fluidCurl = curl
        fluidDivergence = divergence
        fluidPressure = pressure
        fluidGradientSubtract = gradientSubtract
        fluidStreamFunction = streamFunction
        fluidAdvect = advect
    }

    // MARK: - Embedded Metal Source

    private static let metalSource = #"""
    #include <metal_stdlib>
    using namespace metal;

    // MARK: - Fast Stateless Hash PRNG & Value-Gradient Noise

    static inline uint dustHash(uint x) {
        x ^= x >> 16;
        x *= 0x7feb352du;
        x ^= x >> 15;
        x *= 0x846ca68bu;
        x ^= x >> 16;
        return x;
    }

    static inline float dustRandom(uint particleId, uint salt) {
        return float(dustHash(particleId * 0x9e3779b9u + salt) >> 8) * (1.0f / 16777216.0f);
    }

    static inline float2 dustGrad(float2 z) {
        int n = int(z.x) + int(z.y) * 11111;
        n = (n << 13) ^ n;
        n = (n * (n * n * 15731 + 789221) + 1376312589) >> 16;
        n &= 7;
        float2 gr = float2(n & 1, n >> 1) * 2.0f - 1.0f;
        return (n >= 6) ? float2(0.0f, gr.x) :
               (n >= 4) ? float2(gr.x, 0.0f) :
                          gr;
    }

    static inline float dustNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0f - 2.0f * f);
        return mix(
            mix(dot(dustGrad(i + float2(0.0f, 0.0f)), f - float2(0.0f, 0.0f)),
                dot(dustGrad(i + float2(1.0f, 0.0f)), f - float2(1.0f, 0.0f)), u.x),
            mix(dot(dustGrad(i + float2(0.0f, 1.0f)), f - float2(0.0f, 1.0f)),
                dot(dustGrad(i + float2(1.0f, 1.0f)), f - float2(1.0f, 1.0f)), u.x),
            u.y
        );
    }

    // MARK: - 2D Stable Fluids Solver (Stam 1999 + Stream Function)

    struct DustFluidSplat {
        float2 position;
        float2 force;
        float radius;
        float padding;
    };

    struct DustFluidParams {
        float timeStep;
        float velocityDissipation;
        float pressureScale;
    };

    static inline bool dustFluidIsOutsideHalf(texture2d<half, access::write> tex, uint2 gid) {
        return gid.x >= tex.get_width() || gid.y >= tex.get_height();
    }

    static inline half4 dustFluidRead(texture2d<half, access::read> tex, int2 position) {
        int2 maxPos = int2(tex.get_width(), tex.get_height()) - 1;
        return tex.read(uint2(clamp(position, int2(0), maxPos)));
    }

    kernel void dustFluidClearHalf(
        texture2d<half, access::write> output [[ texture(0) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(output, gid)) { return; }
        output.write(half4(0.0h), gid);
    }

    kernel void dustFluidClearFloat(
        texture2d<float, access::write> output [[ texture(0) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (gid.x >= output.get_width() || gid.y >= output.get_height()) { return; }
        output.write(float4(0.0f), gid);
    }

    kernel void dustFluidSplat(
        texture2d<half, access::read> velocityIn [[ texture(0) ]],
        texture2d<half, access::write> velocityOut [[ texture(1) ]],
        const device DustFluidSplat *splats [[ buffer(0) ]],
        const device uint &splatCount [[ buffer(1) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(velocityOut, gid)) { return; }
        float2 position = float2(gid) + 0.5f;
        float2 velocity = float2(velocityIn.read(gid).xy);
        for (uint i = 0; i < splatCount; i++) {
            DustFluidSplat splat = splats[i];
            float2 delta = position - splat.position;
            velocity += splat.force * exp(-dot(delta, delta) / max(0.0001f, splat.radius * splat.radius));
        }
        velocityOut.write(half4(half2(velocity), 0.0h, 0.0h), gid);
    }

    kernel void dustFluidCurl(
        texture2d<half, access::read> velocity [[ texture(0) ]],
        texture2d<half, access::write> curlOut [[ texture(1) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(curlOut, gid)) { return; }
        int2 pos = int2(gid);
        float left = float(dustFluidRead(velocity, pos + int2(-1, 0)).y);
        float right = float(dustFluidRead(velocity, pos + int2(1, 0)).y);
        float bottom = float(dustFluidRead(velocity, pos + int2(0, -1)).x);
        float top = float(dustFluidRead(velocity, pos + int2(0, 1)).x);
        float curl = 0.5f * ((right - left) - (top - bottom));
        curlOut.write(half4(half(curl), 0.0h, 0.0h, 0.0h), gid);
    }

    kernel void dustFluidDivergence(
        texture2d<half, access::read> velocity [[ texture(0) ]],
        texture2d<half, access::write> divergenceOut [[ texture(1) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(divergenceOut, gid)) { return; }
        int2 pos = int2(gid);
        int2 maxPos = int2(velocity.get_width(), velocity.get_height()) - 1;
        float2 center = float2(velocity.read(gid).xy);
        float left = pos.x > 0 ? float(dustFluidRead(velocity, pos + int2(-1, 0)).x) : -center.x;
        float right = pos.x < maxPos.x ? float(dustFluidRead(velocity, pos + int2(1, 0)).x) : -center.x;
        float bottom = pos.y > 0 ? float(dustFluidRead(velocity, pos + int2(0, -1)).y) : -center.y;
        float top = pos.y < maxPos.y ? float(dustFluidRead(velocity, pos + int2(0, 1)).y) : -center.y;
        float div = 0.5f * ((right - left) + (top - bottom));
        divergenceOut.write(half4(half(div), 0.0h, 0.0h, 0.0h), gid);
    }

    kernel void dustFluidPressure(
        texture2d<half, access::read> pressureIn [[ texture(0) ]],
        texture2d<half, access::read> divergence [[ texture(1) ]],
        texture2d<half, access::write> pressureOut [[ texture(2) ]],
        const device DustFluidParams &params [[ buffer(0) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(pressureOut, gid)) { return; }
        int2 pos = int2(gid);
        float left = float(dustFluidRead(pressureIn, pos + int2(-1, 0)).x);
        float right = float(dustFluidRead(pressureIn, pos + int2(1, 0)).x);
        float bottom = float(dustFluidRead(pressureIn, pos + int2(0, -1)).x);
        float top = float(dustFluidRead(pressureIn, pos + int2(0, 1)).x);
        float p = ((left + right + bottom + top) * params.pressureScale - float(divergence.read(gid).x)) * 0.25f;
        pressureOut.write(half4(half(p), 0.0h, 0.0h, 0.0h), gid);
    }

    kernel void dustFluidGradientSubtract(
        texture2d<half, access::read> pressure [[ texture(0) ]],
        texture2d<half, access::read> velocityIn [[ texture(1) ]],
        texture2d<half, access::write> velocityOut [[ texture(2) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(velocityOut, gid)) { return; }
        int2 pos = int2(gid);
        float left = float(dustFluidRead(pressure, pos + int2(-1, 0)).x);
        float right = float(dustFluidRead(pressure, pos + int2(1, 0)).x);
        float bottom = float(dustFluidRead(pressure, pos + int2(0, -1)).x);
        float top = float(dustFluidRead(pressure, pos + int2(0, 1)).x);
        float2 v = float2(velocityIn.read(gid).xy) - 0.5f * float2(right - left, top - bottom);
        velocityOut.write(half4(half2(v), 0.0h, 0.0h), gid);
    }

    kernel void dustFluidStreamFunction(
        texture2d<float, access::read> streamIn [[ texture(0) ]],
        texture2d<half, access::read> curl [[ texture(1) ]],
        texture2d<float, access::write> streamOut [[ texture(2) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (gid.x >= streamOut.get_width() || gid.y >= streamOut.get_height()) { return; }
        uint2 maxPos = uint2(streamIn.get_width(), streamIn.get_height()) - 1;
        float left = gid.x > 0 ? streamIn.read(gid - uint2(1, 0)).x : 0.0f;
        float right = gid.x < maxPos.x ? streamIn.read(gid + uint2(1, 0)).x : 0.0f;
        float bottom = gid.y > 0 ? streamIn.read(gid - uint2(0, 1)).x : 0.0f;
        float top = gid.y < maxPos.y ? streamIn.read(gid + uint2(0, 1)).x : 0.0f;
        float sf = (left + right + bottom + top + float(curl.read(gid).x)) * 0.25f;
        streamOut.write(float4(sf, 0.0f, 0.0f, 0.0f), gid);
    }

    kernel void dustFluidAdvect(
        texture2d<half, access::sample> velocityIn [[ texture(0) ]],
        texture2d<half, access::write> velocityOut [[ texture(1) ]],
        const device DustFluidParams &params [[ buffer(0) ]],
        uint2 gid [[ thread_position_in_grid ]]
    ) {
        if (dustFluidIsOutsideHalf(velocityOut, gid)) { return; }
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 gridSize = float2(velocityOut.get_width(), velocityOut.get_height());
        float2 pos = float2(gid) + 0.5f;
        float2 vel = float2(velocityIn.read(gid).xy);
        float2 srcPos = pos - vel * params.timeStep;
        float2 advected = float2(velocityIn.sample(linearSampler, srcPos / gridSize).xy);
        advected /= (1.0f + params.velocityDissipation * params.timeStep);
        velocityOut.write(half4(half2(advected), 0.0h, 0.0h), gid);
    }

    // MARK: - Particle Simulation & Instanced Rendering

    struct Rectangle {
        float2 origin;
        float2 size;
    };

    constant static float2 quadVertices[4] = {
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f),
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f)
    };

    struct QuadVertexOut {
        float4 position [[position]];
        float2 uv;
        float2 local;
        float alpha [[flat]];
        float roundness [[flat]];
        float grainRadius [[flat]];
        float glint [[flat]];
        float bloom [[flat]];
    };

    struct Particle {
        packed_float2 offsetFromBasePosition;
        packed_float2 velocity;
        float lifetime;
        float age;
        packed_float2 displacement;
    };

    struct ParticleFluidParams {
        float2 itemOrigin;
        float2 itemSize;
        float cellSize;
        float isEnabled;
    };

    static inline float2 mapLocalToScreenCoordinates(const device Rectangle &rect, const device float2 &size, float2 position) {
        float2 result = float2(
            rect.origin.x + position.x / size.x * rect.size.x,
            rect.origin.y + position.y / size.y * rect.size.y
        );
        result.x = -1.0f + result.x * 2.0f;
        result.y = -1.0f + result.y * 2.0f;
        return result;
    }

    static inline float particleEaseInValueAt(float fraction, float t) {
        constexpr float windowSize = 0.8f;
        float windowStartOffset = -windowSize;
        float windowEndOffset = 1.0f;
        float windowPosition = (1.0f - fraction) * windowStartOffset + fraction * windowEndOffset;
        float windowT = clamp((t - windowPosition) / windowSize, 0.0f, 1.0f);
        return 1.0f - windowT;
    }

    // Wandering organic left-to-right release front with two-octave Perlin noise + per-grain scatter.
    static inline float dustReleasePosition(uint2 size, uint particleX, uint particleY, uint gid) {
        float2 pos = float2(particleX, particleY);
        float shape = clamp(0.5f + 0.6f * (dustNoise(pos / 22.0f) + 0.5f * dustNoise(pos / 9.0f + 31.0f)), 0.0f, 1.0f);
        float scatter = dustRandom(gid, 6u);
        return 0.5f * float(particleX) / max(1.0f, float(size.x)) + 0.2f * shape + 0.3f * scatter;
    }

    static inline float dustStreamFunctionAt(texture2d<float, access::read> streamFunction, int2 pos) {
        int2 maxPos = int2(streamFunction.get_width(), streamFunction.get_height()) - 1;
        if (any(pos < 0) || any(pos > maxPos)) {
            return 0.0f;
        }
        return streamFunction.read(uint2(pos)).x;
    }

    // Divergence-free air velocity in points/sec derived from curl of bilinearly interpolated stream function.
    static inline float2 dustFlowVelocity(texture2d<float, access::read> streamFunction, float cellSize, float2 position) {
        float2 gridPos = position / cellSize - 0.5f;
        float2 cell = floor(gridPos);
        float2 frac = gridPos - cell;
        int2 origin = int2(cell);

        float s00 = dustStreamFunctionAt(streamFunction, origin);
        float s10 = dustStreamFunctionAt(streamFunction, origin + int2(1, 0));
        float s01 = dustStreamFunctionAt(streamFunction, origin + int2(0, 1));
        float s11 = dustStreamFunctionAt(streamFunction, origin + int2(1, 1));

        float dx = mix(s10 - s00, s11 - s01, frac.y);
        float dy = mix(s01 - s00, s11 - s10, frac.x);
        return float2(dy, -dx) * cellSize;
    }

    kernel void dustEffectInitializeParticle(
        device Particle *particles [[ buffer(0) ]],
        const device float &verticalDirection [[ buffer(1) ]],
        const device uint2 &size [[ buffer(2) ]],
        uint gid [[ thread_position_in_grid ]]
    ) {
        if (gid >= size.x * size.y) { return; }

        Particle particle;
        particle.offsetFromBasePosition = packed_float2(0.0f, 0.0f);
        particle.age = 0.0f;
        particle.displacement = packed_float2(0.0f, 0.0f);

        float direction = dustRandom(gid, 11u) * (3.14159265f * 2.0f);
        float speed = 15.0f + dustRandom(gid, 12u) * 20.0f;
        float2 initialVelocity = float2(cos(direction) * speed, sin(direction) * speed);
        initialVelocity.y *= verticalDirection;
        particle.velocity = packed_float2(initialVelocity);

        // Coherent patch lifetimes so air eddies stretch neighboring grains into swirling ribbons.
        float2 basePosition = float2(gid % size.x, gid / size.x);
        float pattern = dustNoise(basePosition / 14.0f) + 0.5f * dustNoise(basePosition / 6.0f + 17.0f);
        particle.lifetime = 2.0f + 1.8f * smoothstep(-0.45f, 0.45f, pattern) + dustRandom(gid, 13u) * 0.3f;

        particles[gid] = particle;
    }

    kernel void dustEffectUpdateParticle(
        device Particle *particles [[ buffer(0) ]],
        const device uint2 &size [[ buffer(1) ]],
        const device float &phase [[ buffer(2) ]],
        const device float &timeStep [[ buffer(3) ]],
        const device float &verticalDirection [[ buffer(4) ]],
        const device ParticleFluidParams &fluid [[ buffer(5) ]],
        texture2d<float, access::read> streamFunction [[ texture(0) ]],
        uint gid [[ thread_position_in_grid ]]
    ) {
        uint count = size.x * size.y;
        if (gid >= count) { return; }

        Particle particle = particles[gid];
        if (particle.lifetime <= 0.0f) {
            return;
        }

        constexpr float easeInDuration = 0.8f;
        float effectFraction = clamp(phase / easeInDuration, 0.0f, 1.0f);

        uint particleX = gid % size.x;
        uint particleY = gid / size.x;

        // Once the sweep finishes (`effectFraction >= 1.0`), every grain has
        // `particleFraction == 1.0` and `looseness == 0.0`, skipping two-octave
        // Perlin noise for ~75% of the animation lifetime.
        float particleFraction = 1.0f;
        float looseness = 0.0f;
        if (effectFraction < 1.0f) {
            float particleXFraction = dustReleasePosition(size, particleX, particleY, gid);
            particleFraction = particleEaseInValueAt(effectFraction, particleXFraction);

            // Grains just ahead of the sweep front shiver and lean into the incoming air before breaking loose.
            constexpr float looseningDistance = 16.0f;
            if (particleFraction > 0.0f) {
                looseness = 1.0f - smoothstep(0.0f, 0.3f, particleFraction);
            } else {
                float releaseStart = 1.8f * effectFraction;
                float distanceAhead = (particleXFraction - releaseStart) * float(size.x);
                float ratio = max(0.0f, 1.0f - distanceAhead / looseningDistance);
                looseness = ratio * ratio;
            }
            if (particleFraction <= 0.0f && looseness <= 0.0f) {
                return;
            }
        }

        float2 flowVelocity = float2(0.0f);
        if (fluid.isEnabled != 0.0f) {
            float2 basePosition = (float2(particleX, particleY) + 0.5f) * fluid.itemSize / float2(size);
            float2 position = fluid.itemOrigin + basePosition + float2(particle.offsetFromBasePosition);

            // Midpoint (RK2) integration keeps particles orbiting smoothly in vortices.
            float stepTime = timeStep * particleFraction;
            float2 startVel = dustFlowVelocity(streamFunction, fluid.cellSize, position);
            flowVelocity = dustFlowVelocity(streamFunction, fluid.cellSize, position + startVel * (0.5f * stepTime));
            flowVelocity *= 0.85f + dustRandom(gid, 7u) * 0.3f;
        }

        if (looseness > 0.0f) {
            float2 shiver = float2(
                sin(phase * 69.0f + dustRandom(gid, 1u) * 6.2831853f),
                sin(phase * 83.0f + dustRandom(gid, 2u) * 6.2831853f)
            );
            particle.displacement = packed_float2(looseness * (shiver * 0.4f + flowVelocity * 0.006f));
        } else {
            particle.displacement = packed_float2(0.0f, 0.0f);
        }

        if (particleFraction <= 0.0f) {
            particles[gid] = particle;
            return;
        }

        float2 ownVelocity = float2(particle.velocity);
        ownVelocity += (float2(0.0f, 60.0f * verticalDirection) - ownVelocity * 1.5f) * timeStep * particleFraction;
        particle.velocity = packed_float2(ownVelocity);

        // Decelerate glittering single-pixel grains near the end of their lifetime so they hang in air.
        float hang = mix(1.0f, 0.35f, 1.0f - smoothstep(1.6f, 2.3f, particle.lifetime));
        particle.offsetFromBasePosition += ((ownVelocity + flowVelocity) * timeStep) * particleFraction * hang;
        particle.lifetime = max(0.0f, particle.lifetime - timeStep * particleFraction);
        particle.age += timeStep * particleFraction;
        particles[gid] = particle;
    }

    vertex QuadVertexOut dustEffectVertex(
        const device Rectangle &rect [[ buffer(0) ]],
        const device float2 &size [[ buffer(1) ]],
        const device uint2 &particleResolution [[ buffer(2) ]],
        const device Particle *particles [[ buffer(3) ]],
        unsigned int vid [[ vertex_id ]],
        unsigned int particleId [[ instance_id ]]
    ) {
        QuadVertexOut out;
        Particle particle = particles[particleId];
        if (particle.lifetime <= 0.0f) {
            out.position = float4(-2.0f, -2.0f, 0.0f, 1.0f);
            out.uv = float2(0.0f);
            out.local = float2(0.0f);
            out.alpha = 0.0f;
            out.roundness = 0.0f;
            out.grainRadius = 1.0f;
            out.glint = 0.0f;
            out.bloom = 0.0f;
            return out;
        }

        float2 quadVertex = quadVertices[vid];
        uint particleIndexX = particleId % particleResolution.x;
        uint particleIndexY = particleId / particleResolution.x;

        float2 particleSize = size / float2(particleResolution);
        float2 topLeftPosition = float2(float(particleIndexX) * particleSize.x, float(particleIndexY) * particleSize.y);
        out.uv = (topLeftPosition + quadVertex * particleSize) / size;

        constexpr float onePixel = 1.0f / 3.0f;
        float released = smoothstep(0.0f, 0.25f, particle.age);
        float grainSize = 0.6f + 1.2f * pow(dustRandom(particleId, 3u), 2.2f);
        float dwindleStart = 0.1f + 0.3f * dustRandom(particleId, 9u);
        float dwindleDuration = 0.5f + 0.8f * dustRandom(particleId, 10u);
        float dwindleProgress = clamp((particle.age - dwindleStart) / dwindleDuration, 0.0f, 1.0f);
        float dwindled = 1.0f - (1.0f - dwindleProgress) * (1.0f - dwindleProgress);
        float goingOut = smoothstep(0.0f, 0.3f, particle.lifetime);

        float grainPoints = mix(grainSize * 1.13f, onePixel, dwindled);
        float scale = mix(1.0f, grainPoints / max(0.001f, particleSize.x), released);

        // Firework-crackle glint: once down to 1px, each grain twinkles independently out of phase.
        float intensity = 0.12f + 0.88f * pow(dustRandom(particleId, 7u), 4.0f);
        float twinkle = particle.age * 12.0f + dustRandom(particleId, 8u);
        float flash = dustRandom(particleId, 1000u + uint(twinkle));
        float peak = flash > 0.45f ? 0.6f + 0.4f * flash : 0.15f;
        float rise = sin(fract(twinkle) * M_PI_F);
        float flicker = mix(0.15f, peak, rise * rise);
        float glint = released * smoothstep(0.85f, 1.0f, dwindled) * intensity * flicker * goingOut;

        // Brilliant flashes expand into a soft ~4pt bloom halo around the bare pixel.
        float bloom = glint * smoothstep(0.45f, 0.85f, glint);
        float quadScale = max(scale, 4.0f * bloom / max(0.001f, particleSize.x));

        float2 center = topLeftPosition + 0.5f * particleSize + float2(particle.offsetFromBasePosition) + float2(particle.displacement);
        float2 position = center + (quadVertex - 0.5f) * particleSize * quadScale;

        out.position = float4(mapLocalToScreenCoordinates(rect, size, position), 0.0f, 1.0f);
        out.alpha = goingOut;
        out.local = quadVertex * 2.0f - 1.0f;
        out.roundness = released * smoothstep(0.5f, 1.0f, grainPoints);
        out.grainRadius = scale / max(0.0001f, quadScale);
        out.glint = glint;
        out.bloom = bloom;

        if (out.alpha <= 0.0f) {
            out.position = float4(-2.0f, -2.0f, 0.0f, 1.0f);
        }
        return out;
    }

    fragment half4 dustEffectFragment(
        QuadVertexOut in [[stage_in]],
        texture2d<half, access::sample> inTexture [[ texture(0) ]]
    ) {
        constexpr sampler texSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        half4 grainColor = inTexture.sample(texSampler, float2(in.uv.x, 1.0f - in.uv.y));

        float mask = 1.0f;
        if (in.roundness > 0.0f || in.grainRadius < 1.0f) {
            float squareDistance = max(abs(in.local.x), abs(in.local.y));
            float dist = mix(squareDistance, length(in.local), in.roundness);
            mask = saturate((in.grainRadius - dist) / max(fwidth(dist), 0.0001f) + 0.5f);
        }

        half4 color = grainColor * half(in.alpha * mask);

        if (in.glint > 0.0f) {
            half3 tint = mix(grainColor.rgb / max(grainColor.a, 0.001h), half3(1.0h, 0.98h, 0.94h), 0.8h);
            color.rgb = mix(color.rgb, tint * color.a, half(min(1.0f, in.glint * 2.0f)));

            if (in.bloom > 0.0f) {
                half glow = half(exp(-dot(in.local, in.local) * 6.0f) * 0.75f * in.bloom * (1.0f - in.grainRadius));
                color += half4(glow * tint, glow * 0.7h) * (1.0h - color.a);
            }
        }
        return color;
    }
    """#
}
