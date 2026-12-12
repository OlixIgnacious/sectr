import Foundation
import SectrCore
import SwiftUI

public struct ChartLayoutKey: Equatable, Sendable {
    public let arenaID: UUID
    public let zoomRoot: NodeRef
    public let colorMode: ChartColorMode
    public let showLogicalSizes: Bool
}

public struct SunburstWedge: Equatable, Identifiable, Sendable {
    public let id: String
    public let ref: NodeRef?
    public let name: String
    public let size: UInt64
    public let shareOfParent: Double
    public let depth: Int
    public let startAngle: Double // radians, 0 at 12 o'clock clockwise
    public let endAngle: Double
    public let isDirectory: Bool
    public let isOther: Bool
    public let isVirtual: Bool
    public let isDataless: Bool
    public let fillColor: Color
}

public struct SunburstLayout: Equatable {
    public static let maxRings = 5
    public static let minAngleRadians = 0.5 * (.pi / 180.0) // 0.5 degrees culling threshold

    public let key: ChartLayoutKey
    public let totalSize: UInt64
    public let rings: [[SunburstWedge]] // rings[0] is innermost around hub

    public init(key: ChartLayoutKey, totalSize: UInt64, rings: [[SunburstWedge]]) {
        self.key = key
        self.totalSize = totalSize
        self.rings = rings
    }

