import SectrCore
import SwiftUI

public struct DevBloatView: View {
    @Bindable var model: AppModel
    @State private var pendingCLIItem: (finding: DevBloatFinding, executable: String, args: [String], displayCmd: String)?
    @State private var showExcluded: Bool = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let res = model.cliCleanupResult {
                cliResultBanner(res)
                Divider()
            }

            if model.overlay == nil {
                ContentUnavailableView(
                    "No Scan Loaded",
                    systemImage: "wrench.and.screwdriver",
                    description: Text("Scan Macintosh HD or a project folder to inspect reclaimable Dev & AI caches.")
                )
            } else if model.devBloatFindings.isEmpty {
                ContentUnavailableView(
                    "No Reclaimable Dev or AI Caches Found",
                    systemImage: "sparkles",
                    description: Text("No matching build artifacts, simulator caches, or local model stores above 1 MB.")
                )
            } else {
                findingsList
            }
        }
        .confirmationDialog(
            pendingCLIItem?.finding.ruleName ?? "Run Cleanup Command",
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
            if let item = pendingCLIItem,
               case .cliCommand(_, _, _, let warning) = item.finding.action {
                Text(warning)
            }
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reclaimable Dev & Local AI Artifacts")
                    .font(.headline)
                Text("Outermost matches only • Excludes ~/.Trash and cloud-only items • Xcode Archives excluded by default")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(SizeFormatter.string(fromBytes: model.totalReclaimableBloatBytes))
                .font(.title3.weight(.semibold).monospacedDigit())
            Toggle("Show Excluded", isOn: $showExcluded)
                .toggleStyle(.checkbox)
                .font(.caption)
        }
        .padding(12)
    }

    private var findingsList: some View {
        let visible = model.devBloatFindings.filter { showExcluded || !$0.excludedByDefault }
        return List {
            ForEach(BloatCategory.allCases) { category in
                let items = visible.filter { $0.category == category }
                if !items.isEmpty {
                    Section(category.rawValue) {
                        ForEach(items) { finding in
                            findingRow(finding)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func findingRow(_ finding: DevBloatFinding) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(finding.ruleName)
                        .font(.system(size: 13, weight: .semibold))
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
                .font(.system(size: 13, weight: .medium).monospacedDigit())

            actionControl(for: finding)
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Reveal in Finder") {
                FileActions.revealInFinder(path: finding.diskPath)
            }
            Button("Copy Path") {
                FileActions.copyToPasteboard(finding.displayPath)
            }
        }
    }

    @ViewBuilder
    private func actionControl(for finding: DevBloatFinding) -> some View {
        switch finding.action {
        case .trash:
            Button("Stage in Collector") {
                model.stageInCollector(finding.ref)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case .cliCommand(let exe, let args, let cmd, _):
            if let exe {
                Button("Run CLI…") {
                    pendingCLIItem = (finding, exe, args, cmd)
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
            Button("Reveal in Finder") {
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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.10))
    }
}
