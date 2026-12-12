import AppKit
import MetalKit
import QuartzCore
import SectrCore
import SwiftUI

// MARK: - What the explorer shows

/// One child of the folder being explored: an orb of its own, and a coloured sector on the parent orb.
struct OrbExplorerItem: Equatable {
    enum Key: Hashable { case node(NodeRef), others }

    let key: Key
    let ref: NodeRef?
    let name: String
    let size: UInt64
    let share: Double
    let isDirectory: Bool
    let isVirtual: Bool
    /// Linear RGB for the renderer, and the same colour for the list swatch.
    let color: SIMD3<Float>
    /// For the hover card: items inside (a folder) or gathered ("N more"), last change, and flags.
    var itemCount: Int = 0
    var modified: Date? = nil
    var isCloud = false
    var isDevBloat = false
}

/// The folder being explored and its biggest children (the rest gathered into one "N more" item).
struct OrbExplorerFolder: Equatable {
    let ref: NodeRef
    let name: String
    let size: UInt64
    let children: [OrbExplorerItem]
    let isSummary: Bool

    static let maxChildren = 8
    /// Grey for "N more"; every other color comes from `FolderPalette` via `FolderColorKey`.
    static let othersColor: UInt32 = 0x9AA3B5

    @MainActor
    static func build(tree: FileTree, zoomRoot: NodeRef, colorMode: ChartColorMode, showLogicalSizes: Bool) -> OrbExplorerFolder {
        func sizeOf(_ ref: NodeRef) -> UInt64 { showLogicalSizes ? tree.logicalSize(of: ref) : tree.allocatedSize(of: ref) }
        let kids = tree.children(of: zoomRoot)
            .map { (ref: $0, size: sizeOf($0)) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        let total = Double(max(1, kids.reduce(UInt64(0)) { $0 &+ $1.size }))
        let shown = kids.count > maxChildren + 1 ? Array(kids.prefix(maxChildren)) : kids
        let colorKey = FolderColorKey.shared(for: tree)
        var items: [OrbExplorerItem] = shown.enumerated().map { index, kid in
            let node = tree.node(at: kid.ref)
            let share = Double(kid.size) / total
            let color: SIMD3<Float>
            switch colorMode {
            case .age, .status:      // these modes carry meaning: use the charts' own colours
                color = linearRGB(ChartPalette.color(depth: 0, siblingIndex: index, mode: colorMode,
                                                     flags: node?.flags ?? [], modTime: node?.modTime ?? 0, isOther: false))
            case .folders:
                // The shared calm palette, from the item's place in the whole scan, so it keeps its color at any zoom.
                let swatch = colorKey.swatch(of: kid.ref).linear
                color = SIMD3(Float(swatch.red), Float(swatch.green), Float(swatch.blue))
            }
            return OrbExplorerItem(key: .node(kid.ref), ref: kid.ref, name: tree.name(of: kid.ref), size: kid.size, share: share,
                                   isDirectory: node?.isDirectory ?? false, isVirtual: node?.isVirtual ?? false, color: color,
                                   itemCount: Int(node?.descendantCount ?? 0),
                                   modified: (node?.modTime ?? 0) > 0 ? Date(timeIntervalSince1970: TimeInterval(node?.modTime ?? 0)) : nil,
                                   isCloud: node.map { $0.isDataless || $0.isDatalessDir } ?? false,
                                   isDevBloat: node?.isDevBloat ?? false)
        }
        if shown.count < kids.count {
            let rest = kids.dropFirst(shown.count)
            let size = rest.reduce(UInt64(0)) { $0 &+ $1.size }
            items.append(OrbExplorerItem(key: .others, ref: nil, name: "\(rest.count) more", size: size, share: Double(size) / total,
                                         isDirectory: false, isVirtual: true, color: linearRGB(othersColor), itemCount: rest.count))
        }
        return OrbExplorerFolder(ref: zoomRoot, name: tree.name(of: zoomRoot), size: sizeOf(zoomRoot), children: items,
                                 isSummary: tree.metadata.isSummary)
    }

    static func linearRGB(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)).map { linear($0 / 255) }
    }

    @MainActor
    static func linearRGB(_ color: Color) -> SIMD3<Float> {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        return SIMD3(linear(Float(c.redComponent)), linear(Float(c.greenComponent)), linear(Float(c.blueComponent)))
    }

    static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
}

private extension SIMD3 where Scalar == Float {
    func map(_ f: (Float) -> Float) -> SIMD3<Float> { SIMD3(f(x), f(y), f(z)) }
}

// MARK: - SwiftUI

/// The Storage tab's orb chart: the folder is a big orb whose coloured sectors are its children; each child
/// also buds out as its own orb around it. Click an orb to select it, double-click to open it; Esc or Cmd-Up goes back.
struct OrbExplorerView: View {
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
    /// Whether the folder has a parent to go back up to.
    var canStepUp = false
    /// The item picked with a single click; it gets a ring.
    var selectedRef: NodeRef? = nil
    /// Arrow keys (step, the refs the chart shows) and Return.
    var onMove: (Int, [NodeRef]) -> Void = { _, _ in }
    var onOpenSelection: () -> Void = {}