    public static func build(
        tree: FileTree,
        zoomRoot: NodeRef,
        colorMode: ChartColorMode,
        showLogicalSizes: Bool
    ) -> SunburstLayout {
        let key = ChartLayoutKey(
            arenaID: tree.arenaID,
            zoomRoot: zoomRoot,
            colorMode: colorMode,
            showLogicalSizes: showLogicalSizes
        )

        func sizeOf(_ ref: NodeRef) -> UInt64 {
            showLogicalSizes ? tree.logicalSize(of: ref) : tree.allocatedSize(of: ref)
        }

        let rootTotal = sizeOf(zoomRoot)
        guard rootTotal > 0 else {
            return SunburstLayout(key: key, totalSize: 0, rings: Array(repeating: [], count: maxRings))
        }

        // Colors come from where an item sits in the whole scan, so they don't change when you zoom.
        let colorKey = FolderColorKey.shared(for: tree)
        var rings: [[SunburstWedge]] = Array(repeating: [], count: maxRings)

        struct QueueItem {
            let ref: NodeRef
            let depth: Int
            let startAngle: Double
            let endAngle: Double
            let parentTotal: UInt64
        }

        var queue: [QueueItem] = [
            QueueItem(ref: zoomRoot, depth: 0, startAngle: 0, endAngle: 2.0 * .pi, parentTotal: rootTotal)
        ]
        var head = 0

        while head < queue.count {
            let item = queue[head]
            head += 1
            guard item.depth < maxRings else { continue }

            let span = item.endAngle - item.startAngle
            guard span >= minAngleRadians else { continue }

            let children = tree.children(of: item.ref)
            guard !children.isEmpty else { continue }

            // Sum active child sizes for exact angular normalization at this level.
            var childSizes: [(ref: NodeRef, size: UInt64)] = []
            childSizes.reserveCapacity(children.count)
            var sumSizes: UInt64 = 0
            for child in children {
                let sz = sizeOf(child)
                if sz > 0 {
                    childSizes.append((child, sz))
                    sumSizes &+= sz
                }
            }
            guard sumSizes > 0 else { continue }

            var cursorAngle = item.startAngle
            var otherBytes: UInt64 = 0
            var otherCount = 0
            var siblingIdx = 0

            for entry in childSizes {
                let fraction = Double(entry.size) / Double(sumSizes)
                let wedgeAngle = span * fraction
                if wedgeAngle < minAngleRadians {
                    otherBytes &+= entry.size
                    otherCount += 1
                    continue
                }

                let node = tree.node(at: entry.ref)
                let name = tree.name(of: entry.ref)
                let isDir = node?.isDirectory ?? false
                let isVirt = node?.isVirtual ?? false
                let isDataless = (node?.isDataless ?? false) || (node?.isDatalessDir ?? false)
                let endAngle = min(item.endAngle, cursorAngle + wedgeAngle)
                let midAngle = (cursorAngle + endAngle) * 0.5

                let wedge = SunburstWedge(
                    id: "\(item.depth)-\(entry.ref.arenaID)-\(entry.ref.index)",
                    ref: entry.ref,
                    name: name,
                    size: entry.size,
                    shareOfParent: fraction,
                    depth: item.depth,
                    startAngle: cursorAngle,
                    endAngle: endAngle,
                    isDirectory: isDir,
                    isOther: false,
                    isVirtual: isVirt,
                    isDataless: isDataless,
                    fillColor: ChartPalette.color(
                        depth: colorKey.depthBelowTopLevel(of: entry.ref),
                        siblingIndex: siblingIdx,
                        angleFraction: colorKey.hueFraction(of: entry.ref),
                        mode: colorMode,
                        flags: node?.flags ?? [],
                        modTime: node?.modTime ?? 0,
                        isOther: false
                    )
                )
                rings[item.depth].append(wedge)
                siblingIdx += 1

                if isDir && !isVirt && (item.depth + 1) < maxRings {
                    queue.append(
                        QueueItem(
                            ref: entry.ref,
                            depth: item.depth + 1,
                            startAngle: cursorAngle,
                            endAngle: endAngle,
                            parentTotal: entry.size
                        )
                    )
                }
                cursorAngle = endAngle
            }

            if otherBytes > 0 && cursorAngle < item.endAngle {
                let fraction = Double(otherBytes) / Double(sumSizes)
                let otherWedge = SunburstWedge(
                    id: "other-\(item.depth)-\(item.ref.arenaID)-\(item.ref.index)",
                    ref: nil,
                    name: "Other (\(otherCount) items)",
                    size: otherBytes,
                    shareOfParent: fraction,
                    depth: item.depth,
                    startAngle: cursorAngle,
                    endAngle: item.endAngle,
                    isDirectory: false,
                    isOther: true,
                    isVirtual: false,
                    isDataless: false,
                    fillColor: ChartPalette.color(
                        depth: item.depth,
                        siblingIndex: siblingIdx,
                        angleFraction: ((cursorAngle + item.endAngle) * 0.5) / (2.0 * .pi),
                        mode: colorMode,
                        flags: [],
                        modTime: 0,
                        isOther: true
                    )
                )
                rings[item.depth].append(otherWedge)
            }
        }

        // Ensure each ring is strictly sorted by startAngle for O(log N) binary search hit-testing.
        for d in 0 ..< maxRings {
            rings[d].sort { $0.startAngle < $1.startAngle }
        }

        return SunburstLayout(key: key, totalSize: rootTotal, rings: rings)
    }

    public static func ringRadii(for canvasSize: CGSize) -> (innerRadius: CGFloat, ringWidth: CGFloat) {
        let minDim = min(canvasSize.width, canvasSize.height)
        let outerRadius = max(40, (minDim * 0.5) - 16)
        let innerRadius = outerRadius * 0.24
        let ringWidth = (outerRadius - innerRadius) / CGFloat(maxRings)
        return (innerRadius, ringWidth)
    }

    /// O(1) ring lookup + O(log N) binary search hit-testing.
    public func hitTest(point: CGPoint, canvasSize: CGSize) -> SunburstWedge? {
        let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        let r = hypot(dx, dy)

        let (innerR, ringW) = Self.ringRadii(for: canvasSize)
        guard r >= Double(innerR) else { return nil }
        let ringIndex = Int((r - Double(innerR)) / Double(ringW))
        guard ringIndex >= 0 && ringIndex < Self.maxRings else { return nil }

        // Angle clockwise from 12 o'clock (-pi/2)
        var theta = atan2(dy, dx) + (.pi / 2.0)
        if theta < 0 { theta += 2.0 * .pi }

        let ring = rings[ringIndex]
        guard !ring.isEmpty else { return nil }

        var low = 0
        var high = ring.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            let w = ring[mid]
            if theta < w.startAngle {
                high = mid - 1
            } else if theta > w.endAngle {
                low = mid + 1
            } else {
                return w
            }
        }
        return nil
    }
}

