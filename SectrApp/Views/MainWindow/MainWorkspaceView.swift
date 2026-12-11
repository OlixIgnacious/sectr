import AppKit
import SectrCore
import SwiftUI

public struct MainWorkspaceView: View {
    @Bindable var model: AppModel
    @State private var isSearchFocused: Bool = false
    /// App Store first run: explain what Sectr can see before the first Open panel.
    @AppStorage("hasSeenAccessExplainer") private var hasSeenAccessExplainer = false
    @State private var isShowingAccessExplainer = false
    /// Startup-disk capacity for the orb's level ring (a sub-millisecond `fstatfs`).
    @State private var diskCapacity: VolumeCapacity?
    /// When free space jumps (something was cleaned up), the orb calms down until this time.
    @State private var calmUntil: Date?

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if !APP_STORE
            if !model.isAppStoreEdition && !model.fdaGranted {
                fdaBanner
            }
            #endif
            if model.requiresFullRescanAlert {
                rescanBanner
            }
            if model.isShowingSummary, !model.isScanning, let meta = model.tree?.metadata {
                summaryBanner(meta)
            }
            if let msg = model.lastActionMessage {
                actionFeedbackBanner(msg)
            }

            switch model.activeTab {
            case .explorer:
                HSplitView {
                    chartArea
                        .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)

                    VStack(spacing: 0) {
                        diskOrbCard
                        Divider()
                        SidebarListView(model: model)
                    }
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 460, maxHeight: .infinity)
                }
            case .snapshots:
                SnapshotDiffView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .devBloat:
                DevBloatView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .cloud:
                if FeatureFlags.cloudAuditEnabled {
                    CloudSourcesView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HSplitView {
                        chartArea
                            .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)

                        VStack(spacing: 0) {
                            diskOrbCard
                            Divider()
                            SidebarListView(model: model)
                        }
                        .frame(minWidth: 300, idealWidth: 340, maxWidth: 460, maxHeight: .infinity)
                    }
                }
            }

            if model.isReviewListExpanded || !model.reviewItems.isEmpty {
                Divider()
                ReviewListDrawerView(model: model)
            }

            Divider()
            statusFooter
        }
        .navigationTitle("")
        // FSEvents are watched only while this window is open.
        .onAppear { model.setMainWindowVisible(true) }
        .task { await watchDiskCapacity() }
        .onChange(of: model.isScanning) { refreshDiskCapacity() }
        .onChange(of: model.lastActionMessage) { refreshDiskCapacity() }
        .onDisappear { model.setMainWindowVisible(false) }
        .sheet(isPresented: $model.isConfirmingTrash) {
            TrashConfirmationSheet(model: model)
        }
        .sheet(isPresented: $isShowingAccessExplainer) {
            AccessExplainerSheet {
                hasSeenAccessExplainer = true
                isShowingAccessExplainer = false
                // Let the sheet finish dismissing before the Open panel appears.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    runOpenPanel()
                }
            } onCancel: {
                isShowingAccessExplainer = false
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if model.isAppStoreEdition {
                    Button {
                        model.activeTab = .explorer
                        pickFolderAndScan()
                    } label: {
                        Label("Scan Folder or Volume", systemImage: "folder.badge.plus")
                    }
                    .help("Choose a folder or volume to scan")
                    .disabled(model.isScanning)

                    if !model.bookmarks.grantedLocations.isEmpty {
                        Menu {
                            ForEach(model.bookmarks.grantedLocations) { loc in
                                Button {
                                    model.activeTab = .explorer
                                    model.startScan(target: .folder(loc.url))
                                } label: {
                                    Label(loc.displayName, systemImage: "externaldrive")
                                }
                            }
                        } label: {
                            Label("Saved Locations", systemImage: "bookmark")
                        }
                        .help("Rescan previously granted folders or volumes")
                        .disabled(model.isScanning)
                    }
                } else {
                    Button {
                        model.activeTab = .explorer
                        model.startScan(target: .macintoshHD)
                    } label: {
                        Label("Scan Macintosh HD", systemImage: "internaldrive")
                    }
                    .help("Scan Macintosh HD")
                    .disabled(model.isScanning)

                    Button {
                        model.activeTab = .explorer
                        pickFolderAndScan()
                    } label: {
                        Label("Scan Folder", systemImage: "folder")
                    }
                    .help("Scan Folder…")
                    .disabled(model.isScanning)
                }
            }

            ToolbarItem(placement: .principal) {
                HStack(spacing: 2) {
                    ForEach(WorkspaceTab.visibleTabs, id: \.self) { tab in
                        Button {
                            model.activeTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 12, weight: model.activeTab == tab ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(model.activeTab == tab ? Color.accentColor.opacity(0.85) : Color.clear)
                                )
                                .foregroundStyle(model.activeTab == tab ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                TextField("Search files…", text: $model.searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)

                Button {
                    model.isReviewListExpanded.toggle()
                } label: {
                    if model.reviewItems.isEmpty {
                        Label("Review List", systemImage: "tray.full")
                    } else {
                        Label("Review List (\(model.reviewItems.count))", systemImage: "tray.full.fill")
                    }
                }
                .help("Show or hide the Review List")
            }
        }
    }

    @ViewBuilder
    private var chartArea: some View {
        if model.isScanning {
            VStack(spacing: 14) {
                DotOrbView(mood: .scanning)
                    .frame(width: 220, height: 220)
                    .accessibilityLabel("Scanning")

                if model.isBackgroundThrottledScan {
                    Text("Scanning slowly in background (low-priority I/O)…")
                        .font(.headline)
                } else {
                    Text("Scanning filesystem…")
                        .font(.headline)
                }

                if let waiting = model.scanPreflightMessage {
                    Label(waiting, systemImage: "lock.shield")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                    Text("Answer the macOS prompt to continue. Choosing \"Don't Allow\" skips that folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let prog = model.scanProgress {
                    Text("\(prog.filesScanned.formatted()) files • \(prog.directoriesScanned.formatted()) dirs • \(SizeFormatter.string(fromBytes: prog.bytesScanned))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(prog.currentPath)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 420)
                }

                Button("Cancel Scan") {
                    model.cancelActiveScan()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let tree = model.tree, let zoomRoot = model.zoomRoot {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Picker("View", selection: $model.chartMode) {
                        ForEach(ChartViewMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    Picker("Color", selection: $model.colorMode) {
                        ForEach(ChartColorMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    Spacer()

                    if model.breadcrumbs.count > 1 {
                        Button {
                            model.stepUp()
                        } label: {
                            Label("Up", systemImage: "arrow.up.left")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Toggle("Logical", isOn: $model.showLogicalSizes)
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .help("Toggle physical allocated blocks vs logical apparent file sizes")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))

                Divider()

                Group {
                    switch model.chartMode {
                    case .orbs:
                        OrbExplorerView(
                            tree: tree,
                            zoomRoot: zoomRoot,
                            colorMode: model.colorMode,
                            showLogicalSizes: model.showLogicalSizes,
                            onSelect: { model.selectedRef = $0 },
                            onDrillDown: { model.drillDown(to: $0) },
                            onStepUp: { model.stepUp() },
                            onStage: { model.addToReviewList($0) }
                        )
                    case .sunburst:
                        SunburstCanvasView(
                            tree: tree,
                            zoomRoot: zoomRoot,
                            colorMode: model.colorMode,
                            showLogicalSizes: model.showLogicalSizes,
                            onSelect: { model.selectedRef = $0 },
                            onDrillDown: { model.drillDown(to: $0) },
                            onStepUp: { model.stepUp() },
                            onStage: { model.addToReviewList($0) }
                        )
                    case .treemap:
                        TreemapCanvasView(
                            tree: tree,
                            zoomRoot: zoomRoot,
                            colorMode: model.colorMode,
                            showLogicalSizes: model.showLogicalSizes,
                            onSelect: { model.selectedRef = $0 },
                            onDrillDown: { model.drillDown(to: $0) },
                            onStage: { model.addToReviewList($0) }
                        )
                    }
                }
                .padding(12)
            }
        } else {
            VStack(spacing: 14) {
                DotOrbView(mood: orbMood, level: diskUsedFraction)
                    .frame(width: 260, height: 260)
                    .accessibilityElement()
                    .accessibilityLabel(diskUsageText ?? "Sectr")
                if let diskUsageText {
                    Text(diskUsageText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("Sectr Disk Analyzer")
                    .font(.title2.weight(.semibold))
                #if APP_STORE
                Text("Choose a folder or volume to see what's using space. Sectr only reads the locations you choose, and nothing is deleted without your confirmation.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                HStack(spacing: 12) {
                    Button("Choose Folder or Volume…") {
                        pickFolderAndScan()
                    }
                    .buttonStyle(.borderedProminent)

                    if let saved = model.bookmarks.grantedLocations.first {
                        Button("Scan \(saved.displayName)") {
                            model.startScan(target: .folder(saved.url))
                        }
                        .buttonStyle(.bordered)
                    }
                }
                #else
                Text("See what's using space on your Mac. Nothing is deleted without your confirmation.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Scan Macintosh HD") {
                        model.startScan(target: .macintoshHD)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Choose Folder…") {
                        pickFolderAndScan()
                    }
                    .buttonStyle(.bordered)
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Orb

    /// The orb beside the results: how full the startup disk is, live.
    private var diskOrbCard: some View {
        HStack(spacing: 14) {
            DotOrbView(mood: orbMood, level: diskUsedFraction)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Startup disk")
                    .font(.headline)
                if let cap = diskCapacity, let used = diskUsedFraction {
                    Text("\(Int((used * 100).rounded())) % used")
                        .font(.title3.weight(.semibold).monospacedDigit())
                    Text("\(SizeFormatter.string(fromBytes: cap.availableBytes)) available of \(SizeFormatter.string(fromBytes: cap.totalBytes))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var diskUsedFraction: Double? {
        guard let cap = diskCapacity, cap.totalBytes > 0 else { return nil }
        return Double(cap.usedBytes) / Double(cap.totalBytes)
    }

    private var diskUsageText: String? {
        guard let cap = diskCapacity, let used = diskUsedFraction else { return nil }
        return "\(Int((used * 100).rounded())) % of the startup disk used · \(SizeFormatter.string(fromBytes: cap.availableBytes)) available"
    }

    private var orbMood: DotOrbMood {
        if model.isScanning { return .scanning }
        if let calmUntil, calmUntil > Date() { return .calm }
        if let used = diskUsedFraction, used >= 0.9 { return .almostFull }
        return .idle
    }

    private func refreshDiskCapacity() {
        let fresh = VolumeTelemetry.statfsCapacity(path: "/")
        // More than 100 MB newly available: something was cleaned up, so let the orb settle for a moment.
        if let old = diskCapacity, let fresh, fresh.availableBytes > old.availableBytes + 100_000_000 {
            calmUntil = Date().addingTimeInterval(8)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8.5))
                calmUntil = nil
            }
        }
        diskCapacity = fresh
    }

    /// Re-reads capacity every 30 s while the window is open (cancelled with the view).
    private func watchDiskCapacity() async {
        while !Task.isCancelled {
            refreshDiskCapacity()
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private var fdaBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(.orange)
            Text("Full Disk Access is not enabled. Protected user folders (Desktop, Documents, Downloads, Containers, Mail, Photos) are skipped to avoid system prompts.")
                .font(.caption)
            Spacer()
            Button("Grant Full Disk Access") {
                FileActions.openFullDiskAccessSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    /// Launch shows the stored folder summary of the last scan until a new scan finishes.
    private func summaryBanner(_ meta: SnapshotMetadata) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.blue)
            Text("Showing the folder summary of your last scan (\(meta.timestamp.formatted(date: .abbreviated, time: .shortened))). Rescan to see files and add items to the Review List.")
                .font(.caption)
            Spacer()
            Button(model.rescanTitle) {
                model.rescan()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.10))
    }

    private var rescanBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.blue)
            Text("Some file changes couldn't be tracked while Sectr was away. Rescan to make sure the totals are exact.")
                .font(.caption)
            Spacer()
            Button(model.rescanTitle) {
                model.rescan()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(0.10))
    }

    private func actionFeedbackBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
            Spacer()
            if !model.lastTrashedItems.isEmpty {
                Button("Undo") {
                    model.undoLastTrash()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Put the items back where they were")
            }
            Button("Dismiss") {
                model.lastActionMessage = nil
            }
            .buttonStyle(.plain)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.12))
    }

    private var statusFooter: some View {
        HStack(spacing: 14) {
            if let meta = model.tree?.metadata {
                if meta.isSummary {
                    Text("Folder summary from \(meta.timestamp.formatted(.relative(presentation: .named)))")
                } else {
                    Text("Scanned in \(String(format: "%.2fs", meta.scanDurationSeconds))")
                    Text("•")
                    Text("\(model.tree?.nodeCount.formatted() ?? "0") entries")
                }

                if meta.inaccessibleCount > 0 {
                    Text("•")
                    let label = meta.fdaGranted ? "system-protected" : "skipped/protected"
                    Text("\(meta.inaccessibleCount) \(label)")
                        .foregroundStyle(.orange)
                }
                if meta.datalessDirCount > 0 || meta.datalessFileCount > 0 {
                    Text("•")
                    Text("\(meta.datalessFileCount) cloud files / \(meta.datalessDirCount) cloud dirs")
                        .foregroundStyle(.cyan)
                }
                if meta.localSnapshotCount > 0 {
                    Text("•")
                    Text("\(meta.localSnapshotCount) local snapshots")
                }
                if let purgeable = model.approximatePurgeableBytes {
                    Text("•")
                    Text("Purgeable (approx.): \(SizeFormatter.string(fromBytes: purgeable))")
                }
            } else if let banner = model.statusBanner {
                Text(banner)
            } else {
                Text("Ready")
            }
            Spacer()
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    public func pickFolderAndScan() {
        #if APP_STORE
        if !hasSeenAccessExplainer {
            isShowingAccessExplainer = true
            return
        }
        #endif
        runOpenPanel()
    }

    private func runOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        #if APP_STORE
        panel.prompt = "Grant & Scan"
        panel.message = "Choose any folder or Macintosh HD to grant Sectr access and start scanning."
        panel.directoryURL = URL(fileURLWithPath: Permissions.realHomeDirectory())
        #else
        panel.prompt = "Scan Folder"
        #endif
        if panel.runModal() == .OK, let url = panel.url {
            model.startScan(target: .folder(url))
        }
    }
}


/// App Store first run: explains access and the macOS privacy prompts before the first Open panel.
struct AccessExplainerSheet: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Choose what Sectr can see", systemImage: "lock.shield")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 10) {
                bullet("folder", "Sectr only reads the folders or volumes you choose in the next window. Choosing your Home folder gives the most complete picture.")
                bullet("hand.raised", "macOS may then ask about Desktop, Documents, Downloads, iCloud Drive or other apps' data. Any answer works: \"Don't Allow\" just skips that folder.")
                bullet("trash.slash", "Nothing is deleted unless you add it to the Review List and confirm Move to Trash. Items go to the Trash and can be put back.")
                bullet("network.slash", "Everything stays on this Mac. Sectr doesn't upload your file names or contents.")
            }

            HStack {
                Spacer()
                Button("Not Now", action: onCancel)
                Button("Choose Folder…", action: onContinue)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 20)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