    var body: some View {
        let folder = OrbExplorerFolder.build(tree: tree, zoomRoot: zoomRoot, colorMode: colorMode, showLogicalSizes: showLogicalSizes)
        OrbExplorerRepresentable(
            folder: folder,
            actions: OrbExplorerActions(
                open: { item in
                    guard let ref = item.ref else { return }
                    if item.isDirectory { onDrillDown(ref) } else { onSelect(ref) }
                },
                select: { item in
                    if let ref = item.ref { onSelect(ref) }
                },
                stepUp: onStepUp,
                escape: onEscape,
                move: { onMove($0, folder.children.compactMap(\.ref)) },
                openSelection: onOpenSelection,
                stage: onStage,
                explain: onExplain,
                reveal: { FileActions.revealInFinder(path: tree.fullDiskPath(for: $0)) },
                copyPath: { FileActions.copyToPasteboard(tree.displayPath(for: $0)) }
            ),
            canStepUp: canStepUp,
            selectedRef: selectedRef
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(folder.name), \(SizeFormatter.string(fromBytes: folder.size))")
        .accessibilityChildren {
            ChartAccessibleItems(
                title: "\(folder.name), \(SizeFormatter.string(fromBytes: folder.size))",
                items: folder.children.compactMap { item in
                    item.ref.map { ChartItem(ref: $0, name: item.name, size: item.size, share: item.share, isDirectory: item.isDirectory) }
                },
                canStepUp: canStepUp, onSelect: onSelect, onOpen: onDrillDown, onStepUp: onStepUp)
        }
    }
}

struct OrbExplorerActions {
    /// Double click, Zoom In: go into a folder.
    let open: (OrbExplorerItem) -> Void
    /// Single click: pick the item without moving.
    let select: (OrbExplorerItem) -> Void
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
}

// MARK: - Hover card

/// The glass card that follows the pointer over an orb or a sector: what it is, how big, how recent.
struct OrbHoverCard: View {
    let item: OrbExplorerItem
    let isSummary: Bool
    /// Shown for a sector of the centre orb, where a click goes back up instead of opening the item.
    var hintOverride: String? = nil
    /// The usage hint fades away once you've seen it a few times.
    @AppStorage("sectr.hoverHintsSeen") private var hintsSeen = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(.sRGBLinear, red: Double(item.color.x), green: Double(item.color.y), blue: Double(item.color.z)))
                    .frame(width: 9, height: 9)
                Text(item.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("\(SizeFormatter.string(fromBytes: item.size)) · \(percent) of this folder")
                .font(.callout.monospacedDigit())
            if let details {
                Text(details)
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
            }
            if item.isCloud || item.isDevBloat {
                HStack(spacing: 10) {
                    if item.isCloud { Label("In iCloud", systemImage: "icloud") }
                    if item.isDevBloat { Label("Dev & AI Bloat", systemImage: "hammer") }
                }
                .font(.sectrCaption)
                .foregroundStyle(.secondary)
            }
            if let hint, hintsSeen < 30 {
                Text(hint)
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                    .onAppear { hintsSeen += 1 }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: 300, alignment: .leading)
        .fixedSize()
        .sectrGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(1)
    }

    private var percent: String {
        item.share < 0.01 ? "< 1 %" : "\(Int((item.share * 100).rounded())) %"
    }