// MARK: - Recursive Squarified Treemap Layout (< 2px Culling)

public struct TreemapRect: Equatable, Identifiable, Sendable {
    public let id: String
    public let ref: NodeRef?
    public let name: String
    public let size: UInt64
    public let shareOfRoot: Double
    public let rect: CGRect
    public let depth: Int
    public let isHeaderOnly: Bool
    public let isDirectory: Bool
    public let isOther: Bool
    public let fillColor: Color
}

public struct TreemapLayout: Equatable {
    public static let maxDepth = 3
    public static let headerHeight: CGFloat = 18

    public let key: ChartLayoutKey
    public let canvasSize: CGSize
    public let rects: [TreemapRect]

    public static func build(
        tree: FileTree,
        zoomRoot: NodeRef,
        canvasSize: CGSize,
        colorMode: ChartColorMode,
        showLogicalSizes: Bool
    ) -> TreemapLayout {
        let key = ChartLayoutKey(
            arenaID: tree.arenaID,
            zoomRoot: zoomRoot,
            colorMode: colorMode,
            showLogicalSizes: showLogicalSizes
        )

        func sizeOf(_ ref: NodeRef) -> UInt64 {
            showLogicalSizes ? tree.logicalSize(of: ref) : tree.allocatedSize(of: ref)
        }

        let bounds = CGRect(origin: .zero, size: canvasSize).insetBy(dx: 6, dy: 6)
        let rootTotal = sizeOf(zoomRoot)
        guard bounds.width > 12, bounds.height > 12, rootTotal > 0 else {
            return TreemapLayout(key: key, canvasSize: canvasSize, rects: [])
        }

        var out: [TreemapRect] = []
        out.reserveCapacity(256)

        let colorKey = FolderColorKey.shared(for: tree)   // zoom-independent colors

        func layoutChildren(
            of parentRef: NodeRef,
            in rect: CGRect,
            depth: Int,
            hueBase: Double
        ) {
            let children = tree.children(of: parentRef)
            var items: [(ref: NodeRef?, name: String, size: UInt64, node: FileNode?, isOther: Bool)] = []
            var total: UInt64 = 0
            for child in children {
                let sz = sizeOf(child)
                if sz > 0 {
                    items.append((child, tree.name(of: child), sz, tree.node(at: child), false))
                    total &+= sz
                }
            }
            guard total > 0, !items.isEmpty else { return }

            // Collapse tiny tail items (< 0.3% of rect area or < 2 px equivalent) into "Other"
            let area = Double(rect.width * rect.height)
            var kept: [(ref: NodeRef?, name: String, size: UInt64, node: FileNode?, isOther: Bool)] = []
            var otherBytes: UInt64 = 0
            var otherCount = 0
            for item in items {
                let frac = Double(item.size) / Double(total)
                if area * frac < 28.0 && kept.count >= 6 {
                    otherBytes &+= item.size
                    otherCount += 1
                } else {
                    kept.append(item)
                }
            }
            if otherBytes > 0 {
                kept.append((nil, "Other (\(otherCount) items)", otherBytes, nil, true))
            }

            let rectsForItems = squarify(
                sizes: kept.map { Double($0.size) },
                bounds: rect
            )

            for (idx, item) in kept.enumerated() {
                guard idx < rectsForItems.count else { break }
                let tileRect = rectsForItems[idx].insetBy(dx: 1.0, dy: 1.0)
                guard tileRect.width >= 2.0, tileRect.height >= 2.0 else { continue }

                let isDir = item.node?.isDirectory ?? false
                let isVirt = item.node?.isVirtual ?? false
                let frac = (Double(idx) + 0.5) / Double(max(1, kept.count))
                // A real item takes its color from its place in the whole scan; the "Other" tile keeps its own.
                let stableRef = item.isOther ? nil : item.ref
                let angleFrac = stableRef.map { colorKey.hueFraction(of: $0) } ?? (depth == 0 ? frac : (hueBase + (frac - 0.5) * 0.16))
                let colorDepth = stableRef.map { colorKey.depthBelowTopLevel(of: $0) } ?? depth

                let color = ChartPalette.color(
                    depth: colorDepth,
                    siblingIndex: idx,
                    angleFraction: angleFrac,
                    mode: colorMode,
                    flags: item.node?.flags ?? [],
                    modTime: item.node?.modTime ?? 0,
                    isOther: item.isOther
                )

                let canRecurse = isDir && !isVirt && !item.isOther &&
                    (depth + 1) < maxDepth &&
                    tileRect.width >= 48 &&
                    tileRect.height >= 38 &&
                    item.ref != nil &&
                    !tree.children(of: item.ref!).isEmpty

                let idStr = item.ref.map { "\(depth)-\($0.arenaID)-\($0.index)" } ?? "other-\(depth)-\(parentRef.index)-\(idx)"

                out.append(
                    TreemapRect(
                        id: idStr,
                        ref: item.ref,
                        name: item.name,
                        size: item.size,
                        shareOfRoot: Double(item.size) / Double(rootTotal),
                        rect: tileRect,
                        depth: depth,
                        isHeaderOnly: canRecurse,
                        isDirectory: isDir,
                        isOther: item.isOther,
                        fillColor: color
                    )
                )

                if canRecurse, let childRef = item.ref {
                    let innerRect = CGRect(
                        x: tileRect.minX + 2,
                        y: tileRect.minY + headerHeight,
                        width: max(0, tileRect.width - 4),
                        height: max(0, tileRect.height - headerHeight - 2)
                    )
                    if innerRect.width >= 12 && innerRect.height >= 12 {
                        layoutChildren(of: childRef, in: innerRect, depth: depth + 1, hueBase: angleFrac)
                    }
                }
            }
        }

        layoutChildren(of: zoomRoot, in: bounds, depth: 0, hueBase: 0.0)
        return TreemapLayout(key: key, canvasSize: canvasSize, rects: out)
    }

