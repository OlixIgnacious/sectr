import SectrCore
import SwiftUI

/// The landing summary: where things stand in four tiles, each with one big number and one next step.
/// It is for people who want an answer before a chart: what is safe to clear, what needs a look, what changed
/// since the last scan, and what is waiting on the Review List. Nothing here removes anything.
public struct OverviewView: View {
    @Bindable var model: AppModel
    /// The startup disk's capacity, read by the sidebar card (nil until it is known).
    var capacity: VolumeCapacity?
    /// Capacity details (the same popover the sidebar card opens), shown from the ring.
    var diskDetails: AnyView?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var showsDiskDetails = false
    /// The biggest places, worked out when the page appears and when the scan changes (a handful of folders: cheap).
    @State private var biggest: [NodeRef] = []
    @State private var biggestFor: UUID?

    public init(model: AppModel, capacity: VolumeCapacity? = nil, diskDetails: AnyView? = nil) {
        self.model = model
        self.capacity = capacity
        self.diskDetails = diskDetails
    }

    public var body: some View {
        Group {
            if model.tree == nil {
                ContentUnavailableView {
                    Label("Nothing Scanned Yet", systemImage: "square.grid.2x2")
                } description: {
                    Text("Scan your disk to see what is safe to clear, what needs a look, and what changed since last time.")
                } actions: {
                    Button("Go to Storage to Scan") { model.activeTab = .explorer }
                        .sectrGlassButton(prominent: true)
                        .controlSize(.large)
                }
            } else if model.isShowingSummary {
                ContentUnavailableView {
                    Label("Rescan for the Full Picture", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Sectr keeps only a folder summary between launches. What is safe to clear is found during a scan.")
                } actions: {
                    Button(model.rescanTitle) { model.rescan() }
                        .sectrGlassButton(prominent: true)
                        .controlSize(.large)
                        .disabled(model.isScanning)
                }
            } else {
                GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 16) {
                        Text(scanLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                        hero.reveal(0, appeared, reduceMotion)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                            lookTile.reveal(1, appeared, reduceMotion)
                            changeTile.reveal(2, appeared, reduceMotion)
                            reviewTile.reveal(3, appeared, reduceMotion)
                        }
                        if !biggest.isEmpty {
                            biggestStrip.reveal(4, appeared, reduceMotion)
                        }
                    }
                    .frame(maxWidth: 940)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    // In a tall window the page sits in the middle instead of leaving the lower half empty.
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .center)
                }
                .scrollContentBackground(.hidden)
                }
            }
        }
        .onAppear { appeared = true; refreshBiggest() }
        .onChange(of: model.tree?.arenaID) { refreshBiggest() }
    }

    private func refreshBiggest() {
        guard let tree = model.tree, !model.isShowingSummary else { biggest = []; biggestFor = nil; return }
        guard biggestFor != tree.arenaID else { return }
        biggestFor = tree.arenaID
        biggest = BiggestPlaces.pick(tree: tree, count: 5)
    }

    // MARK: - Numbers

    private var findings: [DevBloatFinding] { model.devBloatFindings.filter { !$0.excludedByDefault } }
    private var safeItems: [DevBloatFinding] { findings.filter { $0.safetyTier == .safeCache && $0.action == .trash } }
    private var lookItems: [DevBloatFinding] { findings.filter { $0.safetyTier != .safeCache || $0.action != .trash } }

    private func bytes(_ items: [DevBloatFinding]) -> UInt64 { items.reduce(0 as UInt64) { $0 &+ $1.allocatedSize } }

    private var reviewBytes: UInt64 { model.reviewItems.reduce(0 as UInt64) { $0 &+ $1.allocatedSize } }

    private var scanLine: String {
        guard let tree = model.tree else { return "" }
        let name = tree.metadata.rootDisplayPath == "/" ? "Macintosh HD" : (tree.metadata.rootDisplayPath as NSString).lastPathComponent
        let when = tree.metadata.timestamp.formatted(.relative(presentation: .named))
        return "\(name) · \(SizeFormatter.string(fromBytes: tree.allocatedSize(of: tree.rootRef))) scanned \(when)"
    }

    // MARK: - Hero: the disk as a ring, and the one thing worth doing

    private var hero: some View {
        let items = safeItems
        let safe = bytes(items)
        let look = bytes(lookItems)
        let allStaged = !items.isEmpty && items.allSatisfy { model.isInReviewList($0.diskPath) }
        let parts = ringParts(safe: safe, look: look)

        return HStack(alignment: .center, spacing: 28) {
            Button {
                if diskDetails != nil { showsDiskDetails.toggle() }
            } label: {
                DiskRing(parts: parts.parts, centreTop: parts.centreTop, centreBottom: parts.centreBottom)
                    .frame(width: 190, height: 190)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsDiskDetails, arrowEdge: .bottom) { diskDetails }
            .help("Capacity details")
            .accessibilityLabel(parts.summary)
            .accessibilityHint("Shows capacity details")

            VStack(alignment: .leading, spacing: 10) {
                Text(items.isEmpty ? "Nothing urgent to clear" : "You can safely clear")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if items.isEmpty {
                    Text("Your disk looks tidy")
                        .font(.sectrDisplay)
                } else {
                    CountUp(target: Double(safe)) { SizeFormatter.string(fromBytes: UInt64(max(0, $0))) }
                        .font(.sectrDisplay.monospacedDigit())
                        .foregroundStyle(Color.sectrSafe)
                        .shadow(color: Color.sectrSafe.opacity(0.35), radius: 14)
                }
                Text(items.isEmpty
                     ? "No caches that rebuild themselves were found in this scan."
                     : "\(items.count) cache\(items.count == 1 ? "" : "s") that rebuild themselves. Nothing moves until you confirm.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if !items.isEmpty {
                        Button {
                            model.stageAllSafeCaches()
                        } label: {
                            Label(allStaged ? "On the Review List" : "Add to Review List",
                                  systemImage: allStaged ? "checkmark.circle.fill" : "tray.and.arrow.down.fill")
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 6)
                        }
                        .sectrGlassButton(prominent: !allStaged)
                        .tint(allStaged ? .green : .accentColor)
                        .controlSize(.large)
                        .disabled(allStaged)
                        .help("Adds only caches that rebuild themselves. Nothing is moved until you confirm in the Review List.")
                    }
                    Button {
                        model.activeTab = items.isEmpty ? .explorer : .devBloat
                    } label: {
                        Label(items.isEmpty ? "Explore Storage" : "See what's inside", systemImage: items.isEmpty ? "internaldrive" : "hammer")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 6)
                    }
                    .sectrGlassButton()
                    .controlSize(.large)
                }
                .padding(.top, 2)
                ringLegend(parts.parts)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.sectrSafe.opacity(items.isEmpty ? 0.12 : 0.30), lineWidth: 1)
        }
    }

    private struct RingParts {
        var parts: [DiskRing.Part]
        var centreTop: String
        var centreBottom: String
        var summary: String
    }

    /// The disk (or, when its capacity isn't known, what was scanned) split into safe, needs a look, other and free.
    private func ringParts(safe: UInt64, look: UInt64) -> RingParts {
        let other: UInt64, free: UInt64, used: UInt64, total: UInt64
        if let capacity, capacity.totalBytes > 0 {
            total = capacity.totalBytes
            used = min(capacity.usedBytes, total)
            free = total - used
            other = used > safe &+ look ? used - safe - look : 0
        } else {
            let scanned = model.tree.map { $0.allocatedSize(of: $0.rootRef) } ?? 0
            total = max(1, scanned); used = scanned; free = 0
            other = scanned > safe &+ look ? scanned - safe - look : 0
        }
        let parts: [DiskRing.Part] = [
            .init(label: "Safe to clear", bytes: min(safe, used), color: .sectrSafe),
            .init(label: "Needs a look", bytes: min(look, used &- min(safe, used)), color: .sectrAttention),
            .init(label: "Everything else", bytes: other, color: Color(red: 0.36, green: 0.52, blue: 0.95)),
            .init(label: "Free", bytes: free, color: Color.primary.opacity(0.14)),
        ]
        let usedPercent = Int((Double(used) / Double(max(1, total)) * 100).rounded())
        let top = capacity == nil ? SizeFormatter.string(fromBytes: used) : "\(usedPercent) %"
        let bottom = capacity == nil ? "scanned" : "\(SizeFormatter.string(fromBytes: free)) free"
        let summary = "Disk ring: \(top) used, \(SizeFormatter.string(fromBytes: safe)) safe to clear, \(SizeFormatter.string(fromBytes: look)) needs a look"
            + (capacity == nil ? "" : ", \(bottom)")
        return RingParts(parts: parts, centreTop: top, centreBottom: bottom, summary: summary)
    }

    private func ringLegend(_ parts: [DiskRing.Part]) -> some View {
        HStack(spacing: 14) {
            ForEach(parts.filter { $0.bytes > 0 }, id: \.label) { part in
                HStack(spacing: 5) {
                    Circle().fill(part.color).frame(width: 8, height: 8)
                    Text(part.label).font(.sectrCaption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Biggest places

    /// The few biggest places on the disk, as rows: color (the same as in the charts), name, where it is, size and
    /// share of what was scanned. A click shows it in Storage among its neighbours.
    private var biggestStrip: some View {
        guard let tree = model.tree else { return AnyView(EmptyView()) }
        let colorKey = FolderColorKey.shared(for: tree)
        let total = Double(max(1, tree.allocatedSize(of: tree.rootRef)))
        // The same measure the places were ranked by (allocated size), so order, bar and percent agree.
        let sizes = biggest.map { tree.allocatedSize(of: $0) }
        return AnyView(
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Biggest things on your disk")
                        .font(.headline)
                    Spacer()
                    Button("Open Storage") { model.activeTab = .explorer }
                        .buttonStyle(.plain)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.bottom, 4)
                ForEach(Array(biggest.enumerated()), id: \.element) { index, ref in
                    biggestRow(tree: tree, ref: ref, size: sizes[index], share: Double(sizes[index]) / total, colorKey: colorKey)
                }
            }
            .padding(18)
            .sectrGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        )
    }

    private func biggestRow(tree: FileTree, ref: NodeRef, size: UInt64, share: Double, colorKey: FolderColorKey) -> some View {
        let swatch = colorKey.swatch(of: ref)
        let color = Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue)
        let isFolder = tree.node(at: ref)?.isDirectory ?? false
        return Button {
            model.showInStorage(ref)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isFolder ? "folder.fill" : "doc.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(color)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tree.name(of: ref))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(whereIs(tree: tree, ref: ref))
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .frame(width: 240, alignment: .leading)      // one width for every row, so the bars line up
                // One number, two ways to read it: the bar is the share of the scan, the text the size.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(color.gradient)
                            .frame(width: max(4, geo.size.width * CGFloat(min(1, share))))
                            .shadow(color: color.opacity(0.4), radius: 4)
                    }
                }
                .frame(height: 8)
                Text(SizeFormatter.string(fromBytes: size))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .frame(width: 78, alignment: .trailing)
                Text("\(share < 0.01 ? "<1" : "\(Int((share * 100).rounded()))") %")
                    .font(.sectrCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it in Storage")
        .accessibilityLabel("\(tree.name(of: ref)), \(SizeFormatter.string(fromBytes: size)), \(Int((share * 100).rounded())) percent of the scan")
        .accessibilityHint("Shows it in Storage")
    }

    /// "in Users ▸ alex": the folders above it, without the disk's own name.
    private func whereIs(tree: FileTree, ref: NodeRef) -> String {
        var names: [String] = []
        var cursor = tree.parentRef(of: ref)
        while let up = cursor, up != tree.rootRef {
            names.append(tree.name(of: up))
            cursor = tree.parentRef(of: up)
        }
        return names.isEmpty ? "on the startup disk" : "in " + names.reversed().joined(separator: " ▸ ")
    }

    // MARK: - Tiles

    private var lookTile: some View {
        let items = lookItems
        return OverviewTile(
            title: "Needs a look",
            symbol: "eye",
            color: .sectrAttention,
            value: Double(bytes(items)),
            format: { SizeFormatter.string(fromBytes: UInt64(max(0, $0))) },
            caption: items.isEmpty ? "No big developer or AI items to check." : "\(items.count) item\(items.count == 1 ? "" : "s") worth checking before you decide."
        ) {
            EmptyView()
        } actions: {
            if !items.isEmpty {
                tileButton("Review", systemImage: "list.bullet") { model.activeTab = .devBloat }
            }
        }
    }

    private var changeTile: some View {
        let report = model.diffReport
        let delta = report?.totalDeltaBytes ?? 0
        let grew = delta >= 0
        let tint: Color = report == nil ? .secondary : (grew ? .sectrGrowth : .sectrShrink)
        return OverviewTile(
            title: "Since the last scan",
            symbol: grew ? "arrow.up.right" : "arrow.down.right",
            color: tint,
            value: report == nil ? nil : Double(abs(delta)),
            format: { (grew ? "▲ +" : "▼ −") + SizeFormatter.string(fromBytes: UInt64(max(0, $0))) },
            caption: report.map { sinceText($0) } ?? "Growth shows up after your second scan."
        ) {
            Sparkline(values: history, color: tint)
                .frame(height: 34)
                .accessibilityHidden(true)
        } actions: {
            if report != nil {
                tileButton("See what changed", systemImage: "chart.line.uptrend.xyaxis") { model.activeTab = .snapshots }
            }
        }
    }

    private var reviewTile: some View {
        let count = model.reviewItems.count
        return OverviewTile(
            title: "Review List",
            symbol: "tray.full",
            color: .accentColor,
            value: Double(count),
            format: { "\(Int($0)) item\(Int($0) == 1 ? "" : "s")" },
            caption: count == 0 ? "Nothing is waiting. Nothing moves without your say." : "\(SizeFormatter.string(fromBytes: reviewBytes)) ready to move to the Trash when you confirm."
        ) {
            EmptyView()
        } actions: {
            if count > 0 {
                tileButton("Open", systemImage: "tray.full") { model.isReviewListExpanded = true }
            }
        }
    }

    /// The total size at each recorded scan of the same place, oldest first.
    private var history: [Double] {
        guard let root = model.diffReport?.current.rootPath else { return [] }
        return model.storedScans.filter { $0.rootPath == root }.sorted { $0.timestamp < $1.timestamp }.suffix(12).map { Double($0.totalAllocated) }
    }

    private func sinceText(_ report: SnapshotDiffReport) -> String {
        let days = max(1, Int((report.current.timestamp.timeIntervalSince(report.baseline.timestamp) / 86_400).rounded()))
        let when = report.baseline.timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted))
        return "Compared with \(when) · \(days) day\(days == 1 ? "" : "s") ago."
    }

    @ViewBuilder
    private func tileButton(_ title: String, systemImage: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 4)
        }
        .sectrGlassButton(prominent: prominent)
        .controlSize(.regular)
    }
}