    private var details: String? {
        if item.key == .others {
            return "\(item.itemCount.formatted()) smaller items, listed beside the chart"
        }
        var parts: [String] = [item.isDirectory ? "Folder" : "File"]
        if item.isDirectory && item.itemCount > 0 {
            parts.append("\(item.itemCount.formatted()) item\(item.itemCount == 1 ? "" : "s")")
        }
        if let modified = item.modified {
            parts.append("changed \(modified.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }

    private var hint: String? {
        if let hintOverride { return hintOverride }
        guard item.key != .others else { return nil }
        return item.isDirectory ? "Click to select · Double-click to open · Right-click: What Is This?" : "Click to select · Right-click: What Is This?"
    }
}

/// Hosts the hover card above the orbs without ever taking the mouse.
private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct OrbExplorerRepresentable: NSViewRepresentable {
    let folder: OrbExplorerFolder
    let actions: OrbExplorerActions
    let canStepUp: Bool
    let selectedRef: NodeRef?

    func makeNSView(context: Context) -> OrbExplorerNSView { OrbExplorerNSView() }

    func updateNSView(_ view: OrbExplorerNSView, context: Context) {
        view.actions = actions
        view.canStepUp = canStepUp
        view.setSelection(selectedRef)
        view.show(folder)
    }

    static func dismantleNSView(_ view: OrbExplorerNSView, coordinator: ()) { view.stop() }
}

// MARK: - The view: layout, animation, interaction

/// One orb on stage, with springs toward its target position, size and visibility.
@MainActor
private final class StageOrb {
    enum Role { case parent, child, leaving }

    var role: Role
    var item: OrbExplorerItem?
    var key: OrbExplorerItem.Key
    var index = 0
    var x: Float = 0, y: Float = 0, r: Float = 0
    var vx: Float = 0, vy: Float = 0, vr: Float = 0
    var tx: Float = 0, ty: Float = 0, tr: Float = 0
    var alpha: Float = 0, targetAlpha: Float = 1
    var gather: Float = 0, targetGather: Float = 0
    var delay: Float = 0
    let seed = SIMD3<Float>(.random(in: 0...40), .random(in: 0...40), .random(in: 0...40))
    let phase = Float.random(in: 0..<15)
    let spinStart = Float.random(in: 0..<6)
    var spin: Float = 0
    /// A few points of slow, per-orb drift, on screen only (layout and springs don't see it).
    var dx: Float = 0, dy: Float = 0
    var sx: Float { x + dx }
    var sy: Float { y + dy }
    /// The side its label sits on, kept while it stays clear so drifting doesn't flip it.
    var labelSide = -1
    let label = CATextLayer()
    /// The label's text aligned left, centred and right, and its size.
    var labelText: [NSAttributedString] = []
    var labelSize = CGSize.zero
    /// Which of `labelText` the layer shows now (-1: none yet), so it is set only when it changes.
    var shownLabel = -1

    init(role: Role, key: OrbExplorerItem.Key, item: OrbExplorerItem?) {
        self.role = role
        self.key = key
        self.item = item
        label.alignmentMode = .center
        label.isWrapped = false
        label.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull()]
    }

    var isSettled: Bool {
        delay <= 0 && abs(tx - x) < 0.3 && abs(ty - y) < 0.3 && abs(tr - r) < 0.3 && abs(targetAlpha - alpha) < 0.01
            && abs(targetGather - gather) < 0.01
    }

    func step(_ dt: Float) {
        if delay > 0 { delay -= dt; return }
        func spring(_ v: inout Float, _ p: inout Float, _ target: Float, _ k: Float, _ d: Float) {
            v += (k * (target - p) - d * v) * dt
            p += v * dt
        }
        spring(&vx, &x, tx, 120, 18)
        spring(&vy, &y, ty, 120, 18)
        spring(&vr, &r, tr, 90, 15)
        alpha += (targetAlpha - alpha) * min(1, dt * 6)
        gather += (targetGather - gather) * min(1, dt * 5)
    }

    func snap() {
        delay = 0; x = tx; y = ty; r = tr; vx = 0; vy = 0; vr = 0; alpha = targetAlpha; gather = targetGather
    }
}

@MainActor
final class OrbExplorerNSView: NSView, MTKViewDelegate {
    var actions: OrbExplorerActions?
    /// Whether clicking the centre orb can go back up (not at the top of the scan).
    var canStepUp = false

    private let metalView = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    private let labelLayer = CALayer()
    /// A ring of arcs around the centre orb, one per child, as long as its share: the folder's makeup at a glance.
    private let compositionLayer = CALayer()
    private var compositionArcs: [(layer: CAShapeLayer, from: Float, to: Float)] = []
    private var compositionColors: [NSColor] = []
    /// The ring's extras: a faint track, a dotted outer ring turning the other way, and a comet circling the track.
    private let trackLayer = CAShapeLayer()
    private let tickLayer = CAShapeLayer()
    private let cometLayer = CAShapeLayer()
    /// How far the ring has turned (radians) and how much of it has drawn in (0...1) since the folder opened.
    private var ringPhase: Double = 0
    private var ringIntro: Double = 0
    /// A steady ring around the selected child orb.
    private let ringLayer = CAShapeLayer()
    private var selectedRef: NodeRef?
    private var renderer: OrbFieldRenderer?
    private var folder: OrbExplorerFolder?
    private var parent: StageOrb?
    private var children: [StageOrb] = []
    private var leaving: [StageOrb] = []
    private var hot = -1
    private var clock: Double = 0
    private var lastFrame = CACurrentMediaTime()
    private var isOnScreen = false
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var trackingArea: NSTrackingArea?
    /// The glass hover card, its target, and the pending show (it waits a moment so passing over orbs stays quiet).
    private var card: PassthroughHostingView<AnyView>?
    private var cardIndex = -1
    /// Whether the card describes a sector of the centre orb (its hint differs).
    private var cardOnSector = false
    private var cardShowTask: Task<Void, Never>?
    private var lastPointer = NSPoint.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metalView.colorPixelFormat = .bgra8Unorm_srgb
        metalView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        metalView.layer?.isOpaque = false
        metalView.autoresizingMask = [.width, .height]
        metalView.frame = bounds
        metalView.delegate = self
        if let device = metalView.device { renderer = OrbFieldRenderer(device: device, pixelFormat: metalView.colorPixelFormat) }
        addSubview(metalView)
        compositionLayer.actions = ["sublayers": NSNull()]
        layer?.addSublayer(compositionLayer)
        layer?.addSublayer(labelLayer)
        ringLayer.fillColor = nil
        ringLayer.strokeColor = NSColor.white.cgColor
        ringLayer.lineWidth = 2.5
        ringLayer.shadowColor = NSColor.black.cgColor
        ringLayer.shadowOpacity = 0.6
        ringLayer.shadowRadius = 2
        ringLayer.shadowOffset = .zero
        ringLayer.isHidden = true
        ringLayer.actions = ["path": NSNull(), "hidden": NSNull(), "position": NSNull()]
        layer?.addSublayer(ringLayer)
        labelLayer.actions = ["sublayers": NSNull()]
        configureFrameRate(animating: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func setSelection(_ ref: NodeRef?) {
        guard ref != selectedRef else { return }
        selectedRef = ref
        wake()
    }

    func stop() {
        metalView.isPaused = true
        metalView.delegate = nil
    }

    // MARK: Folder changes

    func show(_ next: OrbExplorerFolder) {
        guard next != folder else { return }
        let previous = folder
        folder = next
        let center = stageCenter
        let oldParent = parent

        if let previous, previous.ref == next.ref, parent != nil, Self.onlySmallChanges(from: previous, to: next) {
            // Same folder, sizes moved a little (live file changes): keep every orb where it is, update the numbers.
            for orb in children { if let item = next.children.first(where: { $0.key == orb.key }) { orb.item = item } }
            refreshLabelText()
            wake()
            return
        } else if let previous, previous.ref == next.ref, let oldParent {
            // Same folder, new sizes or colours: keep the orbs that are still there.
            oldParent.item = nil
            layOut(keeping: oldParent)
        } else if let promoted = children.first(where: { $0.key == .node(next.ref) }) {
            // Opened a child: it becomes the parent; the rest fall back into the old parent and fade.
            for orb in children where orb !== promoted { retire(orb, into: oldParent.map { ($0.tx, $0.ty) }) }
            if let oldParent { retire(oldParent, into: nil) }
            children.removeAll()
            promoted.role = .parent
            layOut(keeping: promoted)
        } else if let previous, next.children.contains(where: { $0.key == .node(previous.ref) }), let oldParent {
            // Went up: the old parent shrinks back into its slot as a child of the new folder.
            for orb in children { retire(orb, into: (oldParent.tx, oldParent.ty)) }
            children = [oldParent]
            oldParent.role = .child
            let fresh = StageOrb(role: .parent, key: .node(next.ref), item: nil)
            fresh.x = center.x; fresh.y = center.y; fresh.r = 10; fresh.gather = 0.8
            layOut(keeping: fresh)
        } else {
            // Somewhere else entirely: let everything go and grow the new folder in place.
            for orb in children { retire(orb, into: nil) }
            if let oldParent { retire(oldParent, into: nil) }
            children.removeAll()
            let fresh = StageOrb(role: .parent, key: .node(next.ref), item: nil)
            fresh.x = center.x; fresh.y = center.y; fresh.r = 10; fresh.gather = 0.8
            layOut(keeping: fresh)
        }
        hot = -1
        hideCard()
        rebuildLabels()
        rebuildComposition()
        wake()
    }

    /// Same children in the same order, each within 5 % of its old size, same colours.
    private static func onlySmallChanges(from old: OrbExplorerFolder, to new: OrbExplorerFolder) -> Bool {
        guard old.children.count == new.children.count else { return false }
        return zip(old.children, new.children).allSatisfy { a, b in
            a.key == b.key && a.color == b.color && abs(Double(a.size) - Double(b.size)) <= max(Double(a.size) * 0.05, 1)
        }
    }

    private func retire(_ orb: StageOrb, into point: (Float, Float)?) {
        orb.role = .leaving
        if let point { orb.tx = point.0; orb.ty = point.1 }
        orb.tr = 0
        orb.targetAlpha = 0
        orb.targetGather = 0.9
        leaving.append(orb)
    }

    private var stageCenter: (x: Float, y: Float) { (Float(bounds.midX), Float(bounds.midY)) }

    /// Puts `newParent` in the middle and the folder's children around it, all the way round, balanced:
    /// the biggest children go roughly opposite each other, then the gaps are evened out so nothing overlaps.
    private func layOut(keeping newParent: StageOrb) {
        guard let folder else { return }
        let w = Float(bounds.width), h = Float(bounds.height)
        guard w > 40, h > 40 else { parent = newParent; return }
        let center = stageCenter
        let items = folder.children
        let placement = OrbLayout.place(sizes: items.map { Float($0.size) }, width: w, height: h)
        let big = placement.parentRadius
        parent = newParent
        newParent.role = .parent
        newParent.key = .node(folder.ref)
        newParent.tx = center.x; newParent.ty = center.y; newParent.tr = big
        newParent.targetAlpha = 1; newParent.targetGather = 0

        var next: [StageOrb] = []
        for (i, item) in items.enumerated() {
            let slot = placement.children[i]
            let a = atan2(slot.y, slot.x)
            let target = (x: center.x + slot.x, y: center.y + slot.y)
            let r = slot.radius
            let orb: StageOrb
            if let existing = children.first(where: { $0.key == item.key }) {
                orb = existing
            } else {
                orb = StageOrb(role: .child, key: item.key, item: item)
                // buds out of the parent on the side it is heading for
                orb.x = center.x + cos(a) * big * 0.55; orb.y = center.y + sin(a) * big * 0.55
                orb.r = 4; orb.alpha = 0; orb.gather = 0.9
                orb.delay = 0.3 + Float(next.count) * 0.07
            }
            orb.role = .child
            orb.item = item
            orb.index = i
            orb.tx = target.x; orb.ty = target.y; orb.tr = r
            orb.targetAlpha = 1; orb.targetGather = 0
            next.append(orb)
        }
        for orb in children where !next.contains(where: { $0 === orb }) { retire(orb, into: (center.x, center.y)) }
        children = next
        if reduceMotion { ([newParent] + children).forEach { $0.snap() } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        labelLayer.frame = bounds
        compositionLayer.frame = bounds
        if let parent { layOut(keeping: parent); rebuildLabels() }
        wake()
    }

    // MARK: Labels

    private func rebuildLabels() {
        labelLayer.sublayers = nil
        for orb in ([parent].compactMap { $0 } + children) { labelLayer.addSublayer(orb.label) }
        refreshLabelText()
    }

    private func refreshLabelText() {
        let scale = window?.backingScaleFactor ?? 2
        // resolve the label colours for the current light/dark appearance (layers don't re-resolve dynamic colours)
        var primary = NSColor.black, secondary = NSColor.darkGray, halo = NSColor.white
        effectiveAppearance.performAsCurrentDrawingAppearance {
            primary = NSColor.labelColor.usingColorSpace(.sRGB) ?? .black
            secondary = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? .darkGray
            halo = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .white
        }
        do {
            func fill(_ orb: StageOrb, _ title: String, _ detail: String, big: Bool) {
                orb.labelText = [NSTextAlignment.left, .center, .right].map {
                    Self.text(title, detail, big: big, alignment: $0, primary: primary, secondary: secondary)
                }
                let measured = orb.labelText[1].boundingRect(with: CGSize(width: 220, height: 80), options: [.usesLineFragmentOrigin])
                orb.labelSize = CGSize(width: min(220, ceil(measured.width) + 4), height: ceil(measured.height) + 2)
                orb.label.string = orb.labelText[1]
                orb.shownLabel = 1
                orb.label.contentsScale = scale
            }
            if let parent, let folder {
                fill(parent, folder.name, SizeFormatter.string(fromBytes: folder.size), big: true)
                // the folder's name sits in the middle of its orb, with a soft halo so the dots behind don't fight it
                parent.label.shadowColor = halo.cgColor
                parent.label.shadowOpacity = 1
                parent.label.shadowRadius = 4
                parent.label.shadowOffset = .zero
            }
            for orb in children {
                guard let item = orb.item else { continue }
                fill(orb, item.name, "\(SizeFormatter.string(fromBytes: item.size)) · \(Int((item.share * 100).rounded())) %", big: false)
            }
        }
    }

    private static func text(_ title: String, _ detail: String, big: Bool, alignment: NSTextAlignment,
                             primary: NSColor, secondary: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingMiddle
        let out = NSMutableAttributedString(string: title + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: big ? 14 : 12, weight: .semibold), .foregroundColor: primary, .paragraphStyle: paragraph])
        out.append(NSAttributedString(string: detail, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: big ? 12 : 11, weight: .regular), .foregroundColor: secondary,
            .paragraphStyle: paragraph]))
        return out
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshLabelText()
    }

