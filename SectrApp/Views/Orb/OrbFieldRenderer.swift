import Foundation
import Metal
import simd

/// One orb to draw: where it is on screen (pixels, top-left origin), how big, and how it looks this frame.
struct OrbFieldInstance {
    var center: SIMD2<Float>
    var radius: Float
    var alpha: Float = 1
    /// 0...1: the dots pulled together toward one point (budding out, or being absorbed).
    var gather: Float = 0
    var phase: Float = 0
    var spin: Float = 0
    var foldScale: Float = 0.7
    var seed: SIMD3<Float> = .zero
    var tint: SIMD3<Float>? = nil
    var tintAmount: Float = 0
    /// Sectors (parent only): cumulative ends in 0...1 and a linear colour for each.
    var sectorEnds: [Float] = []
    var sectorColors: [SIMD3<Float>] = []
    var hotSector: Int = -1
}

/// Draws many dot orbs at once: the folder being explored (with its children as coloured sectors) and its
/// children around it. Each orb is the same folding dot sphere as `DotOrbRenderer`, deformed in the vertex
/// shader at its own position, size and tint, so dozens of orbs cost one pass.
final class OrbFieldRenderer {

    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let device: MTLDevice
    private var grids: [Int: (buffer: MTLBuffer, rings: Int, segments: Int, count: Int)] = [:]   // keyed by segments

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil)
        else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "fieldDotVertex")
        d.fragmentFunction = library.makeFunction(name: "fieldDotFragment")
        guard let attachment = d.colorAttachments[0] else { return nil }
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true                           // premultiplied alpha
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: d) else { return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.device = device
    }

    /// A dot grid for an orb this many points across: dots about 3 pt apart at its equator on any display
    /// (6 px on Retina, 3 px at 1×), rounded to steps of 32 segments so a growing orb reuses grids.
    private func grid(forDiameter diameter: Float) -> (buffer: MTLBuffer, rings: Int, segments: Int, count: Int)? {
        let wanted = Int((Float.pi * diameter / 3 / 32).rounded()) * 32
        let segments = min(640, max(64, wanted)), rings = max(22, segments / 3)
        if let cached = grids[segments] { return cached }
        var points: [SIMD2<Float>] = []
        points.reserveCapacity((rings - 1) * segments)
        for r in 1..<rings { for s in 0..<segments { points.append(SIMD2(Float(r), Float(s))) } }
        guard let buffer = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<SIMD2<Float>>.stride) else { return nil }
        let entry = (buffer, rings, segments, points.count)
        grids[segments] = entry
        return entry
    }

    func makeCommandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// `orbs` are drawn in order (back to front); `scale` converts points to drawable pixels;
    /// `dark` picks the palette for a dark window.
    func encode(into commandBuffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, drawableSize: CGSize,
                scale: Float, time: Double, dark: Bool, orbs: [OrbFieldInstance]) {
        guard let render = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        render.setRenderPipelineState(pipeline)
        var view = SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))
        render.setVertexBytes(&view, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        for orb in orbs where orb.alpha > 0.01 && orb.radius > 0.5 {
            guard let grid = grid(forDiameter: orb.radius * 2) else { continue }       // sized in points, not pixels
            let t = (time * 0.75 + Double(orb.phase)).truncatingRemainder(dividingBy: 15)
            var u = FieldOrbUniforms()
            u.center = orb.center * scale
            u.radius = orb.radius * scale
            u.rings = Float(grid.rings)
            u.segments = Float(grid.segments)
            u.theta = Float(t / 15 * 2 * .pi)
            u.beat = OrbBeats.foldStrength(at: Float(t)) * orb.foldScale
            u.spin = orb.spin
            u.alpha = orb.alpha
            u.gather = orb.gather
            // dots stay a fixed size on screen (about the artifact's: ~2.3 px across, 2.0 on small orbs)
            u.dotRadius = 0.5 / max(orb.radius, 1)          // dots 1 pt across: 2 px on Retina, a faint pixel at 1×
            u.seed = SIMD4(orb.seed, 0)
            u.tint = SIMD4(orb.tint ?? .zero, orb.tint == nil ? 0 : orb.tintAmount)
            u.sectorCount = Int32(min(orb.sectorEnds.count, 10))
            u.hotSector = Int32(orb.hotSector)
            u.dark = dark ? 1 : 0
            withUnsafeMutableBytes(of: &u.sectorEnds) { raw in
                let ends = raw.bindMemory(to: Float.self)
                for i in 0..<min(orb.sectorEnds.count, 12) { ends[i] = orb.sectorEnds[i] }
            }
            withUnsafeMutableBytes(of: &u.sectorColors) { raw in
                let colors = raw.bindMemory(to: SIMD4<Float>.self)
                for i in 0..<min(orb.sectorColors.count, 10) { colors[i] = SIMD4(orb.sectorColors[i], 1) }
            }
            render.setVertexBuffer(grid.buffer, offset: 0, index: 0)
            for glow: Float in [1, 0] {                               // soft cyan halo, then the dots
                u.glow = glow
                render.setVertexBytes(&u, length: MemoryLayout<FieldOrbUniforms>.stride, index: 1)
                render.drawPrimitives(type: .point, vertexStart: 0, vertexCount: grid.count)
            }
        }
        render.endEncoding()
    }

    /// Must match `FieldOrb` in the shader.
    private struct FieldOrbUniforms {
        var center: SIMD2<Float> = .zero
        var radius: Float = 0
        var rings: Float = 0
        var segments: Float = 0
        var theta: Float = 0
        var beat: Float = 0
        var spin: Float = 0
        var alpha: Float = 1
        var gather: Float = 0
        var dotRadius: Float = 0.005
        var glow: Float = 0
        var sectorCount: Int32 = 0
        var hotSector: Int32 = -1
        var dark: Float = 0
        var pad1: Float = 0
        var seed: SIMD4<Float> = .zero
        var tint: SIMD4<Float> = .zero                                // rgb, amount
        var sectorEnds: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        var sectorColors: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                           SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) =
            (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct FieldOrb {
        float2 center; float radius; float rings; float segments; float theta; float beat; float spin;
        float alpha; float gather; float dotRadius; float glow; int sectorCount; int hotSector; float dark; float pad1;
        float4 seed; float4 tint; float4 sectorEnds[3]; float4 sectorColors[10];
    };

    float3 rotateAbout(float3 v, float3 k, float a) { float c = cos(a), s = sin(a); return v * c + cross(k, v) * s + k * dot(k, v) * (1.0 - c); }
    float3 gradient(int3 p) {
        uint3 q = uint3(p) * uint3(1597334673u, 3812015801u, 2798796415u);
        uint h = (q.x ^ q.y ^ q.z) * 1597334673u;
        uint3 r = uint3(h, h * 3812015801u, h * 2798796415u);
        return normalize(float3(r & 0xffffu) / 32767.5 - 1.0);
    }
    float perlin(float3 p) {
        int3 i = int3(floor(p)); float3 f = fract(p); float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = dot(gradient(i), f), b = dot(gradient(i + int3(1,0,0)), f - float3(1,0,0));
        float c = dot(gradient(i + int3(0,1,0)), f - float3(0,1,0)), d = dot(gradient(i + int3(1,1,0)), f - float3(1,1,0));
        float e = dot(gradient(i + int3(0,0,1)), f - float3(0,0,1)), g = dot(gradient(i + int3(1,0,1)), f - float3(1,0,1));
        float h = dot(gradient(i + int3(0,1,1)), f - float3(0,1,1)), k = dot(gradient(i + int3(1,1,1)), f - float3(1,1,1));
        return mix(mix(mix(a, b, u.x), mix(c, d, u.x), u.y), mix(mix(e, g, u.x), mix(h, k, u.x), u.y), u.z);
    }
    float3 noiseColor(float3 p) { return 0.5 + 0.75 * float3(perlin(p), perlin(p + float3(17.31, -41.7, 9.13)), perlin(p + float3(-29.1, 5.37, 61.7))); }

    // the dot orb's shape at a grid point: turns like a globe (so sectors sweep past), folds, stays round
    float3 deform(constant FieldOrb& O, float ring, float segment) {
        float th = M_PI_F * ring / O.rings, ph = 2.0 * M_PI_F * segment / O.segments;
        float3 p = rotateAbout(float3(sin(th) * cos(ph), sin(th) * sin(ph), cos(th)), float3(0, 0, 1), O.spin);
        p = rotateAbout(p, float3(1, 0, 0), 0.38);
        float3 offset = float3(0.9 * cos(O.theta), 0.9 * sin(O.theta), 0.0) + O.seed.xyz;
        float3 q = p + (noiseColor((p + offset) * 0.5) - 0.5) * 2.0 * O.beat;
        q /= max(length(q), 1.0);
        q = rotateAbout(q, float3(0, 0, 1), q.z * sin(O.theta) * 0.6);
        float3 onWall = q / max(length(q), 1e-5);
        float t = clamp((abs(onWall.y) - 0.75) / (0.3 - 0.75), 0.0, 1.0);
        q = mix(q, onWall, t * t * (3.0 - 2.0 * t) * 0.85);
        return mix(q, float3(0, -0.95, 0), O.gather);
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
        // On a light window every stop stays well below the background's brightness, so the edges don't vanish.
        float3 c0 = linearFromSRGB(float3(0x5C, 0x82, 0xD6) / 255.0), c1 = linearFromSRGB(float3(0x1D, 0x4A, 0x9C) / 255.0);
        float3 c2 = linearFromSRGB(float3(0x1A, 0x8C, 0xE6) / 255.0), c3 = linearFromSRGB(float3(0x2E, 0xA6, 0xF2) / 255.0);
        if (graze < 0.6) return mix(c0, c1, graze / 0.6);
        if (graze < 0.82) return mix(c1, c2, (graze - 0.6) / 0.22);
        return mix(c2, c3, (graze - 0.82) / 0.18);
    }

    struct DotOut { float4 position [[position]]; float size [[point_size]]; float4 color; float pixels; };
    vertex DotOut fieldDotVertex(uint vid [[vertex_id]], device const float2* grid [[buffer(0)]],
                                 constant FieldOrb& O [[buffer(1)]], constant float2& view [[buffer(2)]]) {
        float ring = grid[vid].x, segment = grid[vid].y;
        float3 q = deform(O, ring, segment);
        float3 du = deform(O, ring, segment + 1.0) - deform(O, ring, segment - 1.0);
        float3 dv = deform(O, min(ring + 1.0, O.rings - 1.0), segment) - deform(O, max(ring - 1.0, 1.0), segment);
        float3 n = cross(du, dv); n = length(n) > 1e-9 ? normalize(n) : normalize(q + 1e-5);
        float facing = saturate(abs(n.y)), graze = 1.0 - facing;
        float persp = 6.1 / (6.1 + q.y);
        float2 px = O.center + float2(q.x, -q.z) * O.radius * persp;
        DotOut o;
        o.position = float4(px.x / view.x * 2.0 - 1.0, 1.0 - px.y / view.y * 2.0, 0.0, 1.0);
        float pole = smoothstep(0.05, 0.65, sin(M_PI_F * ring / O.rings));
        float front = saturate(0.5 - 0.5 * q.y / max(length(q), 1e-4));
        // sectors: bands of longitude on the sheet, one per child, so they fold and turn with the orb
        float along = segment / O.segments; int sector = -1;
        for (int i = 0; i < 10; i++) { if (i < O.sectorCount && sector < 0 && along < O.sectorEnds[i / 4][i % 4]) sector = i; }
        float3 color = dotColor(graze, O.dark);
        float alpha;
        if (O.glow > 0.5) { color = linearFromSRGB(float3(0x7F, 0xD3, 0xFF) / 255.0); alpha = clamp((0.22 - facing) / 0.22, 0.0, 1.0) * (O.dark > 0.5 ? 0.03 : 0.006); }   // a light window gets almost no haze: on pale sky it reads as glare
        else { alpha = mix(O.dark > 0.5 ? 0.16 : 0.55, 1.0, pow(graze, 0.8)) * mix(0.2, 1.0, pole) * mix(0.4, 1.0, front) * (O.dark > 0.5 ? 0.85 : 1.0)
                       * mix(1.0, 0.65, smoothstep(0.9, 1.0, graze)); }   // the outermost edge-on dots, toned down
        if (sector >= 0 && O.glow < 0.5) {
            bool hot = sector == O.hotSector;
            // sectors tint the dots; they don't make them heavier
            color = mix(color, O.sectorColors[sector].rgb, 0.8);
            if (O.hotSector >= 0) alpha *= hot ? 1.6 : 0.55;
        }
        if (O.tint.w > 0.0 && O.glow < 0.5) { color = mix(color, O.tint.rgb, O.tint.w); }
        // On a light window the dots are drawn fuller, so big orbs read as solid shapes instead of a pale mist.
        float size = 2.0 * O.dotRadius * O.radius * persp * (O.glow > 0.5 ? 3.0 : mix(0.55, 1.0, pole)) * (O.dark > 0.5 ? 1.0 : 1.4);
        alpha *= O.alpha;
        if (size < 1.5) { alpha *= size / 1.5; size = 1.5; }
        o.size = size + 1.0; o.pixels = size + 1.0; o.color = float4(color, min(alpha, 1.0));
        return o;
    }
    fragment float4 fieldDotFragment(DotOut in [[stage_in]], float2 pc [[point_coord]]) {
        float d = length(pc - 0.5) * in.pixels, radius = 0.5 * (in.pixels - 1.0);
        float a = clamp(radius + 0.5 - d, 0.0, 1.0) * in.color.a;
        return float4(in.color.rgb * a, a);
    }
    """
}

/// Where the explorer's orbs go: the parent in the middle, its children all the way round it, balanced.
enum OrbLayout {
    struct Slot { var x: Float; var y: Float; var radius: Float }      // offset from the parent's centre

    /// `sizes` are the children's sizes (any unit), biggest first. Fits the ring inside `width` × `height`,
    /// leaving room for a label under or over each child.
    static func place(sizes: [Float], width: Float, height: Float) -> (parentRadius: Float, children: [Slot]) {
        // Roomy on purpose: a generous gap between orbs and around the centre one, and labels that clear them.
        var big = min(width, height) * 0.22
        let gap: Float = 56, labelRoom: Float = 38
        // Area follows share: the centre orb is the whole folder, so a child holding 78% of it is nearly as big
        // as the orb. A small floor keeps the tiniest children visible and clickable.
        let total = max(sizes.reduce(0, +), 1)
        func radii(_ scale: Float) -> [Float] { sizes.map { max(13, scale * sqrt(max($0, 0) / total)) } }
        // Small children alternate onto an outer orbit, so a long tail doesn't crowd one tight ring.
        func distances(_ rs: [Float], _ scale: Float) -> [Float] {
            rs.enumerated().map { i, r in
                let outer: Float = (i >= 3 && i % 2 == 1 && r < scale * 0.18) ? scale * 0.38 : 0
                return scale + gap + r + outer
            }
        }
        // The centre orb is the hero: drawn a fifth bigger than the "whole" it stands for, with the ring around it.
        let heroScale: Float = 1.22
        var rs = radii(big), ds = distances(rs, big * heroScale), angles: [Float] = []
        for _ in 0..<8 {                                                  // shrink until everything fits the view
            rs = radii(big)
            ds = distances(rs, big * heroScale)
            angles = balancedAngles(radii: rs, distances: ds, gap: gap)
            let hero = big * heroScale
            let extentX = zip(zip(rs, ds), angles).map { rd, a in abs(cos(a)) * rd.1 + rd.0 }.max() ?? hero
            let extentY = zip(zip(rs, ds), angles).map { rd, a in abs(sin(a)) * rd.1 + rd.0 + labelRoom }.max() ?? hero
            let fit = min((width / 2 - 12) / max(extentX, hero), (height / 2 - 8) / max(extentY, hero + labelRoom))
            if fit >= 1 { break }
            big *= max(0.6, fit)
        }
        let slots = zip(zip(rs, ds), angles).map { rd, a in Slot(x: cos(a) * rd.1, y: sin(a) * rd.1, radius: rd.0) }
        return (big * heroScale, slots)
    }

    /// Angles (radians, 0 = right, clockwise on screen) for children of the given radii around a parent:
    /// the biggest go into evenly spaced slots in a spreading order (0, 1/2, 1/4, 3/4, …) so heavy children sit
    /// roughly opposite each other, then neighbours are pushed apart until none overlap.
    static func balancedAngles(radii: [Float], distances: [Float], gap: Float) -> [Float] {
        let n = radii.count
        guard n > 0 else { return [] }
        let widths = zip(radii, distances).map { r, d in 2 * asin(min(0.99, (r + gap / 2) / d)) }
        var slotOf = [Int](repeating: -1, count: n)
        var taken = Set<Int>()
        for rank in 0..<n {
            var f: Float = 0, base: Float = 0.5, k = rank
            while k > 0 { if k & 1 == 1 { f += base }; base /= 2; k >>= 1 }
            var slot = Int((f * Float(n)).rounded()) % n
            while taken.contains(slot) { slot = (slot + 1) % n }
            taken.insert(slot)
            slotOf[rank] = slot
        }
        let start: Float = -.pi / 3                                       // the biggest sits upper right
        var angles = (0..<n).map { start + Float(slotOf[$0]) / Float(n) * 2 * .pi }
        guard n > 1 else { return angles }
        let order = (0..<n).sorted { angles[$0] < angles[$1] }
        let slack = max(0, 2 * .pi - widths.reduce(0, +)) / Float(n)
        for _ in 0..<60 {
            var moved = false
            for j in 0..<n {
                let a = order[j], b = order[(j + 1) % n]
                var sep = angles[b] - angles[a]
                if j == n - 1 { sep += 2 * .pi }
                let want = (widths[a] + widths[b]) / 2 + slack * 0.5
                if sep < want {
                    let push = (want - sep) / 2
                    angles[a] -= push
                    angles[b] += push
                    moved = true
                }
            }
            if !moved { break }
        }
        return angles
    }
}
