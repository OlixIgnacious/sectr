import Foundation
import Metal
import simd

/// Renders Sectr's dot orb live on the GPU.
///
/// The orb is a sphere of dots on a globe grid. Each frame a compute pass rebuilds the dot positions:
/// the grid turns slowly, a smooth 3D noise pushes the dots sideways so the sheet folds through the
/// middle, anything pushed past the sphere lies on it (the outline stays round), a gentle twist
/// breathes, and the band of the shell that is side-on to the camera is pulled back to the wall.
/// The noise is sampled at an offset that travels round a closed circle, so the motion loops
/// seamlessly every 15 s. A small crumpled sheet of dots sits in the middle as the core.
///
/// Drawn on top: a ring of dots that shows a level (how full the disk is).
///
/// The look was designed in Blender (geometry nodes) and ported here; shaders are compiled from
/// source at runtime, so no Metal toolchain is needed to build the app.
final class DotOrbRenderer {
    /// Multiplies the fold strength: below 1 calms the orb, above 1 agitates it.
    var foldScale: Float = 1

    private let queue: MTLCommandQueue
    private let deformPipeline: MTLComputePipelineState
    private let dotPipeline: MTLRenderPipelineState
    private let fillPipeline: MTLRenderPipelineState
    private let ringPipeline: MTLRenderPipelineState
    private let device: MTLDevice
    private var positions: MTLBuffer?
    private var parts: [Part] = []
    private var builtSegments: Int?

    private struct Part {
        var params: OrbPart
        let fillIndices: MTLBuffer
        let fillIndexCount: Int
    }

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let deform = library.makeFunction(name: "orbDeform").flatMap({ try? device.makeComputePipelineState(function: $0) })
        else { return nil }
        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            guard let attachment = d.colorAttachments[0] else { return nil }
            attachment.pixelFormat = pixelFormat
            attachment.isBlendingEnabled = true                       // premultiplied alpha
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let dots = pipeline("orbDotVertex", "orbDotFragment"),
              let fill = pipeline("orbFillVertex", "orbFillFragment"),
              let ring = pipeline("orbRingVertex", "orbRingFragment")
        else { return nil }

