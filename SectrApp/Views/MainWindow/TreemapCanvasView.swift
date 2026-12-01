import Observation
import SectrCore
import SwiftUI

@Observable
@MainActor
private final class TreemapHoverState {
    var hoveredRect: TreemapRect?
}

public struct TreemapCanvasView: View {
    public let overlay: ArenaOverlay
    public let zoomRoot: NodeRef
    public let colorMode: ChartColorMode
    public let showLogicalSizes: Bool
    public let onSelect: (NodeRef) -> Void
    public let onDrillDown: (NodeRef) -> Void
    public let onStage: (NodeRef) -> Void

    @State private var hoverState = TreemapHoverState()

    public init(
        overlay: ArenaOverlay,
        zoomRoot: NodeRef,
        colorMode: ChartColorMode,
        showLogicalSizes: Bool,
        onSelect: @escaping (NodeRef) -> Void,
        onDrillDown: @escaping (NodeRef) -> Void,
        onStage: @escaping (NodeRef) -> Void
    ) {
        self.overlay = overlay
        self.zoomRoot = zoomRoot
        self.colorMode = colorMode
        self.showLogicalSizes = showLogicalSizes
        self.onSelect = onSelect
        self.onDrillDown = onDrillDown
        self.onStage = onStage
    }

    public var body: some View {
        GeometryReader { geo in
            let layout = TreemapLayout.build(
                overlay: overlay,
                zoomRoot: zoomRoot,
                canvasSize: geo.size,
                colorMode: colorMode,
                showLogicalSizes: showLogicalSizes
            )

            ZStack(alignment: .topLeading) {
                TreemapBaseLayerView(layout: layout)
                    .equatable()

                Canvas { context, _ in
                    guard let hovered = hoverState.hoveredRect else { return }
                    let path = RoundedRectangle(cornerRadius: 4).path(in: hovered.rect)
                    context.fill(path, with: .color(Color.white.opacity(0.14)))
                    context.stroke(path, with: .color(Color.white.opacity(0.9)), lineWidth: 1.5)
                }
                .allowsHitTesting(false)

                if let hovered = hoverState.hoveredRect {
                    HStack(spacing: 8) {
                        Text(hovered.name).fontWeight(.semibold)
                        Text(SizeFormatter.string(fromBytes: hovered.size)).monospacedDigit()
                        Text(String(format: "%.1f%%", hovered.shareOfRoot * 100))
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(12)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    hoverState.hoveredRect = layout.hitTest(point: pt)
                case .ended:
                    hoverState.hoveredRect = nil
                }
            }
            .onTapGesture { pt in
                if let hit = layout.hitTest(point: pt), let ref = hit.ref {
                    if hit.isDirectory {
                        onDrillDown(ref)
                    } else {
                        onSelect(ref)
                    }
                }
            }
            .contextMenu {
                if let hit = hoverState.hoveredRect, let ref = hit.ref {
                    if hit.isDirectory { Button("Zoom In") { onDrillDown(ref) } }
                    Button("Stage in Collector") { onStage(ref) }
                    Button("Reveal in Finder") {
                        FileActions.revealInFinder(path: overlay.fullDiskPath(for: ref))
                    }
                }
            }
        }
    }
}

private struct TreemapBaseLayerView: View, Equatable {
    let layout: TreemapLayout

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout
    }

    var body: some View {
        Canvas { context, _ in
            for item in layout.rects {
                let path = RoundedRectangle(cornerRadius: 4).path(in: item.rect)
                context.fill(path, with: .color(item.fillColor))
                context.stroke(path, with: .color(Color(white: 0.1).opacity(0.6)), lineWidth: 0.75)

                if item.rect.width >= 76 && item.rect.height >= 34 {
                    let text = Text("\(item.name)\n\(SizeFormatter.string(fromBytes: item.size))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    context.draw(
                        text,
                        in: item.rect.insetBy(dx: 6, dy: 4)
                    )
                }
            }
        }
        .drawingGroup()
    }
}
