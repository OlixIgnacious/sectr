import AppKit
import MetalKit
import SectrCore
import SwiftUI
import simd

/// The Sunburst chart in 3D: each wedge is an extruded block, rings step down from a raised hub like a
/// tiered cake, bigger shares stand taller, and the whole thing turns slowly. Hover lifts a wedge, a click
/// selects it, a double click opens it, a click on the hub goes back up. Uses the same `SunburstLayout` as the flat chart did.
struct Sunburst3DView: View {
    let tree: FileTree
    let zoomRoot: NodeRef
    let colorMode: ChartColorMode
    let showLogicalSizes: Bool
    let onSelect: (NodeRef) -> Void
    let onDrillDown: (NodeRef) -> Void
    let onStepUp: () -> Void
    /// Esc: let go of the selection first, then step up. A click on the centre always steps up.
    var onEscape: () -> Void = {}
    let onStage: (NodeRef) -> Void
    var onExplain: (NodeRef) -> Void = { _ in }
    var canStepUp = false
    /// The item picked with a single click; its wedge stays raised.
    var selectedRef: NodeRef? = nil
    /// Arrow keys (step, the refs the chart shows) and Return.
    var onMove: (Int, [NodeRef]) -> Void = { _, _ in }
    var onOpenSelection: () -> Void = {}

    @State private var hovered: SunburstWedge?
    @State private var hoveredColor: Color = .gray
    @State private var pointer: CGPoint = .zero
    @AppStorage("sectr.hoverHintsSeen") private var hintsSeen = 0