    /// Standard Bruls-Huizing-van Wijk squarified treemap layout keeping aspect ratios close to 1:1.
    private static func squarify(sizes: [Double], bounds: CGRect) -> [CGRect] {
        let total = sizes.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return [] }
        let totalArea = Double(bounds.width * bounds.height)
        let normalizedAreas = sizes.map { ($0 / total) * totalArea }

        var result = [CGRect](repeating: .zero, count: sizes.count)
        var remaining = bounds
        var row: [(index: Int, area: Double)] = []

        func worstAspect(row: [(index: Int, area: Double)], shortSide: Double) -> Double {
            guard !row.isEmpty, shortSide > 0 else { return .infinity }
            let sum = row.reduce(0.0) { $0 + $1.area }
            let maxA = row.map(\.area).max() ?? 0
            let minA = row.map(\.area).min() ?? 0
            guard minA > 0 else { return .infinity }
            let s2 = shortSide * shortSide
            let sum2 = sum * sum
            return max((s2 * maxA) / sum2, sum2 / (s2 * minA))
        }

        func layoutRow(_ row: [(index: Int, area: Double)], in rect: inout CGRect) {
            let sum = row.reduce(0.0) { $0 + $1.area }
            guard sum > 0 else { return }
            let horizontalSplit = rect.width >= rect.height // fill left strip along height when wide
            if horizontalSplit {
                let stripW = CGFloat(sum / Double(max(0.001, rect.height)))
                var y = rect.minY
                for item in row {
                    let h = CGFloat(item.area / max(0.001, Double(stripW)))
                    result[item.index] = CGRect(x: rect.minX, y: y, width: stripW, height: h)
                    y += h
                }
                rect = CGRect(x: rect.minX + stripW, y: rect.minY, width: max(0, rect.width - stripW), height: rect.height)
            } else {
                let stripH = CGFloat(sum / Double(max(0.001, rect.width)))
                var x = rect.minX
                for item in row {
                    let w = CGFloat(item.area / max(0.001, Double(stripH)))
                    result[item.index] = CGRect(x: x, y: rect.minY, width: w, height: stripH)
                    x += w
                }
                rect = CGRect(x: rect.minX, y: rect.minY + stripH, width: rect.width, height: max(0, rect.height - stripH))
            }
        }