// MARK: - One tile

/// A glass tile: a glossy round icon, one big number, one line of context, and the next step.
private struct OverviewTile<Middle: View, Actions: View>: View {
    let title: String
    let symbol: String
    let color: Color
    /// nil shows a dash (nothing to count yet).
    let value: Double?
    let format: (Double) -> String
    let caption: String
    @ViewBuilder let middle: () -> Middle
    @ViewBuilder let actions: () -> Actions

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(title)
                    .font(.headline)
                Spacer()
                GlossIcon(symbol: symbol, color: color)
            }
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if let value {
                        CountUp(target: value, format: format)
                    } else {
                        Text("—")
                    }
                }
                .font(.sectrHero.monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Text(caption)
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            middle()
            Spacer(minLength: 0)
            HStack(spacing: 8) { actions() }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(color.opacity(hovering ? 0.55 : 0.28), lineWidth: 1)
        }
        .shadow(color: color.opacity(hovering && !reduceMotion ? 0.28 : 0), radius: 18, y: 6)
        .scaleEffect(hovering && !reduceMotion ? 1.008 : 1)
        .animation(.smooth(duration: 0.2), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// A round, lit icon: a gradient sphere with a soft highlight and glow, the symbol in white on top.
private struct GlossIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.95), color.opacity(0.65)], center: .init(x: 0.35, y: 0.28),
                                     startRadius: 2, endRadius: 40))
            Circle()
                .fill(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0)], startPoint: .top, endPoint: .center))
                .padding(3)
                .mask(Circle().padding(1))
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
        }
        .frame(width: 40, height: 40)
        .shadow(color: color.opacity(0.45), radius: 8, y: 3)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// Tiles rise in one after another the first time the page appears; Reduce Motion shows them at once.
    func reveal(_ index: Int, _ appeared: Bool, _ reduceMotion: Bool) -> some View {
        opacity(reduceMotion || appeared ? 1 : 0)
            .offset(y: reduceMotion || appeared ? 0 : 14)
            .animation(.smooth(duration: 0.45).delay(Double(index) * 0.07), value: appeared)
    }
}

