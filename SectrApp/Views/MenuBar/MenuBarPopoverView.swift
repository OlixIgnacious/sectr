import SectrCore
import SwiftUI

public struct MenuBarPopoverView: View {
    @Bindable var monitor: MenuBarMonitor
    @Bindable var model: AppModel
    let onOpenMainWindow: () -> Void
    let onPickFolder: () -> Void

    public init(
        monitor: MenuBarMonitor,
        model: AppModel,
        onOpenMainWindow: @escaping () -> Void,
        onPickFolder: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.model = model
        self.onOpenMainWindow = onOpenMainWindow
        self.onPickFolder = onPickFolder
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "chart.pie.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sectr Storage")
                        .font(.headline)
                    if let cap = monitor.volumeCapacity, cap.totalBytes > 0 {
                        let pct = Int((Double(cap.usedBytes) / Double(cap.totalBytes)) * 100)
                        Text("\(pct)% of \(SizeFormatter.string(fromBytes: cap.totalBytes)) used")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Open Window") {
                    onOpenMainWindow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let cap = monitor.volumeCapacity {
                VStack(alignment: .leading, spacing: 6) {
                    let usedFraction = cap.totalBytes > 0
                        ? Double(cap.usedBytes) / Double(cap.totalBytes)
                        : 0
                    ProgressView(value: usedFraction)
                        .tint(usedFraction > 0.88 ? .orange : .accentColor)

                    HStack {
                        Text("Used: \(SizeFormatter.string(fromBytes: cap.usedBytes))")
                        Spacer()
                        Text("Free: \(SizeFormatter.string(fromBytes: cap.availableBytes))")
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            if let lastSnap = model.overlay?.baseSnapshot {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Last scan: \(lastSnap.metadata.rootDisplayPath)")
                        .font(.caption.weight(.medium))
                    Text("\(lastSnap.nodeCount.formatted()) entries • \(lastSnap.metadata.timestamp.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let growth = model.latestGrowthHeadline {
                        Text("Since previous scan: \(growth)")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
            }

            Divider()

            VStack(spacing: 6) {
                if model.isAppStoreEdition {
                    if let saved = model.bookmarks.grantedLocations.first {
                        Button {
                            model.activeTab = .explorer
                            onOpenMainWindow()
                            model.startScan(target: .folder(saved.url))
                        } label: {
                            Label("Scan \(saved.displayName)", systemImage: "externaldrive")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }

                    Button {
                        model.activeTab = .explorer
                        onOpenMainWindow()
                        onPickFolder()
                    } label: {
                        Label("Choose Folder or Volume…", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                } else {
                    Button {
                        model.activeTab = .explorer
                        onOpenMainWindow()
                        model.startScan(target: .macintoshHD)
                    } label: {
                        Label("Scan Macintosh HD", systemImage: "internaldrive")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    Button {
                        model.activeTab = .explorer
                        onOpenMainWindow()
                        onPickFolder()
                    } label: {
                        Label("Scan Folder…", systemImage: "folder.badge.gearshape")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                Button {
                    model.activeTab = .devBloat
                    onOpenMainWindow()
                } label: {
                    HStack {
                        Label("Review Dev & AI Caches", systemImage: "wrench.and.screwdriver")
                        Spacer()
                        if model.totalReclaimableBloatBytes > 0 {
                            Text(SizeFormatter.string(fromBytes: model.totalReclaimableBloatBytes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                Toggle("Launch at Login", isOn: $monitor.launchAtLogin)
                Toggle("Show Free Space in Menu Bar", isOn: $monitor.showFreeSpaceInMenuBar)
                Toggle("Daily Background Scan", isOn: $monitor.backgroundDailyScanEnabled)
                if monitor.backgroundDailyScanEnabled {
                    Toggle("Only on AC Power", isOn: $monitor.backgroundACOnly)
                        .padding(.leading, 16)
                }
            }
            .font(.caption)
            .toggleStyle(.switch)
            .controlSize(.mini)

            Divider()

            HStack {
                Text("Sectr \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit Sectr") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            monitor.refreshCapacityFast()
        }
    }
}