    /// The ring around the selected child orb, following it as it drifts.
    private func rebuildComposition() {
        compositionLayer.sublayers = nil
        compositionArcs = []
        compositionColors = []
        ringIntro = reduceMotion ? 1 : 0
        guard let folder else { return }
        let none: [String: CAAction] = ["path": NSNull(), "hidden": NSNull(), "opacity": NSNull(), "lineWidth": NSNull(),
                                        "position": NSNull(), "lineDashPhase": NSNull(), "shadowOpacity": NSNull()]

        trackLayer.fillColor = nil
        trackLayer.strokeColor = NSColor.white.withAlphaComponent(0.10).cgColor
        trackLayer.lineWidth = 1
        trackLayer.actions = none
        compositionLayer.addSublayer(trackLayer)

        tickLayer.fillColor = nil
        tickLayer.strokeColor = NSColor.white.withAlphaComponent(0.32).cgColor
        tickLayer.lineWidth = 2.5
        tickLayer.lineCap = .round
        tickLayer.lineDashPattern = [0.1, 9]
        tickLayer.actions = none
        compositionLayer.addSublayer(tickLayer)

        let total = Float(max(1, folder.children.reduce(UInt64(0)) { $0 &+ $1.size }))
        func encode(_ v: Float) -> CGFloat { CGFloat(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) }
        var cursor: Float = 0
        for item in folder.children {
            let span = Float(item.size) / total
            let arc = CAShapeLayer()
            arc.fillColor = nil
            arc.lineCap = .round
            arc.lineWidth = 6
            let color = NSColor(srgbRed: encode(item.color.x), green: encode(item.color.y), blue: encode(item.color.z), alpha: 1)
            arc.strokeColor = color.cgColor
            compositionColors.append(color)
            // A soft glow in the arc's own color, so the ring reads as light, not paint.
            arc.shadowColor = color.cgColor
            arc.shadowRadius = 7
            arc.shadowOpacity = 0.9
            arc.shadowOffset = .zero
            arc.actions = none
            compositionLayer.addSublayer(arc)
            compositionArcs.append((arc, cursor, cursor + span))
            cursor += span
        }

        cometLayer.path = CGPath(ellipseIn: CGRect(x: -3.5, y: -3.5, width: 7, height: 7), transform: nil)
        cometLayer.fillColor = NSColor.white.cgColor
        cometLayer.shadowColor = NSColor.white.cgColor
        cometLayer.shadowRadius = 6
        cometLayer.shadowOpacity = 1
        cometLayer.shadowOffset = .zero
        cometLayer.actions = none
        compositionLayer.addSublayer(cometLayer)
    }

