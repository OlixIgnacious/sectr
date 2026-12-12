import AppKit
import MetalKit
import SwiftUI
import simd

/// The sky behind the content: it follows the time of day where you are (dawn, day, dusk, night),
/// with twinkling stars at night and light snow from December to February.
///
/// Power: a full-window gradient is a few instructions per pixel. It draws at 24 fps while snow
/// falls, 12 while stars twinkle, and about once a second otherwise; it pauses while the window is
/// hidden, and with Reduce Motion it is a still picture, redrawn every minute for the time of day.
struct SkyView: NSViewRepresentable {
    /// Snow from December to February (Settings ▸ Appearance).
    var snow = true
    /// Each section of the app leans the sky toward its own colour; it fades between them.
    var tint: SkyTintStyle = .none

    func makeCoordinator() -> SkyDriver { SkyDriver() }

    func makeNSView(context: Context) -> DotOrbMTKView {
        let view = DotOrbMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.layer?.isOpaque = true
        context.coordinator.snowAllowed = snow
        context.coordinator.tintStyle = tint
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: DotOrbMTKView, context: Context) {
        context.coordinator.setSnowAllowed(snow, view: view)
        context.coordinator.setTint(tint, view: view)
    }

    static func dismantleNSView(_ view: DotOrbMTKView, coordinator: SkyDriver) {
        coordinator.stop()
        view.isPaused = true
        view.delegate = nil
    }
}

/// A section's mood. The sky keeps its time of day (stars at night, the glow low on one side) but leans toward
/// these colours, so Overview, Growth Diff, Dev & AI Bloat and Apps each feel like their own place and Storage keeps
/// the plain sky. Colours stay deep (dark) or pale (light) so text on them keeps its contrast.
enum SkyTintStyle: Equatable {
    case none, violet, cyan, emerald, rose

    /// top, horizon and glow for the appearance, or nil for the plain sky.
    func colors(dark: Bool) -> (top: SIMD3<Float>, horizon: SIMD3<Float>, glow: SIMD3<Float>)? {
        func c(_ t: UInt32, _ h: UInt32, _ g: UInt32) -> (top: SIMD3<Float>, horizon: SIMD3<Float>, glow: SIMD3<Float>) {
            (SkyLook.rgb(t), SkyLook.rgb(h), SkyLook.rgb(g))
        }
        switch (self, dark) {
        case (.none, _): return nil
        case (.violet, true): return c(0x0B0720, 0x2A1670, 0x7A4DFF)
        case (.cyan, true): return c(0x02121A, 0x0C3550, 0x34B3E6)
        case (.emerald, true): return c(0x03140F, 0x0B4A33, 0x2ADB8A)
        case (.rose, true): return c(0x180612, 0x4A1238, 0xE0559F)
        case (.rose, false): return c(0xF0D2E3, 0xFAEAF2, 0xEE9CC4)
        case (.violet, false): return c(0xD6CCF5, 0xEEE8FF, 0xB9A2FF)
        case (.cyan, false): return c(0xC4E6F4, 0xEAF7FC, 0x8FD6F0)
        case (.emerald, false): return c(0xCDEBDD, 0xEDF8F2, 0x9ADDB8)
        }
    }
}

/// The sky's colours for a moment in the day, in linear RGB.
struct SkyLook: Equatable {
    var top: SIMD3<Float>
    var horizon: SIMD3<Float>
    var glow: SIMD3<Float>
    var glowStrength: Float
    /// 0…1: how much of the night sky shows (stars).
    var stars: Float

    /// This look leaning toward a section's colours (most of the way: the time of day still shows a little).
    func tinted(_ style: SkyTintStyle, dark: Bool) -> SkyLook {
        guard let c = style.colors(dark: dark) else { return self }
        let lean: Float = 0.78
        func m(_ x: SIMD3<Float>, _ y: SIMD3<Float>) -> SIMD3<Float> { x + (y - x) * lean }
        return SkyLook(top: m(top, c.top), horizon: m(horizon, c.horizon), glow: m(glow, c.glow),
                       glowStrength: max(glowStrength, dark ? 0.30 : 0.28), stars: stars)
    }