// MARK: - The disk ring

/// The disk as a glowing ring: safe to clear, needs a look, everything else, free. It draws itself clockwise
/// the first time it appears (all at once with Reduce Motion); the centre says how full the disk is.
private struct DiskRing: View {
    struct Part: Equatable {
        let label: String
        let bytes: UInt64
        let color: Color
    }

    let parts: [Part]
    let centreTop: String
    let centreBottom: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal: Double = 0

    private let lineWidth: CGFloat = 20
    /// A small gap between arcs (as a share of the circle), so neighbours read as separate.
    private let gap = 0.012

    var body: some View {
        let total = Double(max(1, parts.reduce(0 as UInt64) { $0 &+ $1.bytes }))
        var start = 0.0
        let arcs: [(Part, Double, Double)] = parts.filter { $0.bytes > 0 }.map { part in
            defer { start += Double(part.bytes) / total }
            return (part, start, start + Double(part.bytes) / total)
        }
        return ZStack {
            // The arcs start at the top, so only they are turned (the text stays upright).
            ZStack {
                Circle().stroke(Color.primary.opacity(0.06), lineWidth: lineWidth)
                ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                    let (part, from, to) = arc
                    RingArc(from: from + gap / 2, to: max(from + gap / 2, to - gap / 2), reveal: reduceMotion ? 1 : reveal)
                        .stroke(part.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .shadow(color: part.color.opacity(part.label == "Free" ? 0 : 0.55), radius: 9)
                }
            }
            .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(centreTop)
                    .font(.sectrDisplay.monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(centreBottom)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(lineWidth + 6)
        }
        .padding(lineWidth / 2)
        .onAppear {
            guard !reduceMotion else { reveal = 1; return }
            withAnimation(.easeInOut(duration: 1.1).delay(0.15)) { reveal = 1 }
        }
    }
}

/// An arc of the unit circle from `from` to `to` (0…1, clockwise from the top), drawn up to `reveal`.
private struct RingArc: Shape {
    var from: Double
    var to: Double
    var reveal: Double

    var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let end = min(to, reveal)
        guard end > from else { return Path() }
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                    startAngle: .degrees(from * 360), endAngle: .degrees(end * 360), clockwise: false)
        return path
    }
}

// MARK: - A small trend line

/// The total size at each recorded scan as a thin line with a soft fill and a dot on the latest.
private struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            if values.count >= 2, let lo = values.min(), let hi = values.max() {
                let span = max(hi - lo, 1)
                let points = values.enumerated().map { i, v in
                    CGPoint(x: geo.size.width * CGFloat(i) / CGFloat(values.count - 1),
                            y: geo.size.height * (1 - CGFloat((v - lo) / span)) * 0.84 + geo.size.height * 0.08)
                }
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    Path { p in
                        p.move(to: points[0])
                        points.dropFirst().forEach { p.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    if let last = points.last {
                        Circle().fill(color).frame(width: 7, height: 7).position(last)
                            .shadow(color: color.opacity(0.7), radius: 4)
                    }
                }
            }
        }
    }
}
