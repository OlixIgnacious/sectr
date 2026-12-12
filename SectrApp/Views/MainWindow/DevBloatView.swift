import SectrCore
import SwiftUI

public struct DevBloatView: View {
    @Bindable var model: AppModel
    @State private var selectedFilter: BloatFilter = .all
    /// The category opened from the overview; nil shows the overview.
    @State private var openCategory: BloatCategory?
    @State private var showExcluded: Bool = false
    @State private var hoveredCategory: BloatCategory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingCLIItem: (title: String, executable: String, args: [String], displayCmd: String, note: String)?
    @State private var pendingOllamaDelete: OllamaModelEntry?

    enum BloatFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case safeOnly = "Safe to remove"
        case stale30 = "Unused 30+ days"

        var id: String { rawValue }
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            if model.tree == nil {
                ContentUnavailableView(
                    "No Scan Loaded",
                    systemImage: "wrench.and.screwdriver",
                    description: Text("Scan Macintosh HD or a project folder to inspect reclaimable Dev & AI caches.")
                )
            } else if model.isShowingSummary {
                ContentUnavailableView {
                    Label("Rescan to Find Dev & AI Bloat", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Sectr keeps only a folder summary between launches. Dev & AI caches are found during a scan.")
                } actions: {
                    Button(model.rescanTitle) { model.rescan() }
                        .disabled(model.isScanning)
                }
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if let res = model.cliCleanupResult {
                            cliResultBanner(res)
                        }
                        if let category = openCategory {
                            categoryDetail(category)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        } else if model.devBloatFindings.isEmpty {
                            heroSummaryHeader
                            ContentUnavailableView(
                                "Nothing to Clean Up",
                                systemImage: "sparkles",
                                description: Text("No large developer or AI caches were found in this scan.")
                            )
                        } else {
                            heroSummaryHeader
                            categoryGrid
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                    }
                    .animation(.smooth(duration: 0.3), value: openCategory)
                    .frame(maxWidth: 920)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .confirmationDialog(
            pendingCLIItem?.title ?? "Run Cleanup Command",
            isPresented: Binding(
                get: { pendingCLIItem != nil },
                set: { if !$0 { pendingCLIItem = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = pendingCLIItem {
                Button("Run `\(item.displayCmd)`", role: .destructive) {
                    model.runDevCLICleanup(executablePath: item.executable, arguments: item.args)
                    pendingCLIItem = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingCLIItem = nil
                }
            }
        } message: {
            if let item = pendingCLIItem {
                Text(item.note)
            }
        }
        .confirmationDialog(
            "Remove Ollama Model?",
            isPresented: Binding(
                get: { pendingOllamaDelete != nil },
                set: { if !$0 { pendingOllamaDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let m = pendingOllamaDelete {
                Button("Run `ollama rm \(m.name)` (\(m.sizeLabel))", role: .destructive) {
                    model.removeOllamaModel(m.name)
                    pendingOllamaDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingOllamaDelete = nil
                }
            }
        } message: {
            Text("Safely deletes the model manifest and unreferenced shared blobs via Ollama.")
        }
    }

    // MARK: - Hero: the total, a ring by category, one safe action

    private var categoryTotals: [(category: BloatCategory, bytes: UInt64)] {
        let nonExcluded = model.devBloatFindings.filter { !$0.excludedByDefault }
        return BloatCategory.allCases.compactMap { cat in
            let bytes = nonExcluded.filter { $0.category == cat }.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
            return bytes > 0 ? (cat, bytes) : nil
        }
    }

    private var heroSummaryHeader: some View {
        let nonExcluded = model.devBloatFindings.filter { !$0.excludedByDefault }
        let safeTrashable = nonExcluded.filter { $0.safetyTier == .safeCache && $0.action == .trash }
        let safeBytes = safeTrashable.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
        let totals = categoryTotals

        return HStack(alignment: .center, spacing: 26) {
            CategoryRing(segments: totals.map { (Double($0.bytes), categoryColor($0.category)) },
                         total: model.totalReclaimableBloatBytes)
                .frame(width: 132, height: 132)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Found in developer & AI space")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    CountUp(target: Double(model.totalReclaimableBloatBytes)) { SizeFormatter.string(fromBytes: UInt64(max(0, $0))) }
                        .font(.sectrDisplay.monospacedDigit())
                    if safeBytes > 0 {
                        // The number people can act on right now leads; the rest needs a look first.
                        Text("\(SizeFormatter.string(fromBytes: safeBytes)) is safe to clear now")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.sectrShrink)
                        Text("\(nonExcluded.count) items · the rest needs a look first")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(nonExcluded.count) items · each needs a look first")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                // Legend: each category with its share.
                FlowLegend(items: totals.map { (categoryColor($0.category), $0.category.rawValue, SizeFormatter.string(fromBytes: $0.bytes)) })

                if !safeTrashable.isEmpty {
                    let allSafeStaged = safeTrashable.allSatisfy { model.isInReviewList($0.diskPath) }
                    Button {
                        model.stageAllSafeCaches()
                    } label: {
                        Label(allSafeStaged ? "Safe caches are on the Review List" : "Stage safe caches · \(SizeFormatter.string(fromBytes: safeBytes))",
                              systemImage: allSafeStaged ? "checkmark.circle.fill" : "tray.and.arrow.down.fill")
                            .padding(.horizontal, 4)
                    }
                    .sectrGlassButton(prominent: !allSafeStaged)
                    .tint(allSafeStaged ? .green : .accentColor)
                    .controlSize(.large)
                    .disabled(allSafeStaged)
                    .help("Adds only caches that rebuild themselves. Nothing is moved until you confirm in the Review List.")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var filterStrip: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(BloatFilter.allCases) { filter in
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { selectedFilter = filter }
                    } label: {
                        Text(filter.rawValue)
                            .font(.callout.weight(selectedFilter == filter ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background {
                                if selectedFilter == filter {
                                    Capsule().fill(Color.accentColor.opacity(0.85))
                                }
                            }
                            .foregroundStyle(selectedFilter == filter ? .white : .primary)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .sectrGlass()

            Spacer()

            Toggle("Show excluded", isOn: $showExcluded)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.callout)
        }
    }

    // MARK: - Overview: one tile per category

    private var categoryGrid: some View {
        let nonExcluded = model.devBloatFindings.filter { !$0.excludedByDefault }
        let tiles: [(BloatCategory, [DevBloatFinding])] = BloatCategory.allCases.compactMap { category in
            let items = nonExcluded.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
        // Rows of up to three; a short last row stretches so the grid never ends with a hole.
        let rows = stride(from: 0, to: tiles.count, by: 3).map { Array(tiles[$0 ..< min($0 + 3, tiles.count)]) }
        return VStack(spacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(row.enumerated()), id: \.element.0) { col, tile in
                        categoryTile(tile.0, items: tile.1, order: rowIndex * 3 + col)
                    }
                }
            }
        }
    }

    private func categoryTile(_ category: BloatCategory, items: [DevBloatFinding], order: Int) -> some View {
        let total = items.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
        let share = Double(total) / Double(max(1, model.totalReclaimableBloatBytes))
        let biggest = items.max { $0.allocatedSize < $1.allocatedSize }
        let safe = items.filter { $0.safetyTier == .safeCache }.count
        let color = categoryColor(category)

        return Button {
            selectedFilter = .all
            openCategory = category
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: categorySymbol(category))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(color.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.rawValue)
                        .font(.headline)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(SizeFormatter.string(fromBytes: total))
                            .font(.sectrHero.monospacedDigit())
                        Text("\(Int((share * 100).rounded())) %")
                            .font(.sectrCaption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(color.opacity(0.18), in: Capsule())
                            .help("Share of everything reclaimable here")
                    }
                }
                SafetyStrip(
                    safe: items.filter { $0.safetyTier == .safeCache }.reduce(0 as UInt64) { $0 &+ $1.allocatedSize },
                    review: items.filter { $0.safetyTier == .projectArtifact }.reduce(0 as UInt64) { $0 &+ $1.allocatedSize },
                    caution: items.filter { $0.safetyTier == .caution }.reduce(0 as UInt64) { $0 &+ $1.allocatedSize },
                    color: color,
                    order: order
                )
                Text(tileSummary(count: items.count, safe: safe, biggest: biggest))
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .sectrGlass(interactive: true, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .scaleEffect(hoveredCategory == category && !reduceMotion ? 1.015 : 1)
        .shadow(color: .black.opacity(hoveredCategory == category ? 0.28 : 0), radius: 14, y: 6)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hoveredCategory)
        .onHover { inside in
            if inside { hoveredCategory = category } else if hoveredCategory == category { hoveredCategory = nil }
        }
        .accessibilityLabel("\(category.rawValue), \(SizeFormatter.string(fromBytes: total)), \(items.count) items")
        .accessibilityHint("Shows the items")
    }

    private func tileSummary(count: Int, safe: Int, biggest: DevBloatFinding?) -> String {
        var parts = ["\(count) item\(count == 1 ? "" : "s")"]
        if safe > 0 { parts.append("\(safe) safe to remove") }
        var text = parts.joined(separator: " · ")
        if let biggest { text += "\nLargest: \(biggest.ruleName)" }
        return text
    }

    // MARK: - Detail: one category's items

    @ViewBuilder
    private func categoryDetail(_ category: BloatCategory) -> some View {
        let items = filteredFindings.filter { $0.category == category }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    openCategory = nil
                } label: {
                    Label("All categories", systemImage: "chevron.left")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .sectrGlass(interactive: true)
                .keyboardShortcut(.cancelAction)
                Spacer()
            }
            filterStrip
            if items.isEmpty {
                ContentUnavailableView("No Matching Items", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Try another filter."))
            } else {
                categoryCard(category, items: items)
            }
        }
    }

    // MARK: - Category cards

    private func categoryCard(_ category: BloatCategory, items: [DevBloatFinding]) -> some View {
        let total = items.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
        let largest = max(1, items.map(\.allocatedSize).max() ?? 1)
        let share = Double(total) / Double(max(1, model.totalReclaimableBloatBytes))
        let color = categoryColor(category)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: categorySymbol(category))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.rawValue)
                        .font(.headline)
                    Text("\(items.count) item\(items.count == 1 ? "" : "s") · \(Int((min(1, share) * 100).rounded())) % of the total")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(SizeFormatter.string(fromBytes: total))
                    .font(.sectrValueLarge.monospacedDigit())
            }
            .padding(.bottom, 12)

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, finding in
                    if index > 0 { Divider().opacity(0.5) }
                    findingRow(finding, color: color, fraction: Double(finding.allocatedSize) / Double(largest))
                }
            }
        }
        .padding(18)
        .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func categorySymbol(_ category: BloatCategory) -> String {
        switch category {
        case .localAI: "brain"
        case .mobile: "iphone.gen3"
        case .packageManagers: "shippingbox.fill"
        case .dependencies: "square.stack.3d.up.fill"
        case .containers: "cube.transparent.fill"
        }
    }

    private var filteredFindings: [DevBloatFinding] {
        model.devBloatFindings.filter { f in
            if !showExcluded && f.excludedByDefault { return false }
            switch selectedFilter {
            case .all: return true
            case .safeOnly: return f.safetyTier == .safeCache
            case .stale30: return f.isStale30Days
            }
        }
    }

    private func findingRow(_ finding: DevBloatFinding, color: Color, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(finding.ruleName)
                            .font(.system(size: 13, weight: .semibold))

                        safetyPill(finding.safetyTier)

                        if let age = finding.formattedAge {
                            Text(age)
                                .font(.sectrCaption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    finding.isStale30Days ? Color.sectrAttention.opacity(0.15) : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(finding.isStale30Days ? Color.sectrAttention : .secondary)
                        }

                        if finding.excludedByDefault {
                            Text("Excluded by default")
                                .font(.sectrCaption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                    }

                    Text(finding.displayPath)
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    // How big it is next to the biggest item in its category.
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

                    if let note = warningNote(for: finding.action) {
                        Text(note)
                            .font(.sectrCaption)
                            .foregroundStyle(.orange)
                    }
                }

                Spacer()

                Text(SizeFormatter.string(fromBytes: finding.allocatedSize))
                    .font(.sectrValue.monospacedDigit())
                    .frame(minWidth: 70, alignment: .trailing)

                actionControl(for: finding)
            }

            // Inline per-model breakdown for Ollama when models are detected
            if finding.ruleName == "Ollama Local Models" && !model.ollamaModels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.ollamaModels) { m in
                        HStack {
                            Image(systemName: "cpu")
                                .font(.sectrCaption)
                                .foregroundStyle(.secondary)
                            Text(m.name)
                                .font(.sectrCaption.monospaced())
                            Spacer()
                            Text(m.sizeLabel)
                                .font(.sectrCaption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            if model.isAppStoreEdition {
                                Button("Copy `rm`") {
                                    let cmd = "ollama rm \(m.name)"
                                    FileActions.copyToPasteboard(cmd)
                                    model.lastActionMessage = "Copied: \(cmd)"
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            } else {
                                Button("Remove") {
                                    pendingOllamaDelete = m
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            Button("What Is This?") { model.explain(finding.ref) }
            Divider()
            Button("Reveal in Finder") {
                FileActions.revealInFinder(path: finding.diskPath)
            }
            Button("Copy Path") {
                FileActions.copyToPasteboard(finding.displayPath)
            }
        }
    }

    private func safetyPill(_ tier: BloatSafetyTier) -> some View {
        let color: Color = switch tier {
        case .safeCache: .green
        case .projectArtifact: .blue
        case .caution: .orange
        }
        return Text(tier.rawValue)
            .font(.sectrCaption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
            .help(tierExplanation(tier))
            .accessibilityLabel("\(tier.rawValue). \(tierExplanation(tier))")
    }

    private func tierExplanation(_ tier: BloatSafetyTier) -> String {
        switch tier {
        case .safeCache:
            return "Rebuilt automatically by the tool that created it. Safe to remove; the next build or install may take longer."
        case .projectArtifact:
            return "Rebuildable, but needs a reinstall or rebuild in that project (for example npm install or pip install)."
        case .caution:
            return "May contain downloaded models or data that take a long time to get back. Never included in bulk actions."
        }
    }

    @ViewBuilder
    private func actionControl(for finding: DevBloatFinding) -> some View {
        switch finding.action {
        case .trash:
            let staged = model.isInReviewList(finding.diskPath)
            Button {
                if staged {
                    model.isReviewListExpanded = true
                } else {
                    // By path, not ref: the row's identity is its path, so a list refresh
                    // between render and click can't stage a different item.
                    model.addToReviewList(diskPath: finding.diskPath)
                }
            } label: {
                Label(staged ? "Staged" : "Stage", systemImage: staged ? "checkmark" : "tray.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .tint(staged ? .green : nil)
            .controlSize(.small)

        case .cliCommand(let exe, let args, let cmd, let note):
            if !model.isAppStoreEdition, let exe {
                Button("Run CLI…") {
                    pendingCLIItem = (finding.ruleName, exe, args, cmd, note)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("Copy Command") {
                    FileActions.copyToPasteboard(cmd)
                    model.lastActionMessage = "Copied: \(cmd)"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .revealOnly:
            Button("Reveal") {
                FileActions.revealInFinder(path: finding.diskPath)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func warningNote(for action: BloatActionType) -> String? {
        switch action {
        case .trash:
            return nil
        case .cliCommand(_, _, let cmd, let note):
            return "\(cmd) — \(note)"
        case .revealOnly(let note):
            return note
        }
    }

    private func categoryColor(_ cat: BloatCategory) -> Color {
        switch cat {
        case .localAI: return Color(hue: 0.77, saturation: 0.65, brightness: 0.88)
        case .mobile: return Color(hue: 0.56, saturation: 0.70, brightness: 0.88)
        case .packageManagers: return Color(hue: 0.42, saturation: 0.65, brightness: 0.80)
        case .dependencies: return Color(hue: 0.10, saturation: 0.75, brightness: 0.92)
        case .containers: return Color(hue: 0.96, saturation: 0.70, brightness: 0.88)
        }
    }

    private func cliResultBanner(_ res: CLICleanupResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: res.exitCode == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(res.exitCode == 0 ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(res.advisoryMessage.isEmpty ? "Command exited with code \(res.exitCode)" : res.advisoryMessage)
                    .font(.sectrCaption.weight(.medium))
                if !res.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(res.output.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.sectrCaption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            Spacer()
            Button("Dismiss") {
                model.cliCleanupResult = nil
            }
            .buttonStyle(.plain)
            .font(.sectrCaption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .sectrGlass(tint: (res.exitCode == 0 ? Color.green : Color.orange).opacity(0.15),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A ring split by category, with the total in the middle.
private struct CategoryRing: View {
    let segments: [(Double, Color)]
    let total: UInt64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep: Double = 0

    var body: some View {
        ZStack {
            RingCanvas(segments: segments, progress: reduceMotion ? 1 : sweep)
            VStack(spacing: 0) {
                CountUp(target: Double(total)) { SizeFormatter.string(fromBytes: UInt64(max(0, $0))) }
                    .font(.sectrTitle.monospacedDigit())
                Text("reclaimable")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
            }
        }
        // The ring draws itself once, clockwise from the top.
        .onAppear {
            guard !reduceMotion else { sweep = 1; return }
            withAnimation(.easeInOut(duration: 1.0).delay(0.1)) { sweep = 1 }
        }
    }
}

/// The ring itself, drawn up to `progress` of a full turn so it can sweep in.
private struct RingCanvas: View, @MainActor Animatable {
    let segments: [(Double, Color)]
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let total = max(segments.reduce(0) { $0 + $1.0 }, 1)
            let lineWidth: CGFloat = 16
            let radius = min(size.width, size.height) / 2 - lineWidth / 2
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let track = Path { $0.addArc(center: centre, radius: radius, startAngle: .zero, endAngle: .degrees(360), clockwise: false) }
            context.stroke(track, with: .color(.primary.opacity(0.08)), lineWidth: lineWidth)
            let gap = segments.count > 1 ? 2.5 : 0
            let limit = -90.0 + 360.0 * max(0, min(1, progress))
            var start = -90.0
            for (value, color) in segments {
                let sweep = value / total * 360
                defer { start += sweep }
                guard sweep > gap, start < limit else { continue }
                let end = min(start + sweep - gap / 2, limit)
                guard end > start + gap / 2 else { continue }
                let arc = Path {
                    $0.addArc(center: centre, radius: radius, startAngle: .degrees(start + gap / 2),
                              endAngle: .degrees(end), clockwise: false)
                }
                context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
        }
    }
}

/// Category chips that wrap onto more lines when the card is narrow.
private struct FlowLegend: View {
    let items: [(Color, String, String)]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { chips }
            VStack(alignment: .leading, spacing: 4) { chips }
        }
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            HStack(spacing: 6) {
                Circle().fill(item.0).frame(width: 8, height: 8)
                Text(item.1).foregroundStyle(.secondary)
                Text(item.2).monospacedDigit()
            }
            .font(.sectrCaption)
        }
    }
}


/// What a tile is made of, by how safe it is to remove: a cache that rebuilds itself, something to
/// look at first, and things to be careful with. Text under the bar says the same in words, so
/// color and fill are never the only signal.
private struct SafetyStrip: View {
    let safe: UInt64
    let review: UInt64
    let caution: UInt64
    let color: Color
    let order: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    private var segments: [(label: String, bytes: UInt64, opacity: Double)] {
        [("safe", safe, 1.0), ("check first", review, 0.7), ("careful", caution, 0.4)]
            .filter { $0.1 > 0 }
            .map { (label: $0.0, bytes: $0.1, opacity: $0.2) }
    }

    var body: some View {
        let parts = segments
        let total = Double(max(1, parts.reduce(0 as UInt64) { $0 &+ $1.bytes }))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let gaps = CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(parts, id: \.label) { part in
                        Capsule()
                            .fill(color.opacity(part.opacity))
                            .frame(width: max(6, (geo.size.width - gaps) * Double(part.bytes) / total))
                    }
                }
                .frame(width: geo.size.width, alignment: .leading)
                // Grows out from the left edge when the tile appears, tile by tile.
                .mask(alignment: .leading) {
                    Rectangle().frame(width: (reduceMotion || grown) ? geo.size.width : 0)
                }
            }
            .frame(height: 8)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            HStack(spacing: 10) {
                ForEach(parts, id: \.label) { part in
                    HStack(spacing: 4) {
                        Circle().fill(color.opacity(part.opacity)).frame(width: 6, height: 6)
                        Text("\(SizeFormatter.string(fromBytes: part.bytes)) \(part.label)")
                            .font(.sectrCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .onAppear {
            guard !reduceMotion else { grown = true; return }
            withAnimation(.spring(duration: 0.9, bounce: 0.12).delay(0.12 + Double(order) * 0.09)) { grown = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.map { "\(SizeFormatter.string(fromBytes: $0.bytes)) \($0.label)" }.joined(separator: ", "))
    }
}