    var body: some View {
        let layout = SunburstLayout.build(tree: tree, zoomRoot: zoomRoot, colorMode: colorMode, showLogicalSizes: showLogicalSizes)
        let title = tree.name(of: zoomRoot)
        let total = SizeFormatter.string(fromBytes: layout.totalSize)
        Sunburst3DRepresentable(
            layout: layout,
            title: title,
            total: total,
            canStepUp: canStepUp,
            selectedRef: selectedRef,
            actions: Sunburst3DActions(
                hover: { wedge, color in
                    hovered = wedge
                    if let color { hoveredColor = Color(.sRGBLinear, red: Double(color.x), green: Double(color.y), blue: Double(color.z)) }
                },
                open: { wedge in
                    guard let ref = wedge.ref else { return }
                    if wedge.isDirectory { onDrillDown(ref) } else { onSelect(ref) }
                },
                select: { wedge in
                    if let ref = wedge.ref { onSelect(ref) }
                },
                stepUp: onStepUp,
                escape: onEscape,
                move: { onMove($0, (layout.rings.first ?? []).filter { !$0.isOther }.compactMap(\.ref)) },
                openSelection: onOpenSelection,
                stage: onStage,
                explain: onExplain,
                reveal: { FileActions.revealInFinder(path: tree.fullDiskPath(for: $0)) },
                copyPath: { FileActions.copyToPasteboard(tree.displayPath(for: $0)) },
                isSummary: tree.metadata.isSummary
            )
        )
        .overlay(alignment: .bottomLeading) {
            legend(layout)
                .padding(10)
        }
        .onContinuousHover { phase in
            if case .active(let point) = phase { pointer = point }
        }
        .overlay {
            GeometryReader { geo in
                if let hovered {
                    // Beside the pointer, flipped to the other side near the edges.
                    let flipX = pointer.x > geo.size.width - 330
                    let flipY = pointer.y > geo.size.height - 120
                    hoverCard(hovered, total: layout.totalSize)
                        .position(x: pointer.x + (flipX ? -170 : 170), y: pointer.y + (flipY ? -60 : 60))
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.15), value: hovered?.id)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(total)")
        .accessibilityChildren {
            ChartAccessibleItems(
                title: "\(title), \(total)",
                items: (layout.rings.first ?? []).filter { !$0.isOther }.compactMap { wedge in
                    wedge.ref.map { ChartItem(ref: $0, name: wedge.name, size: wedge.size, share: wedge.shareOfParent, isDirectory: wedge.isDirectory) }
                },
                canStepUp: canStepUp, onSelect: onSelect, onOpen: onDrillDown, onStepUp: onStepUp)
        }
    }

    /// The biggest items in the ring around the hub, named, since the chart itself carries no labels.
    private func legend(_ layout: SunburstLayout) -> some View {
        let top = (layout.rings.first ?? [])
            .filter { !$0.isOther && !$0.isVirtual }
            .sorted { $0.size > $1.size }
            .prefix(5)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(top)) { wedge in
                Button {
                    guard let ref = wedge.ref else { return }
                    if wedge.isDirectory { onDrillDown(ref) } else { onSelect(ref) }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(swatch(wedge, in: layout)).frame(width: 8, height: 8)
                        Text(wedge.name).lineLimit(1).truncationMode(.middle)
                        Text(SizeFormatter.string(fromBytes: wedge.size))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.sectrCaption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 220, alignment: .leading)
        .padding(.vertical, 4)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(top.isEmpty ? 0 : 1)
        .accessibilityHidden(true)
    }

    /// The colour the wedge is drawn in: the shared palette's color for it (the same one the flat charts and
    /// the list use), so the legend and hover card match what is on screen.
    private func swatch(_ wedge: SunburstWedge, in layout: SunburstLayout) -> Color { wedge.fillColor }

    private func hoverCard(_ wedge: SunburstWedge, total: UInt64) -> some View {
        let share = Double(wedge.size) / Double(max(1, total))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(hoveredColor).frame(width: 9, height: 9)
                Text(wedge.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("\(SizeFormatter.string(fromBytes: wedge.size)) · \(share < 0.01 ? "< 1" : "\(Int((share * 100).rounded()))") % of this folder")
                .font(.callout.monospacedDigit())
            if hintsSeen < 30 {
                Text(wedge.isDirectory ? "Click to select · Double-click to open · Right-click: What Is This?" : "Click to select · Right-click: What Is This?")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .onAppear { hintsSeen += 1 }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 300, alignment: .leading)
        .fixedSize()
        .sectrGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct Sunburst3DActions {
    /// The wedge under the pointer, and its colour as drawn (linear RGB).
    let hover: (SunburstWedge?, SIMD3<Float>?) -> Void
    /// Double click, Zoom In: go into a folder.
    let open: (SunburstWedge) -> Void
    /// Single click: pick the wedge without moving.
    let select: (SunburstWedge) -> Void
    let stepUp: () -> Void
    /// Esc: clear the selection first, then go up.
    let escape: () -> Void
    /// Arrow keys: -1 previous, +1 next item. Return opens the selected folder.
    let move: (Int) -> Void
    let openSelection: () -> Void
    let stage: (NodeRef) -> Void
    let explain: (NodeRef) -> Void
    let reveal: (NodeRef) -> Void
    let copyPath: (NodeRef) -> Void
    let isSummary: Bool
}

private struct Sunburst3DRepresentable: NSViewRepresentable {
    let layout: SunburstLayout
    let title: String
    let total: String
    let canStepUp: Bool
    let selectedRef: NodeRef?
    let actions: Sunburst3DActions

    func makeNSView(context: Context) -> Sunburst3DNSView { Sunburst3DNSView() }

    func updateNSView(_ view: Sunburst3DNSView, context: Context) {
        view.actions = actions
        view.canStepUp = canStepUp
        view.setSelection(selectedRef)
        view.show(layout, title: title, total: total)
    }

    static func dismantleNSView(_ view: Sunburst3DNSView, coordinator: ()) { view.stop() }
}

// MARK: - Geometry

/// One vertex: position (w = wedge index, -1 for the hub), normal, colour.
private struct SunburstVertex {
    var position: SIMD4<Float>
    var normal: SIMD4<Float>
    var color: SIMD4<Float>
}

private struct SunburstUniforms {
    var viewProjection: simd_float4x4
    var rotation: Float
    var rise: Float
    var hovered: Float
    var lift: Float
    var dark: Float
    /// Index of the selected wedge, or -1.
    var selected: Float = -1
    var pad1: Float = 0, pad2: Float = 0
}

/// Shape of the cake, in world units (the outer edge has radius 1).
private enum Cake {
    static let hubRadius: Float = 0.235
    static let ringWidth: Float = (1 - 0.25) / Float(SunburstLayout.maxRings)
    static let hubHeight: Float = 0.30
    static let radialGap: Float = 0.011
    static let angularGap: Float = 0.014            // world units along the arc

    static func inner(_ depth: Int) -> Float { 0.25 + Float(depth) * ringWidth + radialGap }
    static func outer(_ depth: Int) -> Float { 0.25 + Float(depth + 1) * ringWidth - radialGap }

    /// Rings step down outward like a tiered cake, and every wedge in a ring stands the same height: the
    /// angle already says how big it is, and a second (height) signal for the same number only adds noise.
    static func height(depth: Int) -> Float {
        0.07 + Float(SunburstLayout.maxRings - 1 - depth) * 0.035 + 0.045
    }

    /// The wedges flattened in ring order, so a vertex's wedge index finds its wedge.
    static func build(_ layout: SunburstLayout) -> (vertices: [SunburstVertex], wedges: [SunburstWedge], colors: [SIMD3<Float>]) {
        var vertices: [SunburstVertex] = []
        var wedges: [SunburstWedge] = []
        var colors: [SIMD3<Float>] = []
        vertices.reserveCapacity(60_000)

        func color(_ c: Color) -> SIMD4<Float> {
            let r = c.resolve(in: EnvironmentValues())
            return SIMD4(r.linearRed, r.linearGreen, r.linearBlue, 1)
        }
        func point(_ r: Float, _ a: Float, _ z: Float) -> SIMD3<Float> { SIMD3(r * sin(a), r * cos(a), z) }
        func quad(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ p2: SIMD3<Float>, _ p3: SIMD3<Float>, _ n: SIMD3<Float>, _ c: SIMD4<Float>, _ id: Float) {
            for p in [p0, p1, p2, p0, p2, p3] {
                vertices.append(SunburstVertex(position: SIMD4(p, id), normal: SIMD4(n, 0), color: c))
            }
        }
        /// An extruded annular sector from angle a0 to a1 (clockwise from 12 o'clock).
        func block(ri: Float, ro: Float, a0: Float, a1: Float, h: Float, c: SIMD4<Float>, id: Float, walls: Bool = true) {
            let steps = max(1, Int(ceil((a1 - a0) / (2 * .pi / 180))))
            for i in 0..<steps {
                let t0 = a0 + (a1 - a0) * Float(i) / Float(steps)
                let t1 = a0 + (a1 - a0) * Float(i + 1) / Float(steps)
                quad(point(ri, t0, h), point(ro, t0, h), point(ro, t1, h), point(ri, t1, h), SIMD3(0, 0, 1), c, id)
                let mid = (t0 + t1) / 2
                let radial = SIMD3(sin(mid), cos(mid), 0)
                quad(point(ro, t0, 0), point(ro, t1, 0), point(ro, t1, h), point(ro, t0, h), radial, c, id)
                if walls { quad(point(ri, t1, 0), point(ri, t0, 0), point(ri, t0, h), point(ri, t1, h), -radial, c, id) }
            }
            if walls {
                // Ends of the wedge.
                let n0 = SIMD3(-cos(a0), sin(a0), 0), n1 = SIMD3(cos(a1), -sin(a1), 0)
                quad(point(ri, a0, 0), point(ri, a0, h), point(ro, a0, h), point(ro, a0, 0), n0, c, id)
                quad(point(ro, a1, 0), point(ro, a1, h), point(ri, a1, h), point(ri, a1, 0), n1, c, id)
            }
        }

        // The hub.
        // (No solid hub: an orb sits there, drawn behind the wedges by the SwiftUI view.)

        for (depth, ring) in layout.rings.enumerated() where depth < SunburstLayout.maxRings {
            let ri = inner(depth), ro = outer(depth)
            for wedge in ring {
                // Slivers under ~0.8° read as noise in 3D; their space shows as a gap.
                guard wedge.endAngle - wedge.startAngle >= 0.014 else { continue }
                var a0 = Float(wedge.startAngle), a1 = Float(wedge.endAngle)
                let gap = min(angularGap / ri, (a1 - a0) * 0.2)
                a0 += gap / 2; a1 -= gap / 2
                guard a1 > a0 else { continue }
                let id = Float(wedges.count)
                wedges.append(wedge)
                let fill = color(wedge.fillColor)
                colors.append(SIMD3(fill.x, fill.y, fill.z))
                block(ri: ri, ro: ro, a0: a0, a1: a1, h: height(depth: depth), c: fill, id: id)
            }
        }
        return (vertices, wedges, colors)
    }
}

// MARK: - The view

/// The orb in the middle of the sunburst: the same dot sphere the Orbs chart draws, in its own small Metal view
/// behind the cake, so the rings wrap around something alive instead of a grey disc.
@MainActor
private final class SunburstHubOrb: NSObject, MTKViewDelegate {
    let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    private var renderer: OrbFieldRenderer?
    private var clock = 0.0
    private var lastFrame = CACurrentMediaTime()
    private let seed = SIMD3<Float>(.random(in: 0...40), .random(in: 0...40), .random(in: 0...40))
    private let phase = Float.random(in: 0..<15)

    override init() {
        super.init()
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.preferredFramesPerSecond = 30
        view.delegate = self
        if let device = view.device { renderer = OrbFieldRenderer(device: device, pixelFormat: view.colorPixelFormat) }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { render() }
    }

    private func render() {
        guard let renderer, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commandBuffer = renderer.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { clock += min(0.05, now - lastFrame) }
        lastFrame = now
        let side = Float(view.bounds.width)
        let orb = OrbFieldInstance(center: SIMD2(side / 2, side / 2), radius: side * 0.4, alpha: 1, gather: 0,
                                   phase: phase, spin: phase + Float(clock) * 0.12, foldScale: 0.7, seed: seed)
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        renderer.encode(into: commandBuffer, pass: pass, drawableSize: view.drawableSize,
                        scale: Float(view.drawableSize.width / max(view.bounds.width, 1)), time: clock, dark: dark, orbs: [orb])
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

@MainActor
final class Sunburst3DNSView: NSView, MTKViewDelegate {
    var actions: Sunburst3DActions?
    var canStepUp = false

    private let hubOrb = SunburstHubOrb()
    private let metalView = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var queue: MTLCommandQueue?
    private var vertexBuffer: MTLBuffer?
    private var vertexCount = 0
    private var wedges: [SunburstWedge] = []
    private var wedgeColors: [SIMD3<Float>] = []
    private var layoutKey: ChartLayoutKey?
    private var layout: SunburstLayout?
    private var layoutSignature: [String] = []

    private static func signature(_ layout: SunburstLayout) -> [String] {
        ["\(layout.key.arenaID)|\(layout.key.zoomRoot)|\(layout.key.colorMode)|\(layout.key.showLogicalSizes)|\(layout.totalSize)"]
            + layout.rings.map { ring in ring.map { "\($0.id):\($0.size)" }.joined(separator: ",") }
    }

    private let titleField = NSTextField(labelWithString: "")
    private var titleText = ("", "")

    private var clock: Double = 0
    private var lastFrame = CACurrentMediaTime()
    private var rotation: Float = -0.35
    private var rise: Float = 0
    private var hovered = -1
    private var selectedRef: NodeRef?
    private var selectedIndex = -1
    private var hoverWedge = -1
    private var lift: Float = 0
    private var trackingArea: NSTrackingArea?
    private var isOnScreen = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metalView.colorPixelFormat = .bgra8Unorm_srgb
        metalView.depthStencilPixelFormat = .depth32Float
        metalView.sampleCount = 4
        metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        metalView.layer?.isOpaque = false
        metalView.autoresizingMask = [.width, .height]
        metalView.frame = bounds
        metalView.delegate = self
        metalView.preferredFramesPerSecond = 60
        addSubview(hubOrb.view)            // behind the cake
        addSubview(metalView)

        titleField.alignment = .center
        titleField.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingMiddle
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 4
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        titleField.shadow = shadow
        titleField.setAccessibilityElement(false)
        addSubview(titleField)

        guard let device = metalView.device else { return }
        queue = device.makeCommandQueue()
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "cakeVertex")
            d.fragmentFunction = library.makeFunction(name: "cakeFragment")
            d.colorAttachments[0].pixelFormat = metalView.colorPixelFormat
            d.depthAttachmentPixelFormat = metalView.depthStencilPixelFormat
            d.rasterSampleCount = metalView.sampleCount
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            NSLog("Sunburst 3D shader failed: \(error)")
        }
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: depth)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func stop() {
        metalView.isPaused = true
        metalView.delegate = nil
        hubOrb.view.isPaused = true
        hubOrb.view.delegate = nil
    }

    func setSelection(_ ref: NodeRef?) {
        guard ref != selectedRef else { return }
        selectedRef = ref
        refreshSelectedIndex()
        wake()
    }

    private func refreshSelectedIndex() {
        selectedIndex = selectedRef.flatMap { ref in wedges.firstIndex { $0.ref == ref } } ?? -1
    }

    func show(_ layout: SunburstLayout, title: String, total: String) {
        if (title, total) != titleText {
            titleText = (title, total)
            updateTitle()
        }
        // SwiftUI rebuilds the layout on every update; only rebuild the mesh when what it shows changed.
        let signature = Self.signature(layout)
        guard signature != layoutSignature else { return }
        layoutSignature = signature
        let reopened = layout.key.zoomRoot != layoutKey?.zoomRoot || layout.key.arenaID != layoutKey?.arenaID
        self.layout = layout
        layoutKey = layout.key
        let built = Cake.build(layout)
        wedges = built.wedges
        wedgeColors = built.colors
        refreshSelectedIndex()
        vertexCount = built.vertices.count
        vertexBuffer = built.vertices.withUnsafeBytes { bytes in
            metalView.device?.makeBuffer(bytes: bytes.baseAddress!, length: max(bytes.count, 16), options: .storageModeShared)
        }
        if hovered != -1 {
            hovered = -1
            let actions = actions
            DispatchQueue.main.async { actions?.hover(nil, nil) }           // not during a SwiftUI update
        }
        if reopened { rise = reduceMotion ? 1 : 0 }     // a new folder rises from the floor
        wake()
    }

    // MARK: Camera

    private static let elevation: Float = 0.92       // radians above the floor (~53°)
    private static let fov: Float = 30 * .pi / 180

    private func viewProjection(size: CGSize) -> simd_float4x4 { Self.viewProjection(size: size) }

    /// Where the hub sits on screen (points, top-left origin): its centre and its on-screen radius, so a view
    /// behind the chart (the orb that fills the hub) can line up with it.
    static func hubFrame(in size: CGSize) -> CGRect {
        func project(_ p: SIMD3<Float>) -> CGPoint {
            let clip = viewProjection(size: size) * SIMD4(p, 1)
            let ndc = SIMD2(clip.x, clip.y) / clip.w
            return CGPoint(x: CGFloat(ndc.x + 1) / 2 * size.width, y: CGFloat(1 - ndc.y) / 2 * size.height)
        }
        let centre = project(SIMD3(0, 0, Cake.hubHeight * 0.5))
        let edge = project(SIMD3(Cake.hubRadius, 0, Cake.hubHeight * 0.5))
        let radius = abs(edge.x - centre.x)
        return CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
    }

    private static func viewProjection(size: CGSize) -> simd_float4x4 {
        let aspect = Float(max(size.width, 1) / max(size.height, 1))
        let t = tan(fov / 2)
        // Far enough that the whole cake fits, across and up-down (tilted, it's shorter than it is wide).
        let distance = max(1.2 / (t * min(aspect, 1.4)), 1.16 / t)
        let eye = SIMD3<Float>(0, -distance * cos(elevation), distance * sin(elevation))
        let centre = SIMD3<Float>(0, 0.02, 0.08)
        return Self.perspective(fovy: fov, aspect: aspect, near: 0.1, far: 20) * Self.lookAt(eye: eye, centre: centre, up: SIMD3(0, 0, 1))
    }

    static func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovy / 2), x = y / aspect, z = far / (near - far)
        return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, z, -1), SIMD4(0, 0, z * near, 0)))
    }

    static func lookAt(eye: SIMD3<Float>, centre: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = normalize(centre - eye), s = normalize(cross(f, up)), u = cross(s, f)
        return simd_float4x4(columns: (
            SIMD4(s.x, u.x, -f.x, 0), SIMD4(s.y, u.y, -f.y, 0), SIMD4(s.z, u.z, -f.z, 0),
            SIMD4(-dot(s, eye), -dot(u, eye), dot(f, eye), 1)))
    }

    /// Where a world point lands in this view (points, top left origin).
    private func project(_ p: SIMD3<Float>) -> CGPoint {
        let clip = viewProjection(size: bounds.size) * SIMD4(p, 1)
        let ndc = SIMD2(clip.x, clip.y) / clip.w
        return CGPoint(x: CGFloat(ndc.x + 1) / 2 * bounds.width, y: CGFloat(1 - ndc.y) / 2 * bounds.height)
    }

    private func updateTitle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = .zero
        let text = NSMutableAttributedString(string: titleText.0 + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: paragraph, .shadow: shadow])
        text.append(NSAttributedString(string: titleText.1, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85), .paragraphStyle: paragraph, .shadow: shadow]))
        titleField.attributedStringValue = text
        placeTitle()
    }

    private func placeTitle() {
        // The hub orb sits in the hole at the middle of the rings, just inside its edge: an orb's bright rim is the
        // part that reads, so it has to stay visible (drawn larger, the wedges would hide it).
        let hub = Self.hubFrame(in: bounds.size)
        let side = hub.width * 1.2
        let orbFrame = CGRect(x: hub.midX - side / 2, y: hub.midY - side / 2, width: side, height: side).integral
        if hubOrb.view.frame != orbFrame { hubOrb.view.frame = orbFrame }
        let top = project(SIMD3(0, 0, Cake.hubHeight * max(rise, 0.01)))
        let width: CGFloat = 150, height: CGFloat = 36
        let frame = CGRect(x: top.x - width / 2, y: top.y - height / 2, width: width, height: height).integral
        if titleField.frame != frame { titleField.frame = frame }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeTitle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTitle()
    }

    // MARK: Picking

    /// The wedge (index into `wedges`), -2 for the hub, or nil, under a point: the pointer's ray meets
    /// each ring's top faces at their real heights, nearest first.
    private func pick(_ point: NSPoint) -> Int? {
        guard bounds.width > 0, bounds.height > 0, let layout else { return nil }
        let inverse = viewProjection(size: bounds.size).inverse
        let ndc = SIMD2(Float(point.x / bounds.width) * 2 - 1, 1 - Float(point.y / bounds.height) * 2)
        func unproject(_ z: Float) -> SIMD3<Float> {
            let p = inverse * SIMD4(ndc.x, ndc.y, z, 1)
            return SIMD3(p.x, p.y, p.z) / p.w
        }
        let near = unproject(0), far = unproject(1)
        // Into the cake's own frame (undo its turn).
        let c = cos(-rotation), s = sin(-rotation)
        func turn(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x * c - v.y * s, v.x * s + v.y * c, v.z) }
        let origin = turn(near), direction = turn(far - near)
        guard direction.z < 0 else { return nil }

        func hitPlane(_ h: Float) -> (t: Float, r: Float, angle: Float) {
            let t = (h - origin.z) / direction.z
            let p = origin + direction * t
            var a = atan2(p.x, p.y)
            if a < 0 { a += 2 * .pi }
            return (t, hypot(p.x, p.y), a)
        }

        var best: (t: Float, index: Int)?
        let hub = hitPlane(Cake.hubHeight * rise)
        if hub.r < Cake.hubRadius { best = (hub.t, -2) }

        var offset = 0
        for (depth, ring) in layout.rings.enumerated() where depth < SunburstLayout.maxRings {
            defer { offset += ring.count }
            // Try the tallest height a wedge in this ring can have, then check against that wedge's own height.
            for candidateHeight in [Cake.height(depth: depth)] {
                let first = hitPlane(candidateHeight * rise + lift)
                guard first.r >= Cake.inner(depth), first.r <= Cake.outer(depth) else { continue }
                guard let local = ring.firstIndex(where: { first.angle >= Float($0.startAngle) && first.angle <= Float($0.endAngle) }) else { continue }
                let index = wedgeIndex(of: ring[local])
                guard let index else { continue }
                let ownLift: Float = index == hovered ? lift : 0
                let own = hitPlane(Cake.height(depth: depth) * rise + ownLift)
                if own.r >= Cake.inner(depth), own.r <= Cake.outer(depth),
                   own.angle >= Float(ring[local].startAngle), own.angle <= Float(ring[local].endAngle),
                   own.t < (best?.t ?? .infinity) {
                    best = (own.t, index)
                }
                break
            }
        }
        return best?.index
    }

    private func wedgeIndex(of wedge: SunburstWedge) -> Int? {
        wedges.firstIndex { $0.id == wedge.id }
    }

    // MARK: Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = pick(convert(event.locationInWindow, from: nil))
        let index = (hit ?? -1) >= 0 ? hit! : -1
        if index != hovered {
            hovered = index
            actions?.hover(index >= 0 ? wedges[index] : nil, index >= 0 ? wedgeColors[index] : nil)
            wake()
        }
        let clickable = (index >= 0 && wedges[index].ref != nil) || (hit == -2 && canStepUp)
        (clickable ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        if hovered != -1 {
            hovered = -1
            actions?.hover(nil, nil)
            wake()
        }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {
        guard let hit = pick(convert(event.locationInWindow, from: nil)) else { return }
        if hit == -2 {
            if canStepUp { actions?.stepUp() }
        } else if hit >= 0 {
            // One click picks the wedge, a double click goes into it.
            if event.clickCount == 2 { actions?.open(wedges[hit]) } else { actions?.select(wedges[hit]) }
        }
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch event.keyCode {
        case 53: actions?.escape()                                           // Esc: clear the selection, then go up
        case 123 where plain, 126 where plain: actions?.move(-1)                         // ← ↑ : the previous (bigger) item
        case 124 where plain, 125 where plain: actions?.move(1)                          // → ↓ : the next item
        case 36 where plain, 76 where plain: actions?.openSelection()                    // Return: open the selected folder
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = pick(convert(event.locationInWindow, from: nil)), hit >= 0, let actions else { return nil }
        let wedge = wedges[hit]
        guard let ref = wedge.ref, !wedge.isVirtual else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(SunburstMenuItem("What Is This?") { actions.explain(ref) })
        menu.addItem(.separator())
        if wedge.isDirectory { menu.addItem(SunburstMenuItem("Zoom In") { actions.open(wedge) }) }
        let stage = SunburstMenuItem("Add to Review List") { actions.stage(ref) }
        stage.isEnabled = !actions.isSummary
        menu.addItem(stage)
        menu.addItem(SunburstMenuItem("Reveal in Finder") { actions.reveal(ref) })
        menu.addItem(SunburstMenuItem("Copy Path") { actions.copyPath(ref) })
        return menu
    }

    // MARK: Rendering

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { isOnScreen = false; metalView.isPaused = true; return }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        isOnScreen = window.occlusionState.contains(.visible)
        updateTitle()
        wake()
    }

    @objc private func occlusionChanged(_ note: Notification) {
        isOnScreen = window?.occlusionState.contains(.visible) ?? false
        wake()
    }

    /// 60 fps while something moves (rise, lift), 30 while it just turns, a still picture with Reduce Motion.
    private func wake() {
        if reduceMotion {
            rise = 1
            metalView.enableSetNeedsDisplay = true
            metalView.isPaused = true
            metalView.needsDisplay = true
            hubOrb.view.enableSetNeedsDisplay = true
            hubOrb.view.isPaused = true
            hubOrb.view.needsDisplay = true
            return
        }
        hubOrb.view.enableSetNeedsDisplay = false
        hubOrb.view.isPaused = !isOnScreen
        if metalView.isPaused && isOnScreen { lastFrame = CACurrentMediaTime() }
        metalView.isPaused = !isOnScreen
        metalView.preferredFramesPerSecond = 60
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { renderFrame() }
    }

    private func renderFrame() {
        guard let pipeline, let queue, let vertexBuffer, vertexCount > 0,
              let pass = metalView.currentRenderPassDescriptor, let drawable = metalView.currentDrawable,
              let commandBuffer = queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, now - lastFrame))
        lastFrame = now
        if !reduceMotion {
            clock += Double(dt)
            if hovered < 0 { rotation += dt * 0.05 }                       // turn slowly, hold still under the pointer
            rise += (1 - rise) * min(1, dt * 3.2)
            let targetLift: Float = hovered >= 0 ? 0.045 : 0
            lift += (targetLift - lift) * min(1, dt * 10)
            if hovered >= 0 { hoverWedge = hovered } else if lift < 0.002 { hoverWedge = -1 }
            let moving = abs(1 - rise) > 0.002 || abs(targetLift - lift) > 0.001
            let fps = moving ? 60 : 30
            if metalView.preferredFramesPerSecond != fps { metalView.preferredFramesPerSecond = fps }
        } else {
            hoverWedge = hovered
            lift = hovered >= 0 ? 0.045 : 0
        }
        placeTitle()

        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var u = SunburstUniforms(viewProjection: viewProjection(size: bounds.size), rotation: rotation, rise: rise,
                                 hovered: Float(hoverWedge), lift: lift, dark: dark ? 1 : 0, selected: Float(selectedIndex))
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<SunburstUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<SunburstUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct V { float4 position; float4 normal; float4 color; };
    struct U { float4x4 viewProjection; float rotation; float rise; float hovered; float lift; float dark; float selected; float p1; float p2; };
    struct Out { float4 position [[position]]; float3 normal; float3 color; float hot; float height; };

    vertex Out cakeVertex(uint id [[vertex_id]], const device V *vertices [[buffer(0)]], constant U &u [[buffer(1)]]) {
        V v = vertices[id];
        float3 p = v.position.xyz;
        p.z *= u.rise;
        float hot = (v.position.w == u.hovered && u.hovered >= 0.0) ? 1.0 : 0.0;
        float chosen = (v.position.w == u.selected && u.selected >= 0.0) ? 1.0 : 0.0;
        p.z += hot * u.lift + chosen * 0.03;
        float c = cos(u.rotation), s = sin(u.rotation);
        float3 q = float3(p.x * c - p.y * s, p.x * s + p.y * c, p.z);
        float3 n = v.normal.xyz;
        float3 nn = float3(n.x * c - n.y * s, n.x * s + n.y * c, n.z);
        Out o;
        o.position = u.viewProjection * float4(q, 1.0);
        o.normal = nn;
        o.color = v.color.rgb;
        o.hot = max(hot, chosen * 0.8);
        o.height = p.z;
        return o;
    }

    fragment float4 cakeFragment(Out in [[stage_in]], constant U &u [[buffer(1)]]) {
        float3 n = normalize(in.normal);
        float3 light = normalize(float3(-0.45, -0.55, 0.85));
        float diffuse = max(dot(n, light), 0.0);
        float top = step(0.9, n.z);
        // Tops catch the light; walls stay a little darker so the steps read.
        float shade = mix(0.58 + 0.42 * diffuse, 0.98 + 0.26 * diffuse, top);
        float3 col = in.color * shade;
        // Lighting dims colour; give a little saturation back so the neon fills still pop.
        float grey = dot(col, float3(0.30, 0.59, 0.11));
        col = mix(float3(grey), col, 1.22);
        col = mix(col, col * 1.35 + 0.04, in.hot);
        // A faint cool rim on the walls, for depth against the sky.
        col += (1.0 - top) * pow(1.0 - abs(n.z), 3.0) * 0.04 * float3(0.6, 0.75, 1.0);
        return float4(col, 1.0);
    }
    """
}

/// A menu item that runs a closure.
private final class SunburstMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}
