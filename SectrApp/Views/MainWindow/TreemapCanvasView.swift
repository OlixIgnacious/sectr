import Observation
import SectrCore
import SwiftUI

@Observable
@MainActor
private final class TreemapHoverState {
    var hoveredRect: TreemapRect?
}

public struct TreemapCanvasView: View {
    public let tree: FileTree
    public let zoomRoot: NodeRef
    public let colorMode: ChartColorMode
    public let showLogicalSizes: Bool
    public let onSelect: (NodeRef) -> Void
    public let onDrillDown: (NodeRef) -> Void
    public let onStage: (NodeRef) -> Void
    public let onExplain: (NodeRef) -> Void
    /// The item picked with a single click; it gets a ring and shows in the inspector.
    public let selectedRef: NodeRef?
    /// Arrow keys (step, the refs the chart shows) and Return.
    public let onMove: (Int, [NodeRef]) -> Void
    public let onOpenSelection: () -> Void
    public let onStepUp: () -> Void
    public let onEscape: () -> Void
    public let canStepUp: Bool

    @State private var hoverState = TreemapHoverState()

    public init(
        tree: FileTree,
        zoomRoot: NodeRef,
        colorMode: ChartColorMode,
        showLogicalSizes: Bool,
        onSelect: @escaping (NodeRef) -> Void,
        onDrillDown: @escaping (NodeRef) -> Void,
        onStage: @escaping (NodeRef) -> Void,
        onExplain: @escaping (NodeRef) -> Void = { _ in },
        selectedRef: NodeRef? = nil,
        onMove: @escaping (Int, [NodeRef]) -> Void = { _, _ in },
        onOpenSelection: @escaping () -> Void = {},
        onStepUp: @escaping () -> Void = {},
        onEscape: @escaping () -> Void = {},
        canStepUp: Bool = false
    ) {
        self.tree = tree
        self.zoomRoot = zoomRoot
        self.colorMode = colorMode
        self.showLogicalSizes = showLogicalSizes
        self.onSelect = onSelect
        self.onDrillDown = onDrillDown
        self.onStage = onStage
        self.onExplain = onExplain
        self.selectedRef = selectedRef
        self.onMove = onMove
        self.onOpenSelection = onOpenSelection
        self.onStepUp = onStepUp
        self.onEscape = onEscape
        self.canStepUp = canStepUp
    }

    public var body: some View {
        GeometryReader { geo in
            let layout = TreemapLayout.build(
                tree: tree,
                zoomRoot: zoomRoot,
                canvasSize: geo.size,
                colorMode: colorMode,
                showLogicalSizes: showLogicalSizes
            )
            // The items shown at the top level: what the arrow keys walk through and VoiceOver lists.
            let topItems = layout.rects.filter { $0.depth == 0 && !$0.isOther }

            ZStack(alignment: .topLeading) {
                TreemapBaseLayerView(layout: layout)
                    .equatable()
                    .id(zoomRoot)

                // The selected item keeps a steady ring, so "this is what the inspector is describing" is
                // visible even when the pointer has moved on.
                Canvas { context, _ in
                    guard let selectedRef, selectedRef != zoomRoot,
                          let item = layout.rects.first(where: { $0.ref == selectedRef }) else { return }
                    let ring = item.rect.insetBy(dx: -1, dy: -1)
                    let path = RoundedRectangle(cornerRadius: 4).path(in: ring)
                    context.fill(path, with: .color(Color.white.opacity(0.10)))
                    context.stroke(path, with: .color(Color.black.opacity(0.55)), lineWidth: 4.5)
                    context.stroke(path, with: .color(Color.white), lineWidth: 2.5)
                }
                .allowsHitTesting(false)

                Canvas { context, _ in
                    guard let hovered = hoverState.hoveredRect else { return }
                    let popped = hovered.rect.insetBy(dx: -1.5, dy: -1.5)
                    let path = RoundedRectangle(cornerRadius: 5).path(in: popped)
                    context.fill(path, with: .color(Color.white.opacity(0.16)))
                    context.stroke(path, with: .color(Color.white.opacity(0.95)), lineWidth: 1.75)
                }
                .allowsHitTesting(false)

                if let hovered = hoverState.hoveredRect {
                    HStack(spacing: 8) {
                        Text(hovered.name).fontWeight(.semibold)
                        Text(SizeFormatter.string(fromBytes: hovered.size)).monospacedDigit()
                        Text(String(format: "%.1f%%", hovered.shareOfRoot * 100))
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(12)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onChange(of: zoomRoot) { hoverState.hoveredRect = nil }
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    let hit = layout.hitTest(point: pt)
                    if hit?.id != hoverState.hoveredRect?.id {
                        withAnimation(.easeOut(duration: 0.12)) {
                            hoverState.hoveredRect = hit
                        }
                    }
                case .ended:
                    withAnimation(.easeOut(duration: 0.12)) {
                        hoverState.hoveredRect = nil
                    }
                }
            }
            // One click selects, right away; a double click opens the folder.
            .onTapGesture { pt in
                if let hit = layout.hitTest(point: pt), let ref = hit.ref { onSelect(ref) }
            }
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    if let hit = layout.hitTest(point: tap.location), let ref = hit.ref, hit.isDirectory {
                        onDrillDown(ref)
                    }
                }
            )
            .contextMenu {
                if let hit = hoverState.hoveredRect, let ref = hit.ref {
                    // Virtual slices (system space, summary remainders) aren't on disk.
                    let onDisk = tree.node(at: ref)?.isVirtual == false
                    if onDisk {
                        Button("What Is This?") { onExplain(ref) }
                        Divider()
                    }
                    if hit.isDirectory { Button("Zoom In") { onDrillDown(ref) } }
                    if onDisk {
                        Button("Add to Review List") { onStage(ref) }
                            .disabled(tree.metadata.isSummary)
                        Divider()
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: tree.fullDiskPath(for: ref))
                        }
                        Button("Copy Path") {
                            FileActions.copyToPasteboard(tree.displayPath(for: ref))
                        }
                    }
                }
            }
            // Keyboard: arrows move through the items, Return opens the selected folder.
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .left, .up: onMove(-1, topItems.compactMap(\.ref))
                case .right, .down: onMove(1, topItems.compactMap(\.ref))
                @unknown default: break
                }
            }
            // Esc is handled on the same focused view, so it can't be missed.
            .onExitCommand { onEscape() }
            .onKeyPress(.return) {
                onOpenSelection()
                return .handled
            }
            // VoiceOver: the canvas draws everything itself, so list the items for it.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Treemap of \(tree.name(of: zoomRoot))")
            .accessibilityChildren {
                ChartAccessibleItems(
                    title: tree.name(of: zoomRoot),
                    items: topItems.compactMap { rect in
                        rect.ref.map { ChartItem(ref: $0, name: rect.name, size: rect.size, share: rect.shareOfRoot, isDirectory: rect.isDirectory) }
                    },
                    canStepUp: canStepUp, onSelect: onSelect, onOpen: onDrillDown, onStepUp: onStepUp)
            }
        }
    }
}

