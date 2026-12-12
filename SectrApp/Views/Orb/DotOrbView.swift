import AppKit
import MetalKit
import SwiftUI

/// What the orb is expressing. Moods change how fast it moves and how strongly it folds, easing from one to the next.
enum DotOrbMood: Equatable {
    /// Nothing happening: the normal slow loop.
    case idle
    /// A scan is running: faster, folding harder.
    case scanning
    /// Space was just freed: settles down.
    case calm
    /// The disk is nearly full: a little restless, with a quicker pulse on the ring's tip.
    case almostFull

    var speed: Double {
        switch self {
        case .idle: 0.75
        case .scanning: 1.6
        case .calm: 0.55
        case .almostFull: 1.0
        }
    }

    var foldScale: Float {
        switch self {
        case .idle: 0.8
        case .scanning: 1.25
        case .calm: 0.4
        case .almostFull: 1.0
        }
    }

    var ringPulse: Float { self == .almostFull ? 2.0 : 1.0 }

    /// 60 fps only while scanning; the slow idle motion reads the same at 30.
    var framesPerSecond: Int { self == .scanning ? 60 : 30 }
}

/// Sectr's live dot orb, with an optional level ring (0...1) drawn around it.
///
/// Power: it renders only while its window is visible, at 30 fps unless a scan is running, and with
/// Reduce Motion on it draws a single still frame (redrawn only when the level changes).
struct DotOrbView: NSViewRepresentable {
    var mood: DotOrbMood = .idle
    var level: Double?

    func makeCoordinator() -> DotOrbDriver { DotOrbDriver() }

    func makeNSView(context: Context) -> DotOrbMTKView {
        let view = DotOrbMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ view: DotOrbMTKView, context: Context) {
        context.coordinator.update(mood: mood, level: level.map { Float($0) }, view: view)
    }

    static func dismantleNSView(_ view: DotOrbMTKView, coordinator: DotOrbDriver) {
        view.isPaused = true
        view.delegate = nil
    }
}

/// An MTKView that stops rendering while its window is hidden or fully covered.
final class DotOrbMTKView: MTKView {
    var onVisibilityChange: ((Bool) -> Void)?
    /// Light/Dark changed (macOS or Settings ▸ Theme), so anything drawn per appearance must redraw.
    var onAppearanceChange: (() -> Void)?
    private weak var observedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Selector-based observers are removed automatically when the view goes away.
        if let observedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: observedWindow)
        }
        observedWindow = window
        guard let window else { onVisibilityChange?(false); return }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        onVisibilityChange?(window.occlusionState.contains(.visible))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    @objc private func occlusionChanged(_ note: Notification) {
        guard let window else { return }
        onVisibilityChange?(window.occlusionState.contains(.visible))
    }
}

/// Owns the renderer and the orb's clock. The clock advances by real time × the mood's speed,
/// so changing mood never makes the orb jump.
@MainActor
final class DotOrbDriver: NSObject, MTKViewDelegate {
    private var renderer: DotOrbRenderer?
    private var mood: DotOrbMood = .idle
    private var level: Float?
    private var shownLevel: Float?
    private var phase: Double = 7.6          // start in the calm, closed part of the loop
    private var hasStarted = false
    private var foldScale: Float = 1
    private var lastFrame: CFTimeInterval = CACurrentMediaTime()
    private var isVisible = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func attach(to view: DotOrbMTKView) {
        guard let device = view.device else { return }
        renderer = DotOrbRenderer(device: device, pixelFormat: view.colorPixelFormat)
        view.delegate = self
        view.onVisibilityChange = { [weak self, weak view] visible in
            guard let self, let view else { return }
            self.isVisible = visible
            self.configure(view)
        }
        configure(view)
    }

    func update(mood: DotOrbMood, level: Float?, view: DotOrbMTKView) {
        let levelChanged = level != self.level
        if !hasStarted, mood == .scanning { phase = 2.0 }   // a scan starts mid-fold, not on the calm, closed sphere
        hasStarted = true
        self.mood = mood
        self.level = level
        if shownLevel == nil || level == nil { shownLevel = level }
        configure(view)
        if reduceMotion, levelChanged { view.needsDisplay = true }
    }

    private func configure(_ view: MTKView) {
        view.preferredFramesPerSecond = mood.framesPerSecond
        if reduceMotion {
            view.enableSetNeedsDisplay = true      // draw on demand only
            view.isPaused = true
            view.needsDisplay = true
        } else {
            view.enableSetNeedsDisplay = false
            view.isPaused = !isVisible
            if isVisible { lastFrame = CACurrentMediaTime() }   // no jump after being hidden
        }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render(in: view) }
    }

    private func render(in view: MTKView) {
        guard let renderer, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commandBuffer = renderer.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = reduceMotion ? 0 : min(0.1, now - lastFrame)
        lastFrame = now
        phase = (phase + dt * mood.speed).truncatingRemainder(dividingBy: 15)
        foldScale += (mood.foldScale - foldScale) * Float(reduceMotion ? 1 : min(1, dt * 1.5))
        if let target = level {                                  // the ring glides to a new level
            let current = shownLevel ?? target
            shownLevel = reduceMotion ? target : current + (target - current) * Float(min(1, dt * 3))
        }
        renderer.foldScale = foldScale
        renderer.encode(into: commandBuffer, pass: pass, drawableSize: view.drawableSize, time: phase,
                        level: level == nil ? nil : shownLevel, ringPulse: mood.ringPulse,
                        dark: view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                        pointScale: Float(view.window?.backingScaleFactor ?? 2))
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
