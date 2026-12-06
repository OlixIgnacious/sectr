import SectrCore
import SwiftUI

public struct SnapshotDiffView: View {
    @Bindable var model: AppModel
    @State private var baselineID: Int64?
    @State private var currentID: Int64?
    @State private var filterMode: DiffFilter = .all

    enum DiffFilter: String, CaseIterable {
        case all = "All"
        case growth = "Growth"
        case shrink = "Shrinkage"
    }

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            controlsBar
            Divider()

            if let report = model.diffReport {
                if let warning = report.fdaMismatchWarning {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(warning)
                            .font(.caption)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }

                HStack {
                    Text("Net change (excluding system & snapshots):")
                        .foregroundStyle(.secondary)
                    // Arrow + sign, so colour isn't the only cue.
                    Label(
                        SizeFormatter.signedString(fromDelta: report.totalDeltaBytes),
                        systemImage: report.totalDeltaBytes > 0 ? "arrow.up" : "arrow.down"
                    )
                    .fontWeight(.semibold)
                    .foregroundStyle(report.totalDeltaBytes > 0 ? .red : .green)
                    .monospacedDigit()
                    .help("Tracks the top 4 folder levels and any folder of 50 MB or more")
                    Spacer()
                    Picker("Filter", selection: $filterMode) {
                        ForEach(DiffFilter.allCases, id: \.self) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                let filtered = report.entries.filter { entry in
                    switch filterMode {
                    case .all: return true
                    case .growth: return entry.isGrowth
                    case .shrink: return !entry.isGrowth
                    }
                }

                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No Directory Deltas",
                        systemImage: "checkmark.circle",
                        description: Text("No tracked folders changed between these two scans. Sectr tracks the top 4 folder levels and any folder of 50 MB or more.")
                    )
                } else {
                    List(filtered) { entry in
                        HStack(spacing: 12) {
                            Image(systemName: entry.isGrowth ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                                .foregroundStyle(entry.isGrowth ? .orange : .green)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.relativePath)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(entry.formattedDelta)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                if let curr = entry.currentBytes {
                                    Text(SizeFormatter.string(fromBytes: curr))
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                }
                                if let base = entry.baselineBytes {
                                    Text("was \(SizeFormatter.string(fromBytes: base))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .contextMenu {
                            Button("Reveal in Finder") {
                                FileActions.revealInFinder(path: entry.relativePath)
                            }
                            Button("Copy Path") {
                                FileActions.copyToPasteboard(entry.relativePath)
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            } else {
                ContentUnavailableView(
                    "Need Two Snapshots to Compare",
                    systemImage: "clock.arrow.2.circlepath",
                    description: Text("Run at least two scans of the same root to track what grew or shrank over time.")
                )
            }
        }
        .onAppear {
            syncDefaultSelection()
        }
        .onChange(of: model.storedScans) {
            syncDefaultSelection()
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 12) {
            Picker("Baseline", selection: $baselineID) {
                ForEach(model.storedScans) { scan in
                    Text(scanLabel(scan)).tag(Optional(scan.id))
                }
            }
            .frame(maxWidth: 320)

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)

            Picker("Current", selection: $currentID) {
                ForEach(model.storedScans) { scan in
                    Text(scanLabel(scan)).tag(Optional(scan.id))
                }
            }
            .frame(maxWidth: 320)

            Button("Compare") {
                if let b = baselineID, let c = currentID {
                    model.computeDiff(baselineID: b, currentID: c)
                }
            }
            .disabled(baselineID == nil || currentID == nil || baselineID == currentID)

            Spacer()
        }
        .padding(12)
    }

    private func scanLabel(_ scan: StoredScanRecord) -> String {
        let kind = scan.scanKind == .full ? "Full" : "Incremental"
        let fda = scan.fdaGranted ? "FDA" : "Limited"
        return "\(scan.rootPath) • \(scan.timestamp.formatted(date: .abbreviated, time: .shortened)) (\(kind), \(fda))"
    }

    private func syncDefaultSelection() {
        guard model.storedScans.count >= 2 else { return }
        if currentID == nil { currentID = model.storedScans[0].id }
        if baselineID == nil { baselineID = model.storedScans[1].id }
        if let b = baselineID, let c = currentID, b != c {
            model.computeDiff(baselineID: b, currentID: c)
        }
    }
}
