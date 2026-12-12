import Charts
import SectrCore
import SwiftUI

/// Growth Diff: what grew and what shrank between two recorded scans of the same location.
public struct SnapshotDiffView: View {
    @Bindable var model: AppModel
    @State private var baselineID: Int64?
    @State private var currentID: Int64?
    @State private var filterMode: DiffFilter = .all
    @State private var showAll = false
    /// The full list of changes, one click from the charts.
    @State private var showsList = false

    enum DiffFilter: String, CaseIterable {
        case all = "All"
        case growth = "Grew"
        case shrink = "Shrank"
    }

    /// Rows shown before "Show all".
    private static let initialRows = 40

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if model.storedScans.count < 2 {
                ContentUnavailableView(
                    "Growth Diff Needs Two Scans",
                    systemImage: "chart.line.uptrend.xyaxis",
                    description: Text("Sectr records a scan each time it starts. Once there are two scans of the same location, this shows what grew and what shrank.")
                )
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if showsList {
                            listHeader
                            filterStrip
                            changesCard
                        } else {
                            heroCard
                            if let warning = model.diffReport?.fdaMismatchWarning {
                                notice(warning)
                            }
                            topChanges
                        }
                    }
                    .animation(.smooth(duration: 0.3), value: showsList)
                    .frame(maxWidth: 920)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear { syncDefaultSelection() }
        .onChange(of: model.storedScans) { syncDefaultSelection() }
        .onChange(of: baselineID) { compare() }
        .onChange(of: currentID) { compare() }
    }

    // MARK: - Hero

    private var heroCard: some View {
        let report = model.diffReport
        let delta = report?.totalDeltaBytes ?? 0
        let entries = report?.entries ?? []
        let grew = entries.filter(\.isGrowth).count
        let shrank = entries.count - grew

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.map { rangeText($0) } ?? "Pick two scans")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: delta > 0 ? "arrow.up.right" : delta < 0 ? "arrow.down.right" : "equal")
                            .font(.system(size: 26, weight: .bold))
                        if delta == 0 {
                            Text("No change")
                                .font(.sectrDisplay.monospacedDigit())
                        } else {
                            CountUp(target: Double(delta)) { SizeFormatter.signedString(fromDelta: Int64($0.rounded())) }
                                .font(.sectrDisplay.monospacedDigit())
                        }
                    }
                    .foregroundStyle(delta > 0 ? Color.sectrGrowth : delta < 0 ? Color.sectrShrink : Color.primary)
                    Text("\(grew) folder\(grew == 1 ? "" : "s") grew · \(shrank) shrank or went away")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 10)
                comparePickers
            }
            historyChart
                .frame(height: 120)
            if let caption = historyCaption {
                Text(caption)
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(22)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    /// "Between 4 Dec and 11 Dec (7 days)": the headline is about these two scans, nothing wider.
    private func rangeText(_ report: SnapshotDiffReport) -> String {
        let from = report.baseline.timestamp, to = report.current.timestamp
        let days = max(1, Int((to.timeIntervalSince(from) / 86_400).rounded()))
        let f = Date.FormatStyle(date: .abbreviated, time: .omitted)
        return "Between \(from.formatted(f)) and \(to.formatted(f)) · \(days) day\(days == 1 ? "" : "s")"
    }

    /// The chart spans every recorded scan while the headline spans two of them; say so.
    private var historyCaption: String? {
        let root = model.storedScans.first { $0.id == currentID }?.rootPath
        let points = model.storedScans.filter { root == nil || $0.rootPath == root }.sorted { $0.timestamp < $1.timestamp }
        guard let first = points.first, let last = points.last, points.count > 2 else { return nil }
        let change = Int64(clamping: last.totalAllocated) &- Int64(clamping: first.totalAllocated)
        let span = max(1, Int((last.timestamp.timeIntervalSince(first.timestamp) / 86_400).rounded()))
        return "The line is the total size at every scan (\(SizeFormatter.signedString(fromDelta: change)) over \(span) day\(span == 1 ? "" : "s")). The headline counts only the two highlighted scans."
    }

    /// "From [scan] to [scan]": menus that compare as soon as a scan is picked.
    private var comparePickers: some View {
        VStack(alignment: .trailing, spacing: 8) {
            scanMenu("From", selection: $baselineID)
            scanMenu("To", selection: $currentID)
        }
    }

    private func scanMenu(_ title: String, selection: Binding<Int64?>) -> some View {
        let chosen = model.storedScans.first { $0.id == selection.wrappedValue }
        return HStack(spacing: 8) {
            Text(title)
                .font(.sectrCaption)
                .foregroundStyle(.secondary)
            Menu {
                ForEach(model.storedScans) { scan in
                    Button(scanLabel(scan)) { selection.wrappedValue = scan.id }
                }
            } label: {
                Text(chosen.map(scanLabel) ?? "Choose a scan")
                    .font(.callout)
            }
            .menuStyle(.button)
            .fixedSize()
        }
    }

    /// Total size of each recorded scan of this location, with the two compared scans marked.
    private var historyChart: some View {
        let root = model.storedScans.first { $0.id == currentID }?.rootPath
        let points = model.storedScans
            .filter { root == nil || $0.rootPath == root }
            .sorted { $0.timestamp < $1.timestamp }
        let sizes = points.map { Double($0.totalAllocated) / 1e9 }
        let low = sizes.min() ?? 0, high = sizes.max() ?? 1
        let pad = max(0.5, (high - low) * 0.5)
        let floor = max(0, low - pad)
        return Chart {
            ForEach(points) { scan in
                AreaMark(x: .value("Scan", scan.timestamp),
                         yStart: .value("Floor", floor),
                         yEnd: .value("Size", Double(scan.totalAllocated) / 1e9))
                    .foregroundStyle(.linearGradient(colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)],
                                                     startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Scan", scan.timestamp), y: .value("Size", Double(scan.totalAllocated) / 1e9))
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.monotone)
                if scan.id == baselineID || scan.id == currentID {
                    PointMark(x: .value("Scan", scan.timestamp), y: .value("Size", Double(scan.totalAllocated) / 1e9))
                        .foregroundStyle(scan.id == currentID ? Color.orange : Color.secondary)
                        .symbolSize(60)
                        .annotation(position: .top, spacing: 4) {
                            Text(SizeFormatter.string(fromBytes: scan.totalAllocated))
                                .font(.sectrCaption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let gb = value.as(Double.self) {
                        // A narrow range puts ticks between whole GB; show a decimal then, so no two lines share a label.
                        Text(high + pad - floor < 4 ? String(format: "%.1f GB", gb) : "\(Int(gb.rounded())) GB")
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartYScale(domain: floor ... (high + pad))
        .accessibilityLabel("Total size over \(points.count) scans")
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .sectrGlass(tint: Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var filterStrip: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(DiffFilter.allCases, id: \.self) { filter in
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { filterMode = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.callout.weight(filterMode == filter ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background { if filterMode == filter { Capsule().fill(Color.accentColor.opacity(0.85)) } }
                            .foregroundStyle(filterMode == filter ? .white : .primary)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .sectrGlass()
            Spacer()
            Text("Tracks the top 4 folder levels and any folder of 50 MB or more")
                .font(.sectrCaption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Overview charts

    /// The folders that explain the change: biggest first, skipping a folder when one inside it
    /// accounts for most of its change (so Users › you › Documents shows once, as Documents).
    private func leaders(growth: Bool, limit: Int = 5) -> [SnapshotDiffEntry] {
        let all = (model.diffReport?.entries ?? []).filter { $0.isGrowth == growth && $0.sortMagnitude > 0 }
        var picked: [SnapshotDiffEntry] = []
        for entry in all.sorted(by: { $0.sortMagnitude > $1.sortMagnitude }) {
            let prefix = entry.relativePath.hasSuffix("/") ? entry.relativePath : entry.relativePath + "/"
            let inside = all.filter { $0.relativePath.hasPrefix(prefix) }
            // The deepest changed folders inside this one; if together they account for most of it,
            // they are the story and this folder is just their sum.
            let deepest = inside.filter { a in
                !inside.contains { $0.relativePath != a.relativePath && $0.relativePath.hasPrefix(a.relativePath + "/") }
            }
            let covered = deepest.reduce(0.0) { $0 + Double($1.sortMagnitude) }
            let explainedByChild = covered >= Double(entry.sortMagnitude) * 0.7
            if !explainedByChild { picked.append(entry) }
            if picked.count == limit { break }
        }
        return picked
    }

    @ViewBuilder
    private var topChanges: some View {
        let grew = leaders(growth: true), shrank = leaders(growth: false)
        let count = model.diffReport?.entries.count ?? 0
        if model.diffReport == nil {
            ProgressView().padding(30)
        } else if count == 0 {
            ContentUnavailableView("Nothing Changed", systemImage: "checkmark.circle",
                                   description: Text("No tracked folder changed between these two scans."))
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    barCard("Grew the most", entries: grew, color: .sectrGrowth)
                    barCard("Shrank the most", entries: shrank, color: .sectrShrink)
                }
                VStack(spacing: 14) {
                    barCard("Grew the most", entries: grew, color: .sectrGrowth)
                    barCard("Shrank the most", entries: shrank, color: .sectrShrink)
                }
            }
            Button {
                showAll = false
                showsList = true
            } label: {
                Label("See all \(count) changes", systemImage: "list.bullet")
                    .padding(.horizontal, 6)
            }
            .sectrGlassButton()
            .controlSize(.large)
        }
    }

    private func barCard(_ title: String, entries: [SnapshotDiffEntry], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            if entries.isEmpty {
                Text("Nothing")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                let extent = Double(max(1, entries.map { max($0.baselineBytes ?? 0, $0.currentBytes ?? 0, $0.sortMagnitude) }.max() ?? 1))
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text((entry.relativePath as NSString).lastPathComponent)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(deltaText(entry))
                                    .font(.callout.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(color)
                            }
                            ChangeBar(entry: entry, extent: extent, color: color, order: index)
                            Text(beforeAfter(entry))
                                .font(.sectrCaption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .help(entry.relativePath)
                        .contextMenu {
                            Button("Reveal in Finder") { FileActions.revealInFinder(path: entry.relativePath) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var listHeader: some View {
        HStack {
            Button {
                showsList = false
            } label: {
                Label("Overview", systemImage: "chevron.left")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .sectrGlass(interactive: true)
            .keyboardShortcut(.cancelAction)
            Spacer()
        }
    }

    // MARK: - Changes

    @ViewBuilder
    private var changesCard: some View {
        let entries = filteredEntries
        if model.diffReport == nil {
            ProgressView().padding(30)
        } else if entries.isEmpty {
            ContentUnavailableView(
                "Nothing Changed",
                systemImage: "checkmark.circle",
                description: Text("No tracked folder changed between these two scans.")
            )
            .padding(.top, 20)
        } else {
            let largest = max(1, entries.map(\.sortMagnitude).max() ?? 1)
            let shown = showAll ? entries : Array(entries.prefix(Self.initialRows))
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().opacity(0.5) }
                    changeRow(entry, fraction: Double(entry.sortMagnitude) / Double(largest))
                }
                if entries.count > shown.count {
                    Button("Show all \(entries.count) changes") { withAnimation { showAll = true } }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .padding(.top, 12)
                }
            }
            .padding(18)
            .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var filteredEntries: [SnapshotDiffEntry] {
        (model.diffReport?.entries ?? []).filter { entry in
            switch filterMode {
            case .all: true
            case .growth: entry.isGrowth
            case .shrink: !entry.isGrowth
            }
        }
    }

    private func changeRow(_ entry: SnapshotDiffEntry, fraction: Double) -> some View {
        let name = (entry.relativePath as NSString).lastPathComponent
        let parent = (entry.relativePath as NSString).deletingLastPathComponent
        let color: Color = entry.isGrowth ? .sectrGrowth : .sectrShrink
        let pill: String? = switch entry.kind {
        case .changed: nil
        case .grewPastThreshold: "New large folder"
        case .droppedBelowThresholdOrDeleted: "Shrank a lot or gone"
        }

        return HStack(spacing: 14) {
            Image(systemName: entry.isGrowth ? "arrow.up.right" : "arrow.down.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
                .background(color.opacity(0.14), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name.isEmpty ? entry.relativePath : name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let pill {
                        Text(pill)
                            .font(.sectrCaption.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(color.opacity(0.15), in: Capsule())
                            .foregroundStyle(color)
                    }
                }
                Text(parent)
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(color.opacity(0.85))
                            .frame(width: max(4, geo.size.width * min(1, fraction)))
                    }
                }
                .frame(height: 5)
                .frame(maxWidth: 360)
                .accessibilityHidden(true)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(deltaText(entry))
                    .font(.sectrValue.monospacedDigit())
                    .foregroundStyle(color)
                Text(beforeAfter(entry))
                    .font(.sectrCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .help(entry.formattedDelta)
        .contextMenu {
            Button("Reveal in Finder") { FileActions.revealInFinder(path: entry.relativePath) }
            Button("Copy Path") { FileActions.copyToPasteboard(entry.relativePath) }
        }
        .accessibilityElement(children: .combine)
    }

    private func deltaText(_ entry: SnapshotDiffEntry) -> String {
        switch entry.kind {
        case .changed(let delta): SizeFormatter.signedString(fromDelta: delta)
        case .grewPastThreshold(_, _, let maxDelta): "up to " + SizeFormatter.signedString(fromDelta: max(0, maxDelta))
        case .droppedBelowThresholdOrDeleted(_, _, let maxShrink): "up to " + SizeFormatter.signedString(fromDelta: -max(0, maxShrink))
        }
    }

    private func beforeAfter(_ entry: SnapshotDiffEntry) -> String {
        switch (entry.baselineBytes, entry.currentBytes) {
        case let (b?, c?): "\(SizeFormatter.string(fromBytes: b)) → \(SizeFormatter.string(fromBytes: c))"
        case let (nil, c?): "now \(SizeFormatter.string(fromBytes: c))"
        case let (b?, nil): "was \(SizeFormatter.string(fromBytes: b))"
        case (nil, nil): ""
        }
    }

    // MARK: - Selection

    private func scanLabel(_ scan: StoredScanRecord) -> String {
        let root = scan.isFullDataVolume || scan.rootPath == "/" ? "Macintosh HD" : (scan.rootPath as NSString).lastPathComponent
        let access = scan.fdaGranted ? "" : " · limited access"
        return "\(root) · \(scan.timestamp.formatted(date: .abbreviated, time: .shortened))\(access)"
    }

    private func syncDefaultSelection() {
        guard model.storedScans.count >= 2 else { return }
        if currentID == nil { currentID = model.storedScans[0].id }
        if baselineID == nil {
            // The previous scan of the same location, if there is one.
            let current = model.storedScans[0]
            baselineID = model.storedScans.dropFirst().first { $0.rootPath == current.rootPath }?.id ?? model.storedScans[1].id
        }
        compare()
    }

    private func compare() {
        guard let b = baselineID, let c = currentID, b != c else { return }
        showAll = false
        model.computeDiff(baselineID: b, currentID: c)
    }
}


/// One row's change drawn against what the folder was: the grey part is the size both scans share,
/// the colored part is what was added (or, for a shrink, the ghost of what went away). The numbers
/// beside it say the same, so the fill is never the only signal.
private struct ChangeBar: View {
    let entry: SnapshotDiffEntry
    let extent: Double
    let color: Color
    let order: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    /// (shared size, size that changed) in bytes.
    private var split: (Double, Double) {
        if let before = entry.baselineBytes, let after = entry.currentBytes {
            let kept = Double(min(before, after))
            return (kept, Double(max(before, after)) - kept)
        }
        return (0, Double(entry.sortMagnitude))
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let (kept, change) = split
            let keptWidth = width * kept / extent
            let changeWidth = max(5, width * change / extent)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.06))
                HStack(spacing: 0) {
                    Rectangle().fill(Color.primary.opacity(0.26)).frame(width: keptWidth)
                    Rectangle()
                        .fill(entry.isGrowth ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.35)))
                        .frame(width: changeWidth)
                        .overlay(alignment: .leading) {
                            // The edge between "was" and "now" stays visible.
                            Rectangle().fill(.white.opacity(0.55)).frame(width: 1)
                                .opacity(keptWidth > 0 ? 1 : 0)
                        }
                }
                .frame(width: min(width, keptWidth + changeWidth), alignment: .leading)
                .clipShape(Capsule())
                .mask(alignment: .leading) {
                    Rectangle().frame(width: (reduceMotion || grown) ? width : 0)
                }
            }
        }
        .frame(height: 8)
        .onAppear {
            guard !reduceMotion else { grown = true; return }
            withAnimation(.spring(duration: 0.8, bounce: 0.1).delay(0.1 + Double(order) * 0.07)) { grown = true }
        }
        .accessibilityHidden(true)
    }
}
