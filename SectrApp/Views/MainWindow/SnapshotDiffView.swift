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
                        heroCard
                        if let warning = model.diffReport?.fdaMismatchWarning {
                            notice(warning)
                        }
                        filterStrip
                        changesCard
                    }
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
                    Text(report.map { "Since \($0.baseline.timestamp.formatted(date: .abbreviated, time: .shortened))" } ?? "Pick two scans")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: delta > 0 ? "arrow.up.right" : delta < 0 ? "arrow.down.right" : "equal")
                            .font(.system(size: 26, weight: .bold))
                        Text(delta == 0 ? "No change" : SizeFormatter.signedString(fromDelta: delta))
                            .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    .foregroundStyle(delta > 0 ? Color.orange : delta < 0 ? Color.green : Color.primary)
                    Text("\(grew) folder\(grew == 1 ? "" : "s") grew · \(shrank) shrank or went away")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 10)
                comparePickers
            }
            historyChart
                .frame(height: 120)
        }
        .padding(22)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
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
                .font(.caption)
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
        return Chart {
            ForEach(points) { scan in
                AreaMark(x: .value("Scan", scan.timestamp), y: .value("Size", Double(scan.totalAllocated) / 1e9))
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
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel { if let gb = value.as(Double.self) { Text("\(Int(gb)) GB") } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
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
                .font(.caption)
                .foregroundStyle(.tertiary)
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
        let color: Color = entry.isGrowth ? .orange : .green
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
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(color.opacity(0.15), in: Capsule())
                            .foregroundStyle(color)
                    }
                }
                Text(parent)
                    .font(.caption)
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
                    .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(color)
                Text(beforeAfter(entry))
                    .font(.caption.monospacedDigit())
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
