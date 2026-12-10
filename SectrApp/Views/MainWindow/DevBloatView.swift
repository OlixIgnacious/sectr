import SectrCore
import SwiftUI

public struct DevBloatView: View {
    @Bindable var model: AppModel
    @State private var selectedFilter: BloatFilter = .all
    @State private var showExcluded: Bool = false
    @State private var pendingCLIItem: (title: String, executable: String, args: [String], displayCmd: String, note: String)?
    @State private var pendingOllamaDelete: OllamaModelEntry?

    enum BloatFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case safeOnly = "Safe Only"
        case stale30 = "Stale (> 30d)"
        case ai = "AI & LLMs"
        case mobile = "Mobile"
        case dependencies = "Dependencies"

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
                heroSummaryHeader
                Divider()
                filterStrip
                Divider()

                if let res = model.cliCleanupResult {
                    cliResultBanner(res)
                    Divider()
                }

                let visible = filteredFindings
                if visible.isEmpty {
                    ContentUnavailableView(
                        "No Matching Artifacts",
                        systemImage: "sparkles",
                        description: Text("Try switching the filter or scanning your home/project directories.")
                    )
                } else {
                    findingsList(visible)
                }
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

    // MARK: - Hero Summary & Category Proportion Bar

    private var heroSummaryHeader: some View {
        let nonExcluded = model.devBloatFindings.filter { !$0.excludedByDefault }
        let safeTrashable = nonExcluded.filter { $0.safetyTier == .safeCache && $0.action == .trash }
        let safeBytes = safeTrashable.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
        let totalBytes = max(1, model.totalReclaimableBloatBytes)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Potentially Reclaimable Dev & AI Footprint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(SizeFormatter.string(fromBytes: model.totalReclaimableBloatBytes))
                            .font(.system(size: 26, weight: .bold).monospacedDigit())
                        Text("\(nonExcluded.count) items")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if safeBytes > 0 {
                            Text("• \(SizeFormatter.string(fromBytes: safeBytes)) safe caches")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.green)
                        }
                    }
                }

                Spacer()

                if !safeTrashable.isEmpty {
                    let allSafeStaged = safeTrashable.allSatisfy { model.isInReviewList($0.diskPath) }
                    Button {
                        model.stageAllSafeCaches()
                    } label: {
                        Label(
                            allSafeStaged ? "All Safe Caches Staged ✓" : "Stage All Safe Caches (\(SizeFormatter.string(fromBytes: safeBytes)))",
                            systemImage: allSafeStaged ? "checkmark.circle.fill" : "tray.and.arrow.down.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(allSafeStaged ? .green : .accentColor)
                    .disabled(allSafeStaged)
                }
            }

            // Segmented proportion bar across categories
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(BloatCategory.allCases) { cat in
                        let catBytes = nonExcluded
                            .filter { $0.category == cat }
                            .reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
                        if catBytes > 0 {
                            let frac = CGFloat(catBytes) / CGFloat(totalBytes)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(categoryColor(cat))
                                .frame(width: max(6, (geo.size.width - 12) * frac))
                        }
                    }
                }
            }
            .frame(height: 10)

            // Legend pills
            HStack(spacing: 14) {
                ForEach(BloatCategory.allCases) { cat in
                    let catBytes = nonExcluded
                        .filter { $0.category == cat }
                        .reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
                    if catBytes > 0 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(categoryColor(cat))
                                .frame(width: 8, height: 8)
                            Text("\(cat.rawValue): \(SizeFormatter.string(fromBytes: catBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private var filterStrip: some View {
        HStack(spacing: 8) {
            ForEach(BloatFilter.allCases) { filter in
                Button {
                    selectedFilter = filter
                } label: {
                    Text(filter.rawValue)
                        .font(.caption.weight(selectedFilter == filter ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            selectedFilter == filter ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.10),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                selectedFilter == filter ? Color.accentColor : Color.clear,
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Toggle("Show Excluded", isOn: $showExcluded)
                .toggleStyle(.checkbox)
                .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var filteredFindings: [DevBloatFinding] {
        model.devBloatFindings.filter { f in
            if !showExcluded && f.excludedByDefault { return false }
            switch selectedFilter {
            case .all: return true
            case .safeOnly: return f.safetyTier == .safeCache
            case .stale30: return f.isStale30Days
            case .ai: return f.category == .localAI
            case .mobile: return f.category == .mobile
            case .dependencies: return f.category == .dependencies || f.category == .packageManagers
            }
        }
    }

    private func findingsList(_ visible: [DevBloatFinding]) -> some View {
        List {
            ForEach(BloatCategory.allCases) { category in
                let items = visible.filter { $0.category == category }
                if !items.isEmpty {
                    let catTotal = items.reduce(0 as UInt64) { $0 &+ $1.allocatedSize }
                    Section {
                        ForEach(items) { finding in
                            findingRow(finding)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(categoryColor(category))
                                .frame(width: 8, height: 8)
                            Text(category.rawValue)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(SizeFormatter.string(fromBytes: catTotal))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func findingRow(_ finding: DevBloatFinding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(finding.ruleName)
                            .font(.system(size: 13, weight: .semibold))

                        safetyPill(finding.safetyTier)

                        if let age = finding.formattedAge {
                            Text(age)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(
                                    finding.isStale30Days ? Color.orange.opacity(0.15) : Color.secondary.opacity(0.12),
                                    in: Capsule()
                                )
                                .foregroundStyle(finding.isStale30Days ? .orange : .secondary)
                        }

                        if finding.excludedByDefault {
                            Text("Excluded by default")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                    }

                    Text(finding.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)

                    if let note = warningNote(for: finding.action) {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                Spacer()

                Text(SizeFormatter.string(fromBytes: finding.allocatedSize))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())

                actionControl(for: finding)
            }

            // Inline per-model breakdown for Ollama when models are detected
            if finding.ruleName == "Ollama Local Models" && !model.ollamaModels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.ollamaModels) { m in
                        HStack {
                            Image(systemName: "cpu")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(m.name)
                                .font(.caption.monospaced())
                            Spacer()
                            Text(m.sizeLabel)
                                .font(.caption.monospacedDigit())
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
        .padding(.vertical, 4)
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
            .font(.caption2.weight(.medium))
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
                    .font(.caption.weight(.medium))
                if !res.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(res.output.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            Spacer()
            Button("Dismiss") {
                model.cliCleanupResult = nil
            }
            .buttonStyle(.plain)
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.10))
    }
}