    static func mix(_ a: SkyLook, _ b: SkyLook, _ t: Float) -> SkyLook {
        func m(_ x: SIMD3<Float>, _ y: SIMD3<Float>) -> SIMD3<Float> { x + (y - x) * t }
        return SkyLook(top: m(a.top, b.top), horizon: m(a.horizon, b.horizon), glow: m(a.glow, b.glow),
                       glowStrength: a.glowStrength + (b.glowStrength - a.glowStrength) * t,
                       stars: a.stars + (b.stars - a.stars) * t)
    }

    static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        func lin(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return SIMD3(lin(Float((hex >> 16) & 255) / 255), lin(Float((hex >> 8) & 255) / 255), lin(Float(hex & 255) / 255))
    }

    // Dark appearance: deep, low-light skies so light text stays readable at any hour.
    static let darkNight = SkyLook(top: rgb(0x03050C), horizon: rgb(0x0B1532), glow: rgb(0x23356B), glowStrength: 0.12, stars: 1)
    static let darkDawn = SkyLook(top: rgb(0x0E1430), horizon: rgb(0x3A2645), glow: rgb(0xB0624A), glowStrength: 0.32, stars: 0.25)
    static let darkDay = SkyLook(top: rgb(0x0A1A2C), horizon: rgb(0x173E58), glow: rgb(0x3B7FA6), glowStrength: 0.12, stars: 0)
    static let darkDusk = SkyLook(top: rgb(0x120C2A), horizon: rgb(0x40203A), glow: rgb(0xC2583A), glowStrength: 0.34, stars: 0.35)
    // Light appearance: pale skies so dark text stays readable.
    static let lightNight = SkyLook(top: rgb(0xC4CCE2), horizon: rgb(0xDDE2EF), glow: rgb(0xAAB6DA), glowStrength: 0.15, stars: 0)
    static let lightDawn = SkyLook(top: rgb(0xD9D6EC), horizon: rgb(0xF6E1D3), glow: rgb(0xFFB08A), glowStrength: 0.3, stars: 0)
    static let lightDay = SkyLook(top: rgb(0xC9DFF4), horizon: rgb(0xF1F6FB), glow: rgb(0xFFF3D6), glowStrength: 0.2, stars: 0)
    static let lightDusk = SkyLook(top: rgb(0xCFC6E3), horizon: rgb(0xF3D5C6), glow: rgb(0xF59A72), glowStrength: 0.3, stars: 0)

    /// Sunrise and sunset hours, roughly, for a mid-northern latitude on this day of the year.
    static func sunTimes(dayOfYear: Int) -> (rise: Double, set: Double) {
        let dayLength = 12 + 2.4 * cos(2 * .pi * Double(dayOfYear - 172) / 365)
        let noon = 12.5
        return (noon - dayLength / 2, noon + dayLength / 2)
    }

    /// The look at `hour` (0…24): night, an hour of dawn either side of sunrise, day, an hour of dusk.
    static func at(hour: Double, dayOfYear: Int, dark: Bool) -> SkyLook {
        let (rise, set) = sunTimes(dayOfYear: dayOfYear)
        let night = dark ? darkNight : lightNight, dawn = dark ? darkDawn : lightDawn
        let day = dark ? darkDay : lightDay, dusk = dark ? darkDusk : lightDusk
        func ease(_ x: Double) -> Float { let t = Float(min(1, max(0, x))); return t * t * (3 - 2 * t) }
        switch hour {
        case ..<(rise - 1): return night
        case ..<rise: return mix(night, dawn, ease(hour - (rise - 1)))
        case ..<(rise + 1.2): return mix(dawn, day, ease((hour - rise) / 1.2))
        case ..<(set - 1): return day
        case ..<set: return mix(day, dusk, ease(hour - (set - 1)))
        case ..<(set + 1.2): return mix(dusk, night, ease((hour - set) / 1.2))
        default: return night
        }
    }

    /// Where the glow sits across the width: low on the left in the morning, the right in the evening.
    static func glowX(hour: Double) -> Float { hour < 12.5 ? 0.18 : 0.82 }

    static func isSnowSeason(month: Int) -> Bool { month == 12 || month <= 2 }
}

private struct SkyUniforms {
    var size: SIMD2<Float>
    var scale: Float
    var time: Float
    var top: SIMD4<Float>
    var horizon: SIMD4<Float>
    var glow: SIMD4<Float>          // rgb, strength
    var stars: Float
    var snow: Float
    var glowX: Float
    var dark: Float
}