        for (i, area) in normalizedAreas.enumerated() {
            let shortSide = Double(min(remaining.width, remaining.height))
            if row.isEmpty {
                row.append((i, area))
            } else {
                let currentWorst = worstAspect(row: row, shortSide: shortSide)
                let nextWorst = worstAspect(row: row + [(i, area)], shortSide: shortSide)
                if nextWorst <= currentWorst {
                    row.append((i, area))
                } else {
                    layoutRow(row, in: &remaining)
                    row = [(i, area)]
                }
            }
        }
        if !row.isEmpty {
            layoutRow(row, in: &remaining)
        }
        return result
    }

    public func hitTest(point: CGPoint) -> TreemapRect? {
        // Search in reverse (deepest nested children appear after their parent container)
        rects.last(where: { $0.rect.contains(point) })
    }
}

// MARK: - Vivid Spectrum & Tonal Aesthetic Palettes

public enum ChartPalette {
    // Curated high-contrast jewel/sunset-to-ocean stops, bright without harsh neon
    private static let spectrumHues: [(h: Double, s: Double, b: Double)] = [
        (0.98, 0.72, 0.90), // Coral Red
        (0.06, 0.78, 0.94), // Tangerine
        (0.12, 0.76, 0.94), // Warm Amber
        (0.24, 0.60, 0.82), // Lime Moss
        (0.42, 0.64, 0.78), // Emerald
        (0.51, 0.68, 0.84), // Teal Cyan
        (0.58, 0.72, 0.90), // Azure Blue
        (0.67, 0.64, 0.88), // Indigo
        (0.77, 0.60, 0.86), // Violet
        (0.88, 0.64, 0.88)  // Rose Magenta
    ]