    /// Keeps the ring around the centre orb, following it as it breathes and settles.
    private func placeComposition() {
        guard let parent, parent.alpha > 0.05, !compositionArcs.isEmpty else {
            compositionLayer.isHidden = true
            return
        }
        compositionLayer.isHidden = false
        let radius = CGFloat(parent.r) + 24, cx = CGFloat(parent.sx), cy = CGFloat(parent.sy)
        let fade = Float(parent.alpha)
        // The ring is the glowing part: a strong halo in each arc's own color, in Light as well as Dark (the orbs
        // themselves stay crisp in Light; only the ring glows).
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let glow: Float = dark ? 1.0 : 0.85, glowRadius: CGFloat = dark ? 11 : 10
        let ink = dark ? NSColor.white : NSColor(srgbRed: 0.12, green: 0.2, blue: 0.4, alpha: 1)
        trackLayer.strokeColor = ink.withAlphaComponent(dark ? 0.10 : 0.16).cgColor
        tickLayer.strokeColor = ink.withAlphaComponent(dark ? 0.32 : 0.34).cgColor
        cometLayer.fillColor = ink.cgColor
        cometLayer.shadowColor = (dark ? ink : NSColor(srgbRed: 0.1, green: 0.55, blue: 1, alpha: 1)).cgColor
        cometLayer.shadowRadius = 8

        func circle(_ r: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2), transform: nil)
        }
        trackLayer.path = circle(radius)
        trackLayer.opacity = fade
        tickLayer.path = circle(radius + 15)
        tickLayer.lineDashPhase = CGFloat(-ringPhase * 9 * Double(radius))     // turns the other way
        tickLayer.opacity = fade * Float(ringIntro)

        for (index, arc) in compositionArcs.enumerated() {
            let gap = min(0.012, (arc.to - arc.from) * 0.3)
            let a0 = Double(arc.from + gap / 2) * 2 * .pi + ringPhase
            var a1 = Double(arc.to - gap / 2) * 2 * .pi + ringPhase
            // Draw in: each arc grows in turn, clockwise from the top.
            let drawn = max(0, min(1, ringIntro * 1.8 - Double(index) * 0.12))
            a1 = a0 + (a1 - a0) * drawn
            guard a1 > a0 + 0.001 else { arc.layer.isHidden = true; continue }
            arc.layer.isHidden = false
            let path = CGMutablePath()
            let steps = max(2, Int((a1 - a0) / (2 * .pi / 180)))
            for step in 0 ... steps {
                let phi = a0 + (a1 - a0) * Double(step) / Double(steps)        // 0 at the top, clockwise
                let point = CGPoint(x: cx + radius * CGFloat(sin(phi)), y: cy - radius * CGFloat(cos(phi)))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            arc.layer.path = path
            // Deeper arcs on a light window, so they hold against the pale sky.
            let base = compositionColors[index]
            let shown = dark ? base : (base.blended(withFraction: 0.35, of: .black) ?? base)
            arc.layer.strokeColor = shown.cgColor
            arc.layer.shadowColor = base.cgColor          // the halo is the bright neon color, even when the stroke is deeper
            let isHot = hot == index
            arc.layer.lineWidth = isHot ? 11 : 6
            arc.layer.shadowOpacity = isHot ? min(1, glow + 0.1) : glow
            arc.layer.shadowRadius = isHot ? glowRadius + 6 : glowRadius
            arc.layer.opacity = fade * ((hot >= 0 && !isHot) ? 0.45 : 1)
        }

        // A comet circles the track once in about nine seconds.
        if reduceMotion {
            cometLayer.isHidden = true
        } else {
            let phi = ringPhase * 7
            cometLayer.isHidden = false
            cometLayer.position = CGPoint(x: cx + radius * CGFloat(sin(phi)), y: cy - radius * CGFloat(cos(phi)))
            cometLayer.opacity = fade * Float(ringIntro)
        }
    }

    private func placeRing() {
        guard let selectedRef,
              let orb = children.first(where: { $0.item?.ref == selectedRef && $0.delay <= 0 && $0.alpha > 0.3 }) else {
            ringLayer.isHidden = true
            return
        }
        let radius = CGFloat(orb.r) + 5
        ringLayer.path = CGPath(ellipseIn: CGRect(x: CGFloat(orb.sx) - radius, y: CGFloat(orb.sy) - radius,
                                                  width: radius * 2, height: radius * 2), transform: nil)
        ringLayer.opacity = Float(min(1, orb.alpha))
        ringLayer.isHidden = false
    }

    /// Puts each label beside its orb where it touches no orb, no other label and stays in view: the side facing
    /// away from the parent first, then the others. The folder's own name sits in the middle of its orb.
    private func placeLabels() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        placeRing()
        placeComposition()
        let view = bounds.insetBy(dx: 4, dy: 4)
        let center = stageCenter
        var circles: [(CGPoint, CGFloat)] = []
        if let parent { circles.append((CGPoint(x: CGFloat(parent.sx), y: CGFloat(parent.sy)), CGFloat(parent.r) + 4)) }
        for orb in children where orb.delay <= 0 { circles.append((CGPoint(x: CGFloat(orb.sx), y: CGFloat(orb.sy)), CGFloat(orb.r) + 4)) }
        var taken: [CGRect] = []

        if let parent {
            let size = parent.labelSize
            let frame = CGRect(x: CGFloat(parent.sx) - size.width / 2, y: CGFloat(parent.sy) - size.height / 2, width: size.width, height: size.height)
            parent.label.frame = frame
            parent.label.opacity = parent.alpha > 0.5 ? 1 : parent.alpha
            taken.append(frame)
        }

        func intersects(_ rect: CGRect, circle: (CGPoint, CGFloat)) -> Bool {
            let nx = min(max(circle.0.x, rect.minX), rect.maxX), ny = min(max(circle.0.y, rect.minY), rect.maxY)
            return hypot(circle.0.x - nx, circle.0.y - ny) < circle.1
        }

        enum Side { case right, left, above, below }
        for orb in children.sorted(by: { $0.r > $1.r }) {
            guard !orb.labelText.isEmpty else { continue }
            let c = CGPoint(x: CGFloat(orb.sx), y: CGFloat(orb.sy)), r = CGFloat(orb.r), size = orb.labelSize
            let dx = c.x - CGFloat(center.x), dy = c.y - CGFloat(center.y)
            let outward: Side = abs(dx) > abs(dy) * 0.8 ? (dx > 0 ? .right : .left) : (dy > 0 ? .below : .above)
            let order: [Side] = {
                switch outward {
                case .right: return [.right, dy > 0 ? .below : .above, dy > 0 ? .above : .below, .left]
                case .left: return [.left, dy > 0 ? .below : .above, dy > 0 ? .above : .below, .right]
                case .above: return [.above, dx > 0 ? .right : .left, dx > 0 ? .left : .right, .below]
                case .below: return [.below, dx > 0 ? .right : .left, dx > 0 ? .left : .right, .above]
                }
            }()
            func frame(_ side: Side) -> CGRect {
                switch side {
                case .right: return CGRect(x: c.x + r + 8, y: c.y - size.height / 2, width: size.width, height: size.height)
                case .left: return CGRect(x: c.x - r - 8 - size.width, y: c.y - size.height / 2, width: size.width, height: size.height)
                case .above: return CGRect(x: c.x - size.width / 2, y: c.y - r - 6 - size.height, width: size.width, height: size.height)
                case .below: return CGRect(x: c.x - size.width / 2, y: c.y + r + 6, width: size.width, height: size.height)
                }
            }
            func isClear(_ side: Side) -> Bool {
                let f = frame(side)
                return view.contains(f) && !taken.contains(where: { $0.intersects(f) })
                    && !circles.contains(where: { !($0.0 == c) && intersects(f, circle: $0) })
            }
            let sides: [Side] = [.right, .left, .above, .below]
            var chosen = order[0]
            if orb.labelSide >= 0, isClear(sides[orb.labelSide]) {
                chosen = sides[orb.labelSide]                              // keep it where it was
            } else {
                for side in order where isClear(side) { chosen = side; break }
            }
            orb.labelSide = sides.firstIndex(of: chosen) ?? -1
            let f = frame(chosen)
            let wanted = chosen == .right ? 0 : chosen == .left ? 2 : 1
            if orb.shownLabel != wanted { orb.label.string = orb.labelText[wanted]; orb.shownLabel = wanted }
            orb.label.frame = f
            orb.label.opacity = orb.delay > 0 ? 0 : min(1, orb.alpha) * (hot >= 0 && hot != orb.index ? 0.5 : 1)
            taken.append(f)
        }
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

    /// The child under a point: its own orb, or its sector on the parent (undoing the parent's tilt and turn).
    private func hit(_ point: NSPoint) -> Int? {
        let px = Float(point.x), py = Float(point.y)
        for orb in children.reversed() where orb.delay <= 0 && orb.alpha > 0.5 {
            if hypot(px - orb.sx, py - orb.sy) < orb.r * 0.95 { return orb.index }
        }
        guard let parent, let folder, parent.alpha > 0.5 else { return nil }
        let dx = (px - parent.sx) / parent.r, dz = -(py - parent.sy) / parent.r
        let rr = dx * dx + dz * dz
        guard rr < 0.95 else { return nil }
        var v = SIMD3<Float>(dx, -sqrt(1 - rr), dz)
        let c1 = cos(Float(-0.38)), s1 = sin(Float(-0.38))
        v = SIMD3(v.x, v.y * c1 - v.z * s1, v.y * s1 + v.z * c1)
        let c2 = cos(-parent.spin), s2 = sin(-parent.spin)
        v = SIMD3(v.x * c2 - v.y * s2, v.x * s2 + v.y * c2, v.z)
        var f = atan2(v.y, v.x) / (2 * .pi)
        if f < 0 { f += 1 }
        let total = Float(folder.children.reduce(UInt64(0)) { $0 &+ $1.size })
        var acc: Float = 0
        for (i, item) in folder.children.enumerated() {
            acc += Float(item.size) / max(total, 1)
            if f < acc { return i }
        }
        return nil
    }

    private func item(at index: Int?) -> OrbExplorerItem? {
        guard let index, let folder, folder.children.indices.contains(index) else { return nil }
        return folder.children[index]
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        lastPointer = point
        let index = hit(point) ?? -1
        if index != hot { hot = index; wake() }
        let item = item(at: index)
        let clickable = childOrb(at: point).map { self.item(at: $0)?.ref != nil } ?? (isOnParent(point) && canStepUp)
        (clickable ? NSCursor.pointingHand : NSCursor.arrow).set()
        updateCard()
    }

    override func mouseExited(with event: NSEvent) {
        if hot != -1 { hot = -1; wake() }
        NSCursor.arrow.set()
        hideCard()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        hideCard()
    }

    // MARK: Hover card

    /// Shows the card for the orb under the pointer (after a short pause), swaps it when the pointer
    /// moves to another orb, and keeps it beside the pointer.
    private func updateCard() {
        guard hot >= 0, let item = item(at: hot) else { hideCard(); return }
        let onSector = childOrb(at: lastPointer) == nil
        if cardIndex == hot, let card, card.alphaValue > 0 {
            if onSector != cardOnSector { fillCard(with: item, index: hot) } else { positionCard() }
            return
        }
        if card?.alphaValue ?? 0 > 0 {
            // Already showing another orb's card: swap straight away.
            fillCard(with: item, index: hot)
            return
        }
        guard cardShowTask == nil || cardIndex != hot else { return }
        cardShowTask?.cancel()
        cardIndex = hot
        let index = hot
        cardShowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, self.hot == index, let item = self.item(at: index) else { return }
            self.cardShowTask = nil
            self.fillCard(with: item, index: index)
            self.fadeCard(to: 1)
        }
    }

    private func fillCard(with item: OrbExplorerItem, index: Int) {
        let onSector = childOrb(at: lastPointer) == nil
        cardOnSector = onSector
        let override: String? = onSector
            ? (canStepUp ? "Click to go back up · Double-click its orb to open" : "Click to select · Double-click its orb to open · Right-click: What Is This?")
            : nil
        let view = AnyView(OrbHoverCard(item: item, isSummary: folder?.isSummary ?? false, hintOverride: override))
        if let card {
            card.rootView = view
        } else {
            let host = PassthroughHostingView(rootView: view)
            host.sizingOptions = [.intrinsicContentSize]
            host.alphaValue = 0
            host.setAccessibilityElement(false)
            addSubview(host)
            card = host
        }
        cardIndex = index
        positionCard()
    }

    /// Beside the hovered orb, on whichever side covers the least of the other orbs and labels, so the orb
    /// itself stays in view. Over a sector of the big orb, it sits beside the pointer instead.
    private func positionCard() {
        guard let card else { return }
        card.layoutSubtreeIfNeeded()
        let size = card.intrinsicContentSize
        let view = bounds.insetBy(dx: 8, dy: 8)
        func clamped(_ origin: CGPoint) -> CGRect {
            let x = min(max(origin.x, view.minX), max(view.minX, view.maxX - size.width))
            let y = min(max(origin.y, view.minY), max(view.minY, view.maxY - size.height))
            return CGRect(origin: CGPoint(x: x, y: y), size: size).integral
        }

        let hovered = children.first { $0.index == cardIndex && $0.role == .child && $0.delay <= 0 }
        guard let orb = hovered, hypot(Float(lastPointer.x) - orb.sx, Float(lastPointer.y) - orb.sy) < orb.r * 1.05 else {
            // A sector of the big orb: below and to the right of the pointer, flipped to stay in view.
            let gap: CGFloat = 18
            var x = lastPointer.x + gap, y = lastPointer.y + gap
            if x + size.width > view.maxX { x = lastPointer.x - gap - size.width }
            if y + size.height > view.maxY { y = lastPointer.y - gap - size.height }
            card.frame = clamped(CGPoint(x: x, y: y))
            return
        }

        let c = CGPoint(x: CGFloat(orb.sx), y: CGFloat(orb.sy)), r = CGFloat(orb.r), gap: CGFloat = 12
        let candidates = [
            CGPoint(x: c.x + r + gap, y: c.y - size.height / 2),                 // right
            CGPoint(x: c.x - r - gap - size.width, y: c.y - size.height / 2),    // left
            CGPoint(x: c.x - size.width / 2, y: c.y + r + gap),                  // below
            CGPoint(x: c.x - size.width / 2, y: c.y - r - gap - size.height),    // above
        ].map(clamped)

        // What the card should not cover: the other orbs (their bounding squares) and every label.
        var obstacles: [CGRect] = []
        for other in ([parent].compactMap { $0 } + children) where other !== orb && other.delay <= 0 && other.alpha > 0.3 {
            let rr = CGFloat(other.r) * 0.85
            obstacles.append(CGRect(x: CGFloat(other.sx) - rr, y: CGFloat(other.sy) - rr, width: rr * 2, height: rr * 2))
        }
        for other in ([parent].compactMap { $0 } + children) where other.delay <= 0 { obstacles.append(other.label.frame) }
        let own = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)

        func cost(_ frame: CGRect) -> CGFloat {
            var total = obstacles.reduce(CGFloat(0)) { sum, rect in
                let overlap = frame.intersection(rect)
                return overlap.isNull ? sum : sum + overlap.width * overlap.height
            }
            let onOrb = frame.intersection(own)
            if !onOrb.isNull { total += onOrb.width * onOrb.height * 4 }   // never hide the orb being described
            return total
        }
        card.frame = candidates.min { cost($0) < cost($1) } ?? candidates[0]
    }

    private func hideCard() {
        cardShowTask?.cancel()
        cardShowTask = nil
        cardIndex = -1
        if let card, card.alphaValue > 0 { fadeCard(to: 0) }
    }

    private func fadeCard(to alpha: CGFloat) {
        guard let card else { return }
        if reduceMotion {
            card.alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = alpha > 0 ? 0.18 : 0.12
            card.animator().alphaValue = alpha
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = childOrb(at: point), let item = item(at: index) {
            // One click picks the orb, a double click goes into it.
            if event.clickCount == 2 { actions?.open(item) } else { actions?.select(item) }
        } else if isOnParent(point), canStepUp {
            hideCard()
            actions?.stepUp()                                             // the centre orb takes you back out
        }
    }

    /// A child's own orb under the point (not a sector of the centre orb).
    private func childOrb(at point: NSPoint) -> Int? {
        let px = Float(point.x), py = Float(point.y)
        return children.reversed().first { $0.delay <= 0 && $0.alpha > 0.5 && hypot(px - $0.sx, py - $0.sy) < $0.r * 0.95 }?.index
    }

    private func isOnParent(_ point: NSPoint) -> Bool {
        guard let parent, parent.alpha > 0.5 else { return false }
        return hypot(Float(point.x) - parent.sx, Float(point.y) - parent.sy) < parent.r * 0.97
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
        hideCard()
        guard let item = item(at: hit(convert(event.locationInWindow, from: nil))), let ref = item.ref, let actions else { return nil }
        let menu = NSMenu()
        if !item.isVirtual {
            menu.addItem(ClosureMenuItem("What Is This?") { actions.explain(ref) })
            menu.addItem(.separator())
        }
        if item.isDirectory { menu.addItem(ClosureMenuItem("Zoom In") { actions.open(item) }) }
        if !item.isVirtual {
            let stage = ClosureMenuItem("Add to Review List") { actions.stage(ref) }
            stage.isEnabled = !(folder?.isSummary ?? true)
            menu.addItem(stage)
            menu.addItem(ClosureMenuItem("Reveal in Finder") { actions.reveal(ref) })
            menu.addItem(ClosureMenuItem("Copy Path") { actions.copyPath(ref) })
        }
        menu.autoenablesItems = false
        return menu.items.isEmpty ? nil : menu
    }

    // MARK: Rendering

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { isOnScreen = false; metalView.isPaused = true; return }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        isOnScreen = window.occlusionState.contains(.visible)
        refreshLabelText()
        wake()
    }

    @objc private func occlusionChanged(_ note: Notification) {
        isOnScreen = window?.occlusionState.contains(.visible) ?? false
        wake()
    }

    /// Runs the render loop: 60 fps while orbs are moving, 30 when settled, paused while hidden.
    /// With Reduce Motion, orbs jump to their places and the picture is redrawn only on change.
    private func wake() {
        if reduceMotion {
            metalView.enableSetNeedsDisplay = true
            metalView.isPaused = true
            metalView.needsDisplay = true
            placeLabels()
            return
        }
        if metalView.isPaused && isOnScreen { lastFrame = CACurrentMediaTime() }
        metalView.isPaused = !isOnScreen
        configureFrameRate(animating: true)
    }

    private func configureFrameRate(animating: Bool) {
        let fps = animating ? 60 : 30
        if metalView.preferredFramesPerSecond != fps { metalView.preferredFramesPerSecond = fps }
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { renderFrame() }
    }

    private func renderFrame() {
        guard let renderer, let pass = metalView.currentRenderPassDescriptor, let drawable = metalView.currentDrawable,
              let commandBuffer = renderer.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = reduceMotion ? 0 : Float(min(0.05, now - lastFrame))
        lastFrame = now
        clock += Double(dt)
        // The ring turns slowly (and holds still under the pointer, so you can read it), and draws in on arrival.
        if reduceMotion {
            ringIntro = 1
        } else {
            if hot < 0 { ringPhase += Double(dt) * 0.10 }
            ringIntro = min(1, ringIntro + Double(dt) / 1.6)
        }

        let everyone = ([parent].compactMap { $0 }) + children + leaving
        everyone.forEach { $0.step(dt) }
        leaving.removeAll { $0.alpha < 0.02 }
        configureFrameRate(animating: !everyone.allSatisfy(\.isSettled))

        var instances: [OrbFieldInstance] = []
        let darkWindow = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Neon is made for a dark sky. On a light one the same colors turn pale and fuzzy, so the dots go much deeper.
        let lightDepth: Float = darkWindow ? 1 : 0.34
        func add(_ orb: StageOrb) {
            guard orb.delay <= 0 else { return }
            let isParent = orb.role == .parent
            orb.spin = orb.spinStart + Float(clock) * (isParent ? 0.12 : 0.2)
            if orb.role == .child && !reduceMotion {
                // Each child bobs on its own slow path, a little more for bigger orbs.
                let amp = min(7, 2.5 + orb.r * 0.08), t = Float(clock)
                orb.dx = amp * sin(t * 0.31 + orb.phase)
                orb.dy = amp * 0.8 * cos(t * 0.23 + orb.phase * 1.7)
            } else {
                orb.dx = 0; orb.dy = 0
            }
            var instance = OrbFieldInstance(center: SIMD2(orb.sx, orb.sy), radius: orb.r, alpha: orb.alpha, gather: orb.gather,
                                            phase: orb.phase, spin: orb.spin, foldScale: isParent ? 0.7 : 0.45, seed: orb.seed)
            if isParent, let folder {
                var acc: Float = 0
                let total = Float(max(1, folder.children.reduce(UInt64(0)) { $0 &+ $1.size }))
                instance.sectorEnds = folder.children.map { acc += Float($0.size) / total; return acc }
                instance.sectorColors = folder.children.map { $0.color * lightDepth }
                instance.hotSector = hot
            } else {
                // On a light window the neon fills wash out against the sky, so the tint goes a shade deeper.
                instance.tint = orb.item.map { $0.color * lightDepth }
                let isHot = hot == orb.index && orb.role == .child
                // On a light window the tint has to carry more, or the orbs wash into the sky.
                instance.tintAmount = darkWindow ? (isHot ? 0.85 : 0.6) : (isHot ? 0.97 : 0.88)
                if hot >= 0 && !isHot && orb.role == .child { instance.alpha *= 0.45 }
            }
            instances.append(instance)
        }
        leaving.forEach(add)
        if let parent { add(parent) }
        children.forEach(add)

        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        renderer.encode(into: commandBuffer, pass: pass, drawableSize: metalView.drawableSize,
                        scale: Float(metalView.drawableSize.width / max(bounds.width, 1)), time: clock, dark: dark, orbs: instances)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        placeLabels()
    }
}

/// A menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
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