@MainActor
final class SkyDriver: NSObject, MTKViewDelegate {
    var snowAllowed = true
    var tintStyle: SkyTintStyle = .none
    /// The look on screen: it eases toward the tinted look so a change of section fades instead of jumping.
    private var shown: SkyLook?
    private var isFading = false
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var isVisible = false
    private var clock: Double = 0
    private var lastFrame = CACurrentMediaTime()
    private var minuteTimer: Timer?
    private weak var view: MTKView?
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var lastFrameForFade = CACurrentMediaTime()

    func attach(to view: DotOrbMTKView) {
        self.view = view
        guard let device = view.device else { return }
        queue = device.makeCommandQueue()
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "skyVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "skyFragment")
            descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Sky shader failed: \(error)")
        }
        view.delegate = self
        view.onVisibilityChange = { [weak self, weak view] visible in
            guard let self, let view else { return }
            self.isVisible = visible
            self.configure(view)
        }
        view.onAppearanceChange = { [weak self, weak view] in
            guard let self, let view else { return }
            self.shown = nil              // the other appearance has other colours: no fade across them
            self.configure(view)
            view.needsDisplay = true      // a still sky (Reduce Motion, paused) must redraw now, not at the next minute
        }
        // The time of day moves slowly: look again every minute (and redraw the still sky).
        minuteTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let view = self.view else { return }
                self.configure(view)
                if self.reduceMotion || view.isPaused { view.needsDisplay = true }
            }
        }
        minuteTimer?.tolerance = 10
        configure(view)
    }

    func setSnowAllowed(_ allowed: Bool, view: MTKView) {
        guard allowed != snowAllowed else { return }
        snowAllowed = allowed
        configure(view)
        view.needsDisplay = true
    }

    func setTint(_ style: SkyTintStyle, view: MTKView) {
        guard style != tintStyle else { return }
        tintStyle = style
        if reduceMotion {
            shown = nil
            view.needsDisplay = true
        } else {
            isFading = true
            lastFrameForFade = CACurrentMediaTime()      // the last frame may be a second old: start the fade from zero
            view.preferredFramesPerSecond = 30     // while it fades; configure() restores the slow rate
            view.isPaused = !isVisible
        }
    }

    func stop() {
        minuteTimer?.invalidate()
        minuteTimer = nil
    }

    private var now: (hour: Double, dayOfYear: Int, month: Int) {
        let date = Date()
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute, .month], from: date)
        var hour = Double(parts.hour ?? 12) + Double(parts.minute ?? 0) / 60
        // For development: `open … --args -SectrSkyHour 10` shows the sky at 10:00 (argument domain only).
        if let forced = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["SectrSkyHour"] {
            hour = (forced as? NSNumber)?.doubleValue ?? Double("\(forced)") ?? hour
        }
        return (hour, calendar.ordinality(of: .day, in: .year, for: date) ?? 172, parts.month ?? 6)
    }

    private var isDark: Bool {
        view?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Frame rate from what is moving: snow 24 fps, stars 12, otherwise a slow 1.
    private func configure(_ view: MTKView) {
        let t = now
        let look = SkyLook.at(hour: t.hour, dayOfYear: t.dayOfYear, dark: isDark)
        let snowing = snowAllowed && SkyLook.isSnowSeason(month: t.month)
        if reduceMotion {
            view.enableSetNeedsDisplay = true
            view.isPaused = true
            view.needsDisplay = true
            return
        }
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = isFading ? 30 : (snowing ? 24 : (look.stars > 0.05 && isDark ? 12 : 1))
        view.isPaused = !isVisible
        if isVisible { lastFrame = CACurrentMediaTime() }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { if view.isPaused || reduceMotion { view.needsDisplay = true } }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(view) }
    }

    private func render(_ view: MTKView) {
        guard let pipeline, let queue, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let nowTime = CACurrentMediaTime()
        if !reduceMotion { clock += min(0.1, nowTime - lastFrame) }
        lastFrame = nowTime

        let t = now
        let dark = isDark
        let target = SkyLook.at(hour: t.hour, dayOfYear: t.dayOfYear, dark: dark).tinted(tintStyle, dark: dark)
        var look = target
        if !reduceMotion, let current = shown {
            let k = Float(1 - exp(-min(0.1, nowTime - lastFrameForFade) * 5))
            look = SkyLook.mix(current, target, k)
            let gap = simd_length(look.top - target.top) + simd_length(look.horizon - target.horizon) + simd_length(look.glow - target.glow)
            if isFading && gap < 0.004 {
                isFading = false
                look = target
                configure(view)
            }
        }
        lastFrameForFade = nowTime
        shown = look
        let scale = Float(view.window?.backingScaleFactor ?? 2)
        var u = SkyUniforms(
            size: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            scale: scale,
            time: Float(clock.truncatingRemainder(dividingBy: 3600)),
            top: SIMD4(look.top, 1), horizon: SIMD4(look.horizon, 1), glow: SIMD4(look.glow, look.glowStrength),
            stars: dark ? look.stars : 0,
            snow: snowAllowed && SkyLook.isSnowSeason(month: t.month) && !reduceMotion ? 1 : 0,
            glowX: SkyLook.glowX(hour: t.hour),
            dark: dark ? 1 : 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SkyUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct SkyU {
        float2 size; float scale; float time;
        float4 top; float4 horizon; float4 glow;
        float stars; float snow; float glowX; float dark;
    };

    struct VOut { float4 position [[position]]; };

    vertex VOut skyVertex(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        VOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    static float3 hash3(float2 p) {
        float3 q = float3(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3)), dot(p, float2(419.2, 371.9)));
        return fract(sin(q) * 43758.5453);
    }

    fragment float4 skyFragment(VOut in [[stage_in]], constant SkyU &u [[buffer(0)]]) {
        float2 px = in.position.xy;
        float2 uv = px / u.size;                 // 0…1, top left
        float2 pt = px / u.scale;                // points

        // Gradient from the top down to the horizon, with a soft glow low on one side.
        float3 c = mix(u.top.rgb, u.horizon.rgb, smoothstep(0.0, 1.0, uv.y));
        float2 g = (uv - float2(u.glowX, 1.08)) * float2(1.1, 1.9);
        c += u.glow.rgb * u.glow.a * exp(-dot(g, g) * 2.6);

        // Stars: sparse cells, each with one star that twinkles at its own pace; fewer near the horizon.
        if (u.stars > 0.01) {
            for (int layer = 0; layer < 2; layer++) {
                float cell = layer == 0 ? 34.0 : 61.0;
                float2 id = floor(pt / cell);
                float3 h = hash3(id + float(layer) * 17.0);
                if (h.x > 0.78) {
                    float2 centre = (id + 0.15 + 0.7 * h.yz) * cell;
                    float d = length(pt - centre);
                    float size = layer == 0 ? 0.55 : 0.9;
                    float twinkle = 0.55 + 0.45 * sin(u.time * (0.7 + 1.6 * h.y) + h.z * 40.0);
                    float a = smoothstep(size + 0.9, 0.0, d) * twinkle * (1.0 - smoothstep(0.55, 0.95, uv.y));
                    c += float3(0.75, 0.82, 1.0) * a * u.stars * (layer == 0 ? 0.35 : 0.55);
                }
            }
        }

        // Snow: three layers falling at different speeds and sizes, swaying a little.
        if (u.snow > 0.01) {
            float3 flake = u.dark > 0.5 ? float3(0.85, 0.9, 1.0) : float3(0.55, 0.62, 0.75);
            for (int layer = 0; layer < 3; layer++) {
                float fl = float(layer);
                float cell = 70.0 + fl * 45.0;
                float speed = 9.0 + fl * 9.0;
                float radius = 1.2 + fl * 0.9;
                float2 q = pt;
                q.y -= u.time * speed;
                q.x += sin(u.time * 0.35 + q.y * 0.012 + fl * 2.1) * (6.0 + fl * 5.0);
                float2 id = floor(q / cell);
                float3 h = hash3(id + fl * 31.0);
                if (h.x < 0.55) {
                    float2 centre = (id + 0.2 + 0.6 * h.yz) * cell;
                    float d = length(q - centre);
                    float a = smoothstep(radius + 1.2, radius * 0.1, d) * (0.22 + 0.1 * fl);
                    c = mix(c, flake, a * u.snow);
                }
            }
        }
        return float4(c, 1.0);
    }
    """
}