    private static func hex(_ value: UInt32, shade: Double = 1) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255 * shade, green: Double((value >> 8) & 0xFF) / 255 * shade,
              blue: Double(value & 0xFF) / 255 * shade)
    }

    /// Bright amber for what changed lately, fading through green and blue to a deep indigo for
    /// things untouched for years. One luminance step per bucket, so it also reads without hue.
    public static func ageColor(_ bucket: AgeBucket, depth: Int = 0) -> Color {
        let base: UInt32
        switch bucket {
        case .week: base = 0xFFB020
        case .month: base = 0xF0D060
        case .halfYear: base = 0x7FC8B0
        case .year: base = 0x4A90A8
        case .threeYears: base = 0x4A6FA5
        case .older: base = 0x3D4F8F
        case .unknown: base = 0x6B7280
        }
        // Deeper rings step darker (not more transparent: the 3D mesh drops alpha), so nested wedges stay apart.
        return hex(base, shade: max(0.62, 1.0 - Double(depth) * 0.1))
    }

    public static func statusColor(_ category: StatusCategory, depth: Int = 0, siblingIndex: Int = 0) -> Color {
        switch category {
        case .cloudOnly: return hex(0x38BDF8)
        case .protected: return hex(0xFF9F43)
        case .compressed: return hex(0x34D399)
        case .duplicate: return hex(0xA78BFA)
        case .normal:
            // Calm blue-grey, with a small step per ring and sibling so tiles stay distinct.
            let lift = 0.0 - Double(depth) * 0.03 - Double(siblingIndex % 3) * 0.02
            return Color(hue: 0.60, saturation: 0.22, brightness: max(0.30, 0.52 + lift))
        }
    }

    public static func color(
        depth: Int,
        siblingIndex: Int,
        angleFraction: Double = 0,
        mode: ChartColorMode,
        flags: NodeFlags,
        modTime: UInt32,
        isOther: Bool
    ) -> Color {
        if isOther {
            return Color(white: 0.28).opacity(0.75)
        }
        if flags.contains(.isVirtual) {
            return Color(white: 0.36).opacity(0.65)
        }

        switch mode {
        case .folders:
            let clamped = angleFraction.truncatingRemainder(dividingBy: 1.0)
            let normalized = clamped < 0 ? clamped + 1.0 : clamped
            let scaled = normalized * Double(spectrumHues.count)
            let idx0 = Int(floor(scaled)) % spectrumHues.count
            let idx1 = (idx0 + 1) % spectrumHues.count
            let t = scaled - floor(scaled)

            let c0 = spectrumHues[idx0]
            let c1 = spectrumHues[idx1]
            // Interpolate hue across shortest arc around [0, 1)
            var dh = c1.h - c0.h
            if dh > 0.5 { dh -= 1.0 }
            if dh < -0.5 { dh += 1.0 }
            var hue = (c0.h + dh * t).truncatingRemainder(dividingBy: 1.0)
            if hue < 0 { hue += 1.0 }

            let baseSat = c0.s + (c1.s - c0.s) * t
            let baseBri = c0.b + (c1.b - c0.b) * t

            // Subtle depth progression & sibling contrast so nested rings and adjacent wedges pop crisply
            let ringFactor = Double(depth) * 0.055
            let siblingDelta = (siblingIndex % 2 == 0) ? 0.045 : -0.055
            let sat = min(0.86, max(0.40, baseSat - Double(depth) * 0.035 + (siblingIndex % 3 == 0 ? 0.04 : 0.0)))
            let bri = min(0.96, max(0.46, baseBri - ringFactor + siblingDelta))
            return Color(hue: hue, saturation: sat, brightness: bri)

        case .age:
            let now = UInt32(max(0, Date().timeIntervalSince1970))
            let bucket = AgeBucket.bucket(modTime: modTime, now: now)
            return ageColor(bucket, depth: depth)

        case .status:
            return statusColor(StatusCategory.category(flags: flags), depth: depth, siblingIndex: siblingIndex)
        }
    }
}


// MARK: - Accessibility

/// One item of the folder a chart shows, as VoiceOver and the keyboard see it. The charts draw with Metal
/// or a Canvas, so they carry no accessible children of their own; this list stands in for them.
struct ChartItem: Identifiable {
    let ref: NodeRef
    let name: String
    let size: UInt64
    let share: Double
    let isDirectory: Bool
    var id: NodeRef { ref }
}

/// The accessible stand-in for a chart: one button per item (activate = select, the "Open" action = go
/// into a folder), plus a way back up.
struct ChartAccessibleItems: View {
    let title: String
    let items: [ChartItem]
    let canStepUp: Bool
    let onSelect: (NodeRef) -> Void
    let onOpen: (NodeRef) -> Void
    let onStepUp: () -> Void

    var body: some View {
        if canStepUp {
            Button("\(title), Step Up") { onStepUp() }
        }
        ForEach(items) { item in
            Button("\(item.name), \(SizeFormatter.string(fromBytes: item.size)), \(Int((item.share * 100).rounded())) percent") {
                onSelect(item.ref)
            }
            .accessibilityAction(named: "Open") { if item.isDirectory { onOpen(item.ref) } }
        }
    }
}
