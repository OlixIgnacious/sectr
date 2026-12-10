import Observation
import SectrCore
import SwiftUI

@Observable
@MainActor
private final class SunburstHoverState {
    var hoveredWedge: SunburstWedge?
}

public struct SunburstCanvasView: View {
    public let tree: FileTree
    public let zoomRoot: NodeRef
    public let colorMode: ChartColorMode
    public let showLogicalSizes: Bool
    public let onSelect: (NodeRef) -> Void
    public let onDrillDown: (NodeRef) -> Void
    public let onStepUp: () -> Void
    public let onStage: (NodeRef) -> Void

    @State private var hoverState = SunburstHoverState()

    public init(
        tree: FileTree,
        zoomRoot: NodeRef,
        colorMode: ChartColorMode,
        showLogicalSizes: Bool,
        onSelect: @escaping (NodeRef) -> Void,
        onDrillDown: @escaping (NodeRef) -> Void,
        onStepUp: @escaping () -> Void,
        onStage: @escaping (NodeRef) -> Void
    ) {
        self.tree = tree
        self.zoomRoot = zoomRoot
        self.colorMode = colorMode
        self.showLogicalSizes = showLogicalSizes
        self.onSelect = onSelect
        self.onDrillDown = onDrillDown
        self.onStepUp = onStepUp
        self.onStage = onStage
    }

    public var body: some View {
        let layout = SunburstLayout.build(
            tree: tree,
            zoomRoot: zoomRoot,
            colorMode: colorMode,
            showLogicalSizes: showLogicalSizes
        )
        let centerTitle = tree.name(of: zoomRoot)
        let centerSizeText = SizeFormatter.string(fromBytes: layout.totalSize)

        GeometryReader { geo in
            let size = geo.size
            ZStack {
                // Base layer: Equatable view with zero hover state so SwiftUI caches the static rings.
                SunburstBaseLayerView(
                    layout: layout,
                    centerTitle: centerTitle,
                    centerSizeText: centerSizeText,
                    canvasSize: size
                )
                .equatable()
                .id(zoomRoot)
                .transition(.scale(scale: 0.94).combined(with: .opacity))

                // Isolated hover highlight + radial lift + HUD overlay
                SunburstHoverOverlayView(
                    hoverState: hoverState,
                    canvasSize: size
                )
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.85), value: zoomRoot)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    let hit = layout.hitTest(point: pt, canvasSize: size)
                    if hit?.id != hoverState.hoveredWedge?.id {
                        withAnimation(.easeOut(duration: 0.12)) {
                            hoverState.hoveredWedge = hit
                        }
                    }
                case .ended:
                    withAnimation(.easeOut(duration: 0.12)) {
                        hoverState.hoveredWedge = nil
                    }
                }
            }
            .onTapGesture { location in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let (innerR, _) = SunburstLayout.ringRadii(for: size)
                let dist = hypot(location.x - center.x, location.y - center.y)
                if dist < innerR {
                    onStepUp()
                    return
                }
                if let wedge = layout.hitTest(point: location, canvasSize: size),
                   let ref = wedge.ref {
                    if wedge.isDirectory {
                        onDrillDown(ref)
                    } else {
                        onSelect(ref)
                    }
                }
            }
            .contextMenu {
                if let hovered = hoverState.hoveredWedge, let ref = hovered.ref {
                    if hovered.isDirectory {
                        Button("Zoom In") { onDrillDown(ref) }
                    }
                    if !hovered.isVirtual {
                        Button("Add to Review List") { onStage(ref) }
                            .disabled(tree.metadata.isSummary)
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: tree.fullDiskPath(for: ref))
                        }
                        Button("Copy Path") {
                            FileActions.copyToPasteboard(tree.displayPath(for: ref))
                        }
                    }
                }
            }
            // VoiceOver support for top visible rings (capped to avoid exposing thousands of sub-degree nodes).
            .accessibilityElement(children: .contain)
            .accessibilityChildren {
                Button("\(centerTitle), \(centerSizeText), Step Up") {
                    onStepUp()
                }
                ForEach(accessibleWedges(from: layout)) { wedge in
                    Button("\(wedge.name), \(SizeFormatter.string(fromBytes: wedge.size))") {
                        if let ref = wedge.ref {
                            if wedge.isDirectory {
                                onDrillDown(ref)
                            } else {
                                onSelect(ref)
                            }
                        }
                    }
                }
            }
        }
    }

    private func accessibleWedges(from layout: SunburstLayout) -> [SunburstWedge] {
        var top: [SunburstWedge] = []
        if !layout.rings.isEmpty {
            top.append(contentsOf: layout.rings[0].prefix(32))
        }
        if layout.rings.count > 1 {
            top.append(contentsOf: layout.rings[1].prefix(16))
        }
        return top
    }
}

private struct SunburstBaseLayerView: View, Equatable {
    let layout: SunburstLayout
    let centerTitle: String
    let centerSizeText: String
    let canvasSize: CGSize