private struct TreemapBaseLayerView: View, Equatable {
    let layout: TreemapLayout
    @State private var revealProgress: Double = 0.0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout
    }

    var body: some View {
        TreemapAnimatedCanvas(layout: layout, progress: revealProgress)
            .onAppear {
                revealProgress = 0.0
                withAnimation(.spring(response: 0.52, dampingFraction: 0.86)) {
                    revealProgress = 1.0
                }
            }
            .onChange(of: layout.key.arenaID) {
                revealProgress = 0.0
                withAnimation(.spring(response: 0.52, dampingFraction: 0.86)) {
                    revealProgress = 1.0
                }
            }
    }
}

private struct TreemapAnimatedCanvas: View, @MainActor Animatable {
    let layout: TreemapLayout
    var progress: Double
    @Environment(\.colorScheme) private var colorScheme

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let isDarkScheme = colorScheme == .dark
        Canvas { context, _ in
            let p = max(0.0, min(1.0, progress))
            let totalCount = max(1, layout.rects.count)

            for (idx, item) in layout.rects.enumerated() {
                let stagger = min(0.45, Double(idx) / Double(totalCount) * 0.45)
                let duration = max(0.35, 1.0 - stagger)
                let rawTileP = max(0.0, min(1.0, (p - stagger) / duration))
                let tileP = 1.0 - pow(1.0 - rawTileP, 3.0)
                guard tileP > 0.01 else { continue }

                let scale = CGFloat(0.90 + 0.10 * tileP)
                let cx = item.rect.midX
                let cy = item.rect.midY
                let w = item.rect.width * scale
                let h = item.rect.height * scale
                let scaledRect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)

                let path = RoundedRectangle(cornerRadius: item.depth == 0 ? 5 : 3).path(in: scaledRect)
                if item.isHeaderOnly {
                    // Container folder: render subtle tinted frame + header strip so nested tiles shine inside.
                    context.fill(path, with: .color(item.fillColor.opacity(0.28 * tileP)))
                    context.stroke(path, with: .color(item.fillColor.opacity(0.85 * tileP)), lineWidth: 1.0)
                    if scaledRect.width >= 54 && tileP > 0.45 {
                        let textAlpha = min(1.0, (tileP - 0.45) * 1.8)
                        let headerText = Text("\(item.name)  \(SizeFormatter.string(fromBytes: item.size))")
                            .font(.system(size: 11, weight: .semibold))
                            // Container headers sit on a pale tint in a light window, so they need dark text.
                            .foregroundStyle((isDarkScheme ? Color.white : Color.black).opacity(0.9 * textAlpha))
                        let headerRect = CGRect(
                            x: scaledRect.minX + 5,
                            y: scaledRect.minY + 2,
                            width: max(0, scaledRect.width - 10),
                            height: TreemapLayout.headerHeight - 2
                        )
                        context.draw(headerText, in: headerRect)
                    }
                } else {
                    context.fill(path, with: .color(item.fillColor.opacity(tileP)))
                    context.stroke(path, with: .color(Color.black.opacity(0.42 * tileP)), lineWidth: 0.8)

                    if scaledRect.width >= 68 && scaledRect.height >= 32 && tileP > 0.5 {
                        let textAlpha = (tileP - 0.5) * 2.0
                        let text = Text("\(item.name)\n\(SizeFormatter.string(fromBytes: item.size))")
                            .font(.system(size: 12, weight: .medium))
                            // Calm fills are light: dark text where it has more contrast than white.
                            .foregroundStyle((item.prefersDarkText ? Color.black.opacity(0.82) : Color.white.opacity(0.94)).opacity(textAlpha))
                        context.draw(
                            text,
                            in: scaledRect.insetBy(dx: 5, dy: 4)
                        )
                    }
                }
            }
        }
    }
}