        self.queue = queue
        self.deformPipeline = deform
        self.dotPipeline = dots
        self.fillPipeline = fill
        self.ringPipeline = ring
        self.device = device
    }

    /// Builds the shell and core grids (only when the size changes). Dot density follows the orb's size in points,
    /// so dots sit about 3 pt apart on any display; a small orb with a dense grid turns into a solid blob.
    private func prepare(orbDiameterPoints: Float) {
        let segments = min(400, max(48, Int((Float.pi * orbDiameterPoints / 3.6 / 16).rounded()) * 16))   // ~3.6 pt apart
        guard segments != builtSegments else { return }
        let rings = max(16, Int(Float(segments) / 3.1))
        let coreSegments = max(20, segments / 4 / 4 * 4), coreRings = max(10, rings / 3)
        // The look designed in Blender.
        let shell = OrbPart(segments: UInt32(segments), rings: UInt32(rings), base: 0, followsBeats: 1,
                            radius: 1.0, amplitude: 1.6, noiseScale: 0.5, drift: 0.9, twist: 0.6, flatten: 1.0,
                            wallPull: 0.85, spinRate: 1.0, spinAxis: SIMD4(simd_normalize(SIMD3<Float>(0.35, 1.0, 0.2)), 0),
                            dotRadius: 0.0048, fillStrength: 0.10, fillBase: 0.02)
        var core = OrbPart(segments: UInt32(coreSegments), rings: UInt32(coreRings), base: 0, followsBeats: 0,
                           radius: 0.24, amplitude: 0.3, noiseScale: 1.0, drift: 1.26, twist: 1.5, flatten: 0.38,
                           wallPull: 0, spinRate: -2.0, spinAxis: SIMD4(simd_normalize(SIMD3<Float>(0.8, 0.3, 1.0)), 0),
                           dotRadius: 0.0032, fillStrength: 0.18, fillBase: 0.12)
        core.base = UInt32(shell.dotCount)

        var built: [Part] = []
        for part in [shell, core] {
            let rows = Int(part.rings) - 1, columns = Int(part.segments)
            var indices: [UInt32] = []
            indices.reserveCapacity((rows - 1) * columns * 6)
            for r in 0..<(rows - 1) {
                for c in 0..<columns {
                    let a = UInt32(r * columns + c), b = UInt32(r * columns + (c + 1) % columns)
                    let d = a + UInt32(columns), e = b + UInt32(columns)
                    indices += [a, d, b, b, d, e]
                }
            }
            guard let buffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt32>.stride) else { return }
            built.append(Part(params: part, fillIndices: buffer, fillIndexCount: indices.count))
        }
        guard let buffer = device.makeBuffer(length: (shell.dotCount + core.dotCount) * MemoryLayout<SIMD4<Float>>.stride,
                                             options: .storageModePrivate) else { return }
        positions = buffer
        parts = built
        builtSegments = segments
    }

    func makeCommandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// Encodes one frame. `time` is seconds into the 15 s loop; `level` (0...1) draws the ring, `nil` hides it.
    func encode(into commandBuffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, drawableSize: CGSize,
                time: Double, level: Float?, ringPulse: Float = 1, dark: Bool = false, pointScale: Float = 2) {
        let width = Float(max(drawableSize.width, 1)), height = Float(max(drawableSize.height, 1))
        // the sphere is about 0.774 of the view's height across (unit sphere, 85 mm lens, 6.1 away)
        prepare(orbDiameterPoints: height * 0.774 / max(pointScale, 1))
        guard let positions else { return }
        let frame = Float(time * 30 + 1)
        // Camera as in the Blender scene: at (0, -6.1, 0) looking along +Y with Z up, 85 mm lens, 36 mm sensor.
        let fovY: Float = 2 * atan(18 / 85)
        let focal = 1 / tan(fovY / 2)
        let near: Float = 0.1, far: Float = 30
        let view = simd_float4x4(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, -6.1), SIMD4(0, 0, 0, 1)])
        let projection = simd_float4x4(rows: [SIMD4(focal * height / width, 0, 0, 0), SIMD4(0, focal, 0, 0),
                                              SIMD4(0, 0, far / (near - far), far * near / (near - far)), SIMD4(0, 0, -1, 0)])
        var frameParams = OrbFrame(viewProjection: projection * view, camera: SIMD4(0, -6.1, 0, 1),
                                   theta: frame * 2 * .pi / 450, beat: OrbBeats.foldStrength(at: Float(time)) * foldScale,
                                   pixelsPerUnit: height / 2 * focal, dark: dark ? 1 : 0)

        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return }
        compute.setComputePipelineState(deformPipeline)
        compute.setBuffer(positions, offset: 0, index: 0)
        compute.setBytes(&frameParams, length: MemoryLayout<OrbFrame>.stride, index: 1)
        for part in parts {
            var params = part.params
            compute.setBytes(&params, length: MemoryLayout<OrbPart>.stride, index: 2)
            compute.dispatchThreads(MTLSize(width: params.dotCount, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        }
        compute.endEncoding()

        guard let render = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        render.setVertexBuffer(positions, offset: 0, index: 0)
        render.setVertexBytes(&frameParams, length: MemoryLayout<OrbFrame>.stride, index: 1)
        for part in parts {                                   // per part: glassy fill, cyan glow, then the dots
            var params = part.params
            // dots 1 pt across on screen (0.75 pt in the core): size = 2 · dotRadius · pixelsPerUnit / 6.1
            params.dotRadius = (params.followsBeats != 0 ? 1.0 : 0.75) * pointScale * 6.1 / (2 * frameParams.pixelsPerUnit)
            render.setVertexBytes(&params, length: MemoryLayout<OrbPart>.stride, index: 2)
            render.setRenderPipelineState(fillPipeline)
            render.drawIndexedPrimitives(type: .triangle, indexCount: part.fillIndexCount, indexType: .uint32,
                                         indexBuffer: part.fillIndices, indexBufferOffset: 0)
            render.setRenderPipelineState(dotPipeline)
            for var mode: UInt32 in [1, 0] {
                render.setVertexBytes(&mode, length: MemoryLayout<UInt32>.stride, index: 3)
                render.drawPrimitives(type: .point, vertexStart: 0, vertexCount: params.dotCount)
            }
        }
        if let level {
            var ring = OrbRing(level: min(max(level, 0), 1), time: Float(time), size: SIMD2(width, height), pulse: ringPulse, pad: 0)
            render.setRenderPipelineState(ringPipeline)
            render.setFragmentBytes(&ring, length: MemoryLayout<OrbRing>.stride, index: 0)
            render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        render.endEncoding()
    }
}

// MARK: - Shared layouts (must match the structs in the shader source)

struct OrbFrame {
    var viewProjection: simd_float4x4
    var camera: SIMD4<Float>
    var theta: Float
    var beat: Float
    var pixelsPerUnit: Float
    var dark: Float
}

struct OrbPart {
    var segments: UInt32
    var rings: UInt32
    var base: UInt32
    var followsBeats: UInt32
    var radius: Float
    var amplitude: Float
    var noiseScale: Float
    var drift: Float
    var twist: Float
    var flatten: Float
    var wallPull: Float
    var spinRate: Float
    var spinAxis: SIMD4<Float>
    var dotRadius: Float
    var fillStrength: Float
    var fillBase: Float
    var pad: Float = 0

    var dotCount: Int { Int(segments * (rings - 1)) }
}

struct OrbRing {
    var level: Float
    var time: Float
    var size: SIMD2<Float>
    var pulse: Float
    var pad: Float
}

/// How strongly the shell folds over the 15 s loop: open around 4.5 s and 9 s, calm and closed at 7–8.5 s.
enum OrbBeats {
    static let keys: [(time: Float, value: Float)] = [
        (0.0, 1.4), (2.0, 1.6), (3.5, 1.2), (4.5, 2.0), (5.5, 1.5), (6.5, 0.8), (7.2, 0.35), (8.5, 0.35),
        (9.0, 1.9), (10.5, 1.6), (12.0, 1.5), (13.5, 1.7),
    ]
    static let period: Float = 15

    /// Smooth, periodic interpolation through the keys.
    static func foldStrength(at time: Float) -> Float {
        let n = keys.count
        var t = time.truncatingRemainder(dividingBy: period)
        if t < 0 { t += period }
        var i = 0
        while i < n - 1 && keys[i + 1].time <= t { i += 1 }
        func key(_ k: Int) -> (time: Float, value: Float) {
            let m = ((k % n) + n) % n
            return (keys[m].time + Float((k - m) / n) * period, keys[m].value)
        }
        let p0 = key(i - 1), p1 = key(i), p2 = key(i + 1), p3 = key(i + 2)
        let h = p2.time - p1.time, f = (t - p1.time) / h
        let m1 = (p2.value - p0.value) / (p2.time - p0.time) * h
        let m2 = (p3.value - p1.value) / (p3.time - p1.time) * h
        let f2 = f * f, f3 = f2 * f
        return (2 * f3 - 3 * f2 + 1) * p1.value + (f3 - 2 * f2 + f) * m1 + (-2 * f3 + 3 * f2) * p2.value + (f3 - f2) * m2
    }
}

// MARK: - Shaders

extension DotOrbRenderer {
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct OrbFrame { float4x4 viewProjection; float4 camera; float theta; float beat; float pixelsPerUnit; float dark; };
    struct OrbPart { uint segments; uint rings; uint base; uint followsBeats;
                     float radius; float amplitude; float noiseScale; float drift;
                     float twist; float flatten; float wallPull; float spinRate;
                     float4 spinAxis; float dotRadius; float fillStrength; float fillBase; float pad; };
    struct OrbRing { float level; float time; float2 size; float pulse; float pad; };

    float3 rotateAbout(float3 v, float3 k, float a) { float c = cos(a), s = sin(a); return v * c + cross(k, v) * s + k * dot(k, v) * (1.0 - c); }

    float3 gradient(int3 p) {
        uint3 q = uint3(p) * uint3(1597334673u, 3812015801u, 2798796415u);
        uint h = (q.x ^ q.y ^ q.z) * 1597334673u;
        uint3 r = uint3(h, h * 3812015801u, h * 2798796415u);
        return normalize(float3(r & 0xffffu) / 32767.5 - 1.0);
    }
    float perlin(float3 p) {
        int3 i = int3(floor(p)); float3 f = fract(p);
        float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = dot(gradient(i + int3(0,0,0)), f - float3(0,0,0)), b = dot(gradient(i + int3(1,0,0)), f - float3(1,0,0));
        float c = dot(gradient(i + int3(0,1,0)), f - float3(0,1,0)), d = dot(gradient(i + int3(1,1,0)), f - float3(1,1,0));
        float e = dot(gradient(i + int3(0,0,1)), f - float3(0,0,1)), g = dot(gradient(i + int3(1,0,1)), f - float3(1,0,1));
        float h = dot(gradient(i + int3(0,1,1)), f - float3(0,1,1)), k = dot(gradient(i + int3(1,1,1)), f - float3(1,1,1));
        return mix(mix(mix(a, b, u.x), mix(c, d, u.x), u.y), mix(mix(e, g, u.x), mix(h, k, u.x), u.y), u.z);
    }
    // three decorrelated noise channels around 0.5, like Blender's Noise Texture colour output
    float3 noiseColor(float3 p) { return 0.5 + 0.75 * float3(perlin(p), perlin(p + float3(17.31, -41.7, 9.13)), perlin(p + float3(-29.1, 5.37, 61.7))); }

    kernel void orbDeform(device float3* out [[buffer(0)]], constant OrbFrame& F [[buffer(1)]], constant OrbPart& P [[buffer(2)]],
                          uint id [[thread_position_in_grid]]) {
        uint count = P.segments * (P.rings - 1); if (id >= count) return;
        uint ring = id / P.segments + 1, segment = id % P.segments;
        float th = M_PI_F * float(ring) / float(P.rings), ph = 2.0 * M_PI_F * float(segment) / float(P.segments);
        float3 sphere = float3(sin(th) * cos(ph), sin(th) * sin(ph), cos(th)) * float3(1.0, 1.0, P.flatten);
        float3 p = rotateAbout(sphere, normalize(P.spinAxis.xyz), F.theta * P.spinRate);
        float3 offset = float3(P.drift * cos(F.theta), P.drift * sin(F.theta), 0.0);
        float3 push = noiseColor((p + offset) * P.noiseScale) - 0.5;
        float amplitude = P.amplitude * (P.followsBeats != 0 ? F.beat / 1.6 : 1.0);
        float3 q = p + push * 2.0 * amplitude;
        q /= max(length(q), 1.0);
        q = rotateAbout(q, float3(0, 0, 1), q.z * sin(F.theta) * P.twist);
        if (P.followsBeats != 0) {
            float lq = max(length(q), 1e-5); float3 onWall = q / lq;
            float t = clamp((abs(onWall.y) - 0.75) / (0.3 - 0.75), 0.0, 1.0);
            q = mix(q, onWall, t * t * (3.0 - 2.0 * t) * P.wallPull);
        }
        out[P.base + id] = q * P.radius;
    }

    float3 surfaceNormal(device const float3* X, constant OrbPart& P, uint vid) {
        uint rows = P.rings - 1, ring = vid / P.segments, segment = vid % P.segments;
        uint left = (segment + P.segments - 1) % P.segments, right = (segment + 1) % P.segments;
        uint up = ring > 0 ? ring - 1 : ring, down = ring + 1 < rows ? ring + 1 : ring;
        float3 du = X[P.base + ring * P.segments + right] - X[P.base + ring * P.segments + left];
        float3 dv = X[P.base + down * P.segments + segment] - X[P.base + up * P.segments + segment];
        float3 n = cross(du, dv); float l = length(n);
        if (l > 1e-9) return n / l;
        float3 p = X[P.base + vid]; float lp = length(p);
        return lp > 1e-6 ? p / lp : float3(0, -1, 0);
    }
    float3 linearFromSRGB(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    float3 dotColor(float graze, float dark) {
        if (dark > 0.5) {          // on a dark window: dim blue face-on, brightening to cyan and near white at the edges
            float3 d0 = linearFromSRGB(float3(0x3E, 0x5C, 0x93) / 255.0), d1 = linearFromSRGB(float3(0x5E, 0x8F, 0xE0) / 255.0);
            float3 d2 = linearFromSRGB(float3(0x4F, 0xB4, 0xEE) / 255.0), d3 = linearFromSRGB(float3(0x9F, 0xD6, 0xF5) / 255.0);
            if (graze < 0.6) return mix(d0, d1, graze / 0.6);
            if (graze < 0.82) return mix(d1, d2, (graze - 0.6) / 0.22);
            return mix(d2, d3, (graze - 0.82) / 0.18);
        }
        float3 c0 = linearFromSRGB(float3(0x86, 0xA9, 0xE6) / 255.0), c1 = linearFromSRGB(float3(0x24, 0x59, 0xA8) / 255.0);
        float3 c2 = linearFromSRGB(float3(0x3F, 0xB6, 0xFF) / 255.0), c3 = linearFromSRGB(float3(0xE4, 0xF6, 0xFF) / 255.0);
        if (graze < 0.6) return mix(c0, c1, graze / 0.6);
        if (graze < 0.82) return mix(c1, c2, (graze - 0.6) / 0.22);
        return mix(c2, c3, (graze - 0.82) / 0.18);
    }

    // mode 0: dots (deep blue face-on, cyan and pale where the sheet turns edge-on); mode 1: soft cyan halo at the edges
    struct DotOut { float4 position [[position]]; float size [[point_size]]; float4 color; float pixels; };
    vertex DotOut orbDotVertex(uint vid [[vertex_id]], device const float3* X [[buffer(0)]], constant OrbFrame& F [[buffer(1)]],
                               constant OrbPart& P [[buffer(2)]], constant uint& mode [[buffer(3)]]) {
        float3 p = X[P.base + vid];
        float3 toCamera = F.camera.xyz - p;
        float facing = saturate(abs(dot(surfaceNormal(X, P, vid), normalize(toCamera)))), graze = 1.0 - facing;
        DotOut o; o.position = F.viewProjection * float4(p, 1.0);
        // near the grid's poles the rows crowd into rings: thin them out
        float poleRing = float(vid / P.segments + 1) / float(P.rings);
        float pole = smoothstep(0.05, 0.65, sin(M_PI_F * poleRing));
        float size = 2.0 * P.dotRadius * (mode == 0 ? mix(0.55, 1.0, pole) : 3.0) * F.pixelsPerUnit / length(toCamera);
        float alpha;
        // the far side of the shell recedes, so the front layer reads first
        float front = saturate(0.5 + 0.5 * dot(normalize(p + 1e-5), normalize(F.camera.xyz)));
        if (mode == 0) { o.color = float4(dotColor(graze, F.dark), 1.0); alpha = mix(0.16, 1.0, pow(graze, 0.8)) * mix(0.2, 1.0, pole) * mix(0.4, 1.0, front) * mix(1.0, 0.65, smoothstep(0.9, 1.0, graze)); }
        else { o.color = float4(linearFromSRGB(float3(0x7F, 0xD3, 0xFF) / 255.0), 1.0); alpha = clamp((0.22 - facing) / 0.22, 0.0, 1.0) * (F.dark > 0.5 ? 0.03 : 0.045); }
        if (size < 1.5) { alpha *= size / 1.5; size = 1.5; }       // sub-pixel dots: keep their coverage, not their size
        o.size = size + 1.0; o.pixels = size + 1.0; o.color.a = alpha;
        return o;
    }
    fragment float4 orbDotFragment(DotOut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * in.pixels, radius = 0.5 * (in.pixels - 1.0);
        float a = clamp(radius + 0.5 - d, 0.0, 1.0) * in.color.a;
        return float4(in.color.rgb * a, a);
    }

    struct FillOut { float4 position [[position]]; float alpha; float dark; };
    vertex FillOut orbFillVertex(uint vid [[vertex_id]], device const float3* X [[buffer(0)]], constant OrbFrame& F [[buffer(1)]],
                                 constant OrbPart& P [[buffer(2)]]) {
        float3 p = X[P.base + vid];
        float edge = saturate(1.0 - abs(dot(surfaceNormal(X, P, vid), normalize(F.camera.xyz - p))));
        FillOut o; o.position = F.viewProjection * float4(p, 1.0);
        // on a dark window a light fill turns the shell into a milky disc: keep it faint and dark blue there
        o.alpha = (pow(edge, 0.6) * P.fillStrength + P.fillBase) * (F.dark > 0.5 ? 0.25 : 1.0);
        o.dark = F.dark;
        return o;
    }
    fragment float4 orbFillFragment(FillOut in [[stage_in]]) {
        float3 color = in.dark > 0.5 ? linearFromSRGB(float3(0x2F, 0x4E, 0x86) / 255.0) : linearFromSRGB(float3(0xCF, 0xE2, 0xFF) / 255.0);
        return float4(color * in.alpha, in.alpha);
    }

    // the level ring: dots up to the level (deep blue to cyan), faint dots after it, a softly pulsing tip
    struct RingOut { float4 position [[position]]; };
    vertex RingOut orbRingVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        RingOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
    }
    fragment float4 orbRingFragment(RingOut in [[stage_in]], constant OrbRing& R [[buffer(0)]]) {
        const float TAU = 6.2831853, radius = 0.94, count = 132.0;
        float half_ = 0.5 * min(R.size.x, R.size.y);
        float2 p = (in.position.xy - 0.5 * R.size) / half_; p.y = -p.y;
        float angle = atan2(p.x, p.y); if (angle < 0.0) angle += TAU;
        float index = floor(angle / TAU * count + 0.5);
        float a = index / count * TAU, along = index / count;
        bool filled = along < R.level;
        float pixel = 1.0 / half_, dotR = filled ? 0.0105 : 0.0075;
        float alpha = smoothstep(dotR + pixel, dotR - pixel, length(p - radius * float2(sin(a), cos(a))));
        float3 deep = linearFromSRGB(float3(0x24, 0x59, 0xA8) / 255.0), cyan = linearFromSRGB(float3(0x3F, 0xB6, 0xFF) / 255.0);
        float3 idle = linearFromSRGB(float3(0xC7, 0xD1, 0xE6) / 255.0);
        float3 color = filled ? mix(deep, cyan, saturate(along / max(R.level, 0.01))) : idle;
        alpha *= filled ? 1.0 : 0.7;
        float2 tip = radius * float2(sin(R.level * TAU), cos(R.level * TAU));
        float tipDistance = length(p - tip);
        float glow = exp(-tipDistance * tipDistance / 0.0016) * (0.45 + 0.2 * sin(R.time * 2.4 * R.pulse));
        color = mix(color, cyan, saturate(glow));
        alpha = max(alpha, glow * 0.6);
        return float4(color * alpha, alpha);
    }
    """
}