    @State private var revealProgress: Double = 0.0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout.key == rhs.layout.key &&
        lhs.centerTitle == rhs.centerTitle &&
        lhs.centerSizeText == rhs.centerSizeText &&
        lhs.canvasSize == rhs.canvasSize
    }

    var body: some View {
        ZStack {
            SunburstAnimatedCanvas(
                layout: layout,
                progress: revealProgress
            )
            .onAppear {
                revealProgress = 0.0
                withAnimation(.spring(response: 0.62, dampingFraction: 0.84)) {
                    revealProgress = 1.0
                }
            }
            .onChange(of: layout.key.arenaID) {
                revealProgress = 0.0
                withAnimation(.spring(response: 0.62, dampingFraction: 0.84)) {
                    revealProgress = 1.0
                }
            }

            VStack(spacing: 3) {
                Text(centerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(centerSizeText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: max(60, SunburstLayout.ringRadii(for: canvasSize).innerRadius * 1.6))
            .allowsHitTesting(false)
        }
    }
}

private struct SunburstAnimatedCanvas: View, @MainActor Animatable {
    let layout: SunburstLayout
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let (innerR, ringW) = SunburstLayout.ringRadii(for: size)
            let gap: CGFloat = 1.2
            let p = max(0.0, min(1.0, progress))

            for depth in 0 ..< layout.rings.count {
                // Stagger each outer ring slightly so the sunburst blooms outward gracefully.
                let ringStart = Double(depth) * 0.08
                let ringDuration = max(0.35, 1.0 - ringStart)
                let rawRingP = max(0.0, min(1.0, (p - ringStart) / ringDuration))
                // Smooth cubic ease-out inside each ring
                let ringP = 1.0 - pow(1.0 - rawRingP, 3.0)
                guard ringP > 0.005 else { continue }

                let baseIn = innerR + CGFloat(depth) * ringW + gap * 0.5
                let baseOut = innerR + CGFloat(depth + 1) * ringW - gap * 0.5
                // Gently expand radial thickness from inner edge
                let rIn = innerR + (baseIn - innerR) * CGFloat(0.85 + 0.15 * ringP)
                let rOut = rIn + (baseOut - rIn) * CGFloat(ringP)
                guard rOut > rIn else { continue }

                let angleScale = 0.72 + 0.28 * ringP

                for wedge in layout.rings[depth] {
                    let startRad = wedge.startAngle - (.pi / 2.0)
                    let fullSpan = wedge.endAngle - wedge.startAngle
                    let currentEndRad = startRad + fullSpan * angleScale

                    let start = Angle(radians: startRad)
                    let end = Angle(radians: currentEndRad)

                    var path = Path()
                    path.addArc(center: center, radius: rOut, startAngle: start, endAngle: end, clockwise: false)
                    path.addArc(center: center, radius: rIn, startAngle: end, endAngle: start, clockwise: true)
                    path.closeSubpath()

                    context.fill(path, with: .color(wedge.fillColor.opacity(ringP)))
                    context.stroke(path, with: .color(Color.black.opacity(0.42 * ringP)), lineWidth: 0.85)
                }
            }

            // Hub ring stroke
            let hubRect = CGRect(
                x: center.x - innerR + 4,
                y: center.y - innerR + 4,
                width: (innerR - 4) * 2,
                height: (innerR - 4) * 2
            )
            context.stroke(Path(ellipseIn: hubRect), with: .color(Color.primary.opacity(0.16)), lineWidth: 1)
        }
    }
}

private struct SunburstHoverOverlayView: View {
    let hoverState: SunburstHoverState
    let canvasSize: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard let wedge = hoverState.hoveredWedge else { return }
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let (innerR, ringW) = SunburstLayout.ringRadii(for: size)
                // Subtle outward radial pop (+4 pt) on hover
                let rIn = max(innerR, innerR + CGFloat(wedge.depth) * ringW - 1.5)
                let rOut = innerR + CGFloat(wedge.depth + 1) * ringW + 4.0
                let start = Angle(radians: wedge.startAngle - (.pi / 2.0))
                let end = Angle(radians: wedge.endAngle - (.pi / 2.0))

                var path = Path()
                path.addArc(center: center, radius: rOut, startAngle: start, endAngle: end, clockwise: false)
                path.addArc(center: center, radius: rIn, startAngle: end, endAngle: start, clockwise: true)
                path.closeSubpath()

                context.fill(path, with: .color(wedge.fillColor.opacity(0.35)))
                context.fill(path, with: .color(Color.white.opacity(0.18)))
                context.stroke(path, with: .color(Color.white.opacity(0.95)), lineWidth: 1.75)
            }
            .allowsHitTesting(false)

            if let wedge = hoverState.hoveredWedge {
                VStack(alignment: .leading, spacing: 2) {
                    Text(wedge.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(SizeFormatter.string(fromBytes: wedge.size))
                            .monospacedDigit()
                        Text(String(format: "%.1f%%", wedge.shareOfParent * 100.0))
                            .foregroundStyle(.secondary)
                        if wedge.isDataless {
                            Text("iCloud-Only")
                                .font(.caption2)
                                .foregroundStyle(.cyan)
                        }
                    }
                    .font(.system(size: 11))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                )
                .padding(12)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}
