import AppKit
import SectrCore
import SwiftUI

public struct MainWorkspaceView: View {
    @Bindable var model: AppModel
    /// App Store first run: explain what Sectr can see before the first Open panel.
    @AppStorage("hasSeenAccessExplainer") private var hasSeenAccessExplainer = false
    @State private var isShowingAccessExplainer = false
    /// Startup-disk capacity for the orb's level ring (a sub-millisecond `fstatfs`).
    @State private var diskCapacity: VolumeCapacity?
    /// When free space jumps (something was cleaned up), the orb calms down until this time.
    @State private var calmUntil: Date?
    /// The item list, a glass panel over the chart; off unless you open it, remembered between launches.
    @AppStorage("sectr.itemList.visible") private var showsItemList = false
    @AppStorage(AppModel.Settings.Key.sky) private var showsSky = true
    @AppStorage(AppModel.Settings.Key.snow) private var allowsSnow = true
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var explainer = ItemExplainer()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The Full Disk Access notice can be dismissed; the skipped count in the status pill brings it back.
    @AppStorage("sectr.fdaBannerDismissed") private var fdaBannerDismissed = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            detailColumn
        }
        .navigationTitle("")
        // Reduce Motion: panels and notices appear without sliding or scaling.
        .transaction { if reduceMotion { $0.animation = nil } }
        // FSEvents are watched only while this window is open.
        .onAppear {
            model.setMainWindowVisible(true)
            model.applyAppearance()
            model.presentIntroIfDue()
        }
        .task { await watchDiskCapacity() }
        .onChange(of: model.isScanning) { refreshDiskCapacity() }
        .onChange(of: model.lastActionMessage) { refreshDiskCapacity() }
        .onDisappear { model.setMainWindowVisible(false) }
        .sheet(item: $model.helpSheet) { sheet in
            switch sheet {
            case .intro: IntroSheet { model.helpSheet = nil }
            case .shortcuts: ShortcutsSheet { model.helpSheet = nil }
            case .colors: ColorsHelpSheet { model.helpSheet = nil }
            }
        }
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
            ToolbarItem(placement: .navigation) {
                scanControl
            }

            ToolbarItemGroup(placement: .primaryAction) {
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

                if showsInspectorColumn {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) { showsItemList.toggle() }
                    } label: {
                        Label(showsItemList ? "Hide List" : "Show List", systemImage: "list.bullet")
                    }
                    .help(showsItemList ? "Hide the list of items" : "Show the items as a list")
                }
            }
        }
        .searchable(text: $model.searchQuery, placement: .toolbar, prompt: "Search files")
        // The sky runs up behind the toolbar, so the top of the window is the same colour as the rest of it. With the
        // sky turned off there is nothing behind it, so the toolbar keeps its own background.
        .toolbarBackgroundVisibility(showsSky ? .hidden : .automatic, for: .windowToolbar)
    }

    /// Click to rescan the last location; the menu chooses something else to scan.
    private var scanControl: some View {
        Menu {
            if model.isAppStoreEdition {
                ForEach(model.bookmarks.grantedLocations) { location in
                    Button {
                        model.activeTab = .explorer
                        model.startScan(target: .folder(location.url))
                    } label: {
                        Label(location.displayName, systemImage: "externaldrive")
                    }
                }
                if !model.bookmarks.grantedLocations.isEmpty { Divider() }
                Button("Choose a Folder or Volume…") {
                    model.activeTab = .explorer
                    pickFolderAndScan()
                }
            } else {
                Button {
                    model.activeTab = .explorer
                    model.startScan(target: .macintoshHD)
                } label: {
                    Label("Scan Macintosh HD", systemImage: "internaldrive")
                }
                Button {
                    model.activeTab = .explorer
                    pickFolderAndScan()
                } label: {
                    Label("Scan a Folder…", systemImage: "folder")
                }
            }
        } label: {
            Label(model.rescanTitle, systemImage: "arrow.clockwise")
        } primaryAction: {
            if model.lastScanTarget != nil || !model.isAppStoreEdition {
                model.rescan()
            } else {
                pickFolderAndScan()
            }
        }
        .help("\(model.rescanTitle) (⌘R). Hold for other locations.")
        .disabled(model.isScanning)
    }

    private func closeExplanation() {
        explainer.close()
        model.explainRequest = nil
    }

    // MARK: - Layout

    /// The glass sidebar: the sections of the app first, the startup disk as a compact card below.
    private var sidebar: some View {
        List(selection: tabSelection) {
            Section {
                ForEach(WorkspaceTab.visibleTabs, id: \.self) { tab in
                    sidebarRow(tab)
                        .tag(tab)
                }
            } header: {
                Text("Explore")
                    .font(.sectrCaption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .padding(.bottom, 8)
            }
        }
        // Room above "Explore": the list sat tight under the toolbar.
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 14) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 16) {
                // Overview shows the same disk as a big ring, so the small card would only repeat it.
                if model.activeTab != .overview {
                    diskOrbCard
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                }
                HStack {
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Chart style, colors, sizes and more (⌘,)")
                    Spacer()
                }
                .padding(.horizontal, 8)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 22)
            .animation(.smooth(duration: 0.25), value: model.activeTab == .overview)
        }
    }

    @ViewBuilder
    private func sidebarRow(_ tab: WorkspaceTab) -> some View {
        let label = Label(tab.rawValue, systemImage: tab.sidebarSymbol)
        switch tab {
        case .devBloat where model.totalReclaimableBloatBytes > 0:
            label.badge(Text(SizeFormatter.string(fromBytes: model.totalReclaimableBloatBytes)))
        default:
            label
        }
    }

    private var tabSelection: Binding<WorkspaceTab?> {
        Binding(
            get: { model.activeTab },
            set: { if let tab = $0 { model.activeTab = tab } }
        )
    }

    /// The tabs that show the chart, and so the item list beside it.
    private var showsInspectorColumn: Bool {
        guard model.tree != nil, !model.isScanning else { return false }
        switch model.activeTab {
        case .explorer: return true
        case .cloud: return !FeatureFlags.cloudAuditEnabled
        case .overview, .snapshots, .devBloat, .apps: return false
        }
    }

    /// Typing in the search field opens the list on its own: results have nowhere else to show.
    private var isSearchActive: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsItemPanel: Bool { showsInspectorColumn && (showsItemList || isSearchActive) }

    private var detailColumn: some View {
        workspaceContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The day/night sky instead of a flat background.
            .background {
                if showsSky {
                    SkyView(snow: allowsSnow, tint: model.activeTab.skyTint).ignoresSafeArea()
                }
            }
            .overlay(alignment: .topTrailing) {
                if explainer.isOpen {
                    ExplainPanel(
                        explainer: explainer,
                        canStage: !model.isShowingSummary,
                        onStage: { model.addToReviewList($0) },
                        onReveal: { FileActions.revealInFinder(path: $0) },
                        onClose: closeExplanation
                    )
                    .padding(.top, 52)
                    .padding(.trailing, showsItemPanel ? 12 + 340 + 10 : 12)
                    .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.28), value: explainer.isOpen)
            .animation(.smooth(duration: 0.28), value: explainer.phase)
            .onChange(of: model.explainRequest) { _, request in
                guard let request, let tree = model.tree else { return }
                explainer.explain(ItemFacts.gather(request.ref, tree: tree, model: model))
            }
            // A new scan replaces the tree the answer was about.
            .onChange(of: model.tree?.arenaID) { closeExplanation() }
            .overlay(alignment: .topTrailing) {
                if showsItemPanel {
                    VStack(spacing: 0) {
                        // Search results need the room; otherwise the selection is described first.
                        if !isSearchActive {
                            InspectorPanelView(model: model)
                            Divider()
                        }
                        SidebarListView(model: model)
                            .scrollContentBackground(.hidden)
                    }
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .frame(width: 340)
                        // A more solid backing, so text stays readable over bright chart colors.
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .padding(.top, 52)
                        .padding(.trailing, 12)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.3), value: showsItemPanel)
            // Notices, status and the Review List float on glass over the bottom of the content. This comes
            // after the panels above, so they sit in the space left above the dock and never behind it.
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
    }

    @ViewBuilder
    private var workspaceContent: some View {
        switch model.activeTab {
        case .overview:
            OverviewView(model: model, capacity: diskCapacity, diskDetails: AnyView(diskDetailsContent))
        case .explorer:
            chartArea
        case .snapshots:
            SnapshotDiffView(model: model)
        case .devBloat:
            DevBloatView(model: model)
        case .apps:
            AppsView(model: model)
        case .cloud:
            if FeatureFlags.cloudAuditEnabled {
                CloudSourcesView(model: model)
            } else {
                chartArea
            }
        }
    }

    // MARK: - Bottom dock (glass)

    @Namespace private var dockGlass

    private var bottomDock: some View {
        // One container so the Review capsule and panel morph into each other;
        // spacing 0 keeps the separate notices from melting together.
        SectrGlassContainer(spacing: 0) {
            VStack(spacing: 8) {
                toasts

                if model.isReviewListExpanded {
                    HStack {
                        Spacer(minLength: 0)
                        reviewPanel
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    statusPill
                    Spacer(minLength: 10)
                    if !model.isReviewListExpanded && !model.reviewItems.isEmpty {
                        reviewCapsule
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .animation(.smooth(duration: 0.32), value: model.isReviewListExpanded)
        .animation(.smooth(duration: 0.32), value: model.reviewItems.count)
        .animation(.smooth(duration: 0.32), value: model.lastActionMessage)
        .animation(.smooth(duration: 0.32), value: model.requiresFullRescanAlert)
        .animation(.smooth(duration: 0.32), value: model.isShowingSummary)
        // Action messages fade on their own; a Trash action keeps its Undo around longer.
        .task(id: model.lastActionMessage) {
            guard let message = model.lastActionMessage else { return }
            let hold: Duration = model.lastTrashedItems.isEmpty ? .seconds(8) : .seconds(20)
            try? await Task.sleep(for: hold)
            if !Task.isCancelled, model.lastActionMessage == message {
                model.lastActionMessage = nil
            }
        }
    }

    @ViewBuilder
    private var toasts: some View {
        #if !APP_STORE
        if !model.isAppStoreEdition && !model.fdaGranted && !fdaBannerDismissed {
            fdaBanner
        }
        #endif
        if model.requiresFullRescanAlert {
            rescanBanner
        }
        if let msg = model.lastActionMessage {
            actionFeedbackBanner(msg)
        }
    }

    /// One floating glass notice. `tint` marks warnings; plain notices stay untinted.
    private func toast<Actions: View>(
        _ symbol: String,
        _ text: String,
        tint: Color? = nil,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint ?? .secondary)
            Text(text)
                .font(.callout)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
                .controlSize(.small)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: 720)
        .sectrGlass(tint: tint?.opacity(0.18), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var reviewCapsule: some View {
        HStack(spacing: 12) {
            Button {
                model.isReviewListExpanded = true
            } label: {
                HStack(spacing: 7) {
                    // Bounces when something is added, so staging is noticed without opening the panel.
                    Image(systemName: "tray.full.fill")
                        .foregroundStyle(.tint)
                        .symbolEffect(.bounce, value: reduceMotion ? 0 : model.reviewItems.count)
                    Text("\(model.reviewItems.count) item\(model.reviewItems.count == 1 ? "" : "s")")
                        .fontWeight(.semibold)
                    Text(SizeFormatter.string(fromBytes: model.reviewTotalBytes))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the Review List")

            Divider()
                .frame(height: 16)

            Button(role: .destructive) {
                model.requestMoveToTrash()
            } label: {
                Label("Move to Trash…", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Review and confirm before anything is moved")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .sectrGlass(interactive: true)
        .sectrGlassID("review", in: dockGlass)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Review List")
    }

    private var reviewPanel: some View {
        ReviewListDrawerView(model: model)
            .frame(maxWidth: 680)
            .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .sectrGlassID("review", in: dockGlass)
            .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
    }

    // MARK: - Chart controls (glass)

    /// Colors can be changed from the chart itself, not only in Settings.
    private var colorsMenu: some View {
        Menu {
            Picker("Colors", selection: $model.colorMode) {
                ForEach(ChartColorMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(model.colorMode.rawValue, systemImage: "paintpalette")
                .font(.sectrCaption)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .sectrGlass(interactive: true)
        .help("Colors: \(model.colorMode.explanation)")
        .accessibilityLabel("Colors, \(model.colorMode.rawValue)")
    }

    /// Only where you are; chart style, colours and size measure live in Settings.
    private var chartControls: some View {
        HStack(alignment: .top, spacing: 10) {
            breadcrumbPill
            Spacer(minLength: 10)
            Picker("Chart", selection: $model.chartMode) {
                Image(systemName: "circle.hexagongrid").tag(ChartViewMode.orbs)
                    .accessibilityLabel("Orbs")
                    .help("Orbs")
                Image(systemName: "chart.pie").tag(ChartViewMode.sunburst)
                    .accessibilityLabel("Sunburst")
                    .help("Sunburst")
                Image(systemName: "square.grid.2x2").tag(ChartViewMode.treemap)
                    .accessibilityLabel("Treemap")
                    .help("Treemap")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Orbs, Sunburst or Treemap. More chart options are in Settings.")
            colorsMenu
            if model.showLogicalSizes {
                SettingsLink {
                    Label("Showing file sizes", systemImage: "doc.text.magnifyingglass")
                        .font(.sectrCaption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .sectrGlass(interactive: true)
                .help("Sizes are what files say they are, not the space they use. Change it in Settings ▸ Sizes.")
            }
        }
    }

    /// Where you are in the tree: Up, then the last three levels (earlier ones in a menu).
    @ViewBuilder
    private var breadcrumbPill: some View {
        if let tree = model.tree, !model.breadcrumbs.isEmpty {
            let crumbs = model.breadcrumbs
            let shown = Array(crumbs.suffix(3))
            HStack(spacing: 6) {
                if crumbs.count > 1 {
                    Button {
                        model.stepUp()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Up one level (Esc)")
                    .accessibilityLabel("Up one level")
                }
                if crumbs.count > shown.count {
                    Menu {
                        ForEach(Array(crumbs.dropLast(shown.count).enumerated()), id: \.offset) { _, ref in
                            Button(tree.name(of: ref)) { model.drillDown(to: ref) }
                        }
                    } label: {
                        Text("…")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { idx, ref in
                    if idx > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    let isLast = idx == shown.count - 1
                    Button(tree.name(of: ref)) {
                        model.drillDown(to: ref)
                    }
                    .buttonStyle(.plain)
                    .fontWeight(isLast ? .semibold : .regular)
                    .foregroundStyle(isLast ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
                    .fixedSize(horizontal: shown.count == 1, vertical: false)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .sectrGlass(interactive: true)
            .animation(.smooth(duration: 0.25), value: crumbs.count)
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
                        .foregroundStyle(Color.sectrAttention)
                    Text("Answer the macOS prompt to continue. Choosing \"Don't Allow\" skips that folder.")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }

                if let prog = model.scanProgress {
                    Text("\(prog.filesScanned.formatted()) files • \(prog.directoriesScanned.formatted()) dirs • \(SizeFormatter.string(fromBytes: prog.bytesScanned))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(prog.currentPath)
                        .font(.sectrCaption)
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
            ZStack(alignment: .top) {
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
                            onEscape: { model.escape() },
                            onStage: { model.addToReviewList($0) },
                            onExplain: { model.explain($0) },
                            canStepUp: model.breadcrumbs.count > 1,
                            selectedRef: model.selectedRef,
                            onMove: { model.moveSelection(by: $0, among: $1) },
                            onOpenSelection: { model.openSelection() }
                        )
                    case .sunburst:
                        Sunburst3DView(
                            tree: tree,
                            zoomRoot: zoomRoot,
                            colorMode: model.colorMode,
                            showLogicalSizes: model.showLogicalSizes,
                            onSelect: { model.selectedRef = $0 },
                            onDrillDown: { model.drillDown(to: $0) },
                            onStepUp: { model.stepUp() },
                            onEscape: { model.escape() },
                            onStage: { model.addToReviewList($0) },
                            onExplain: { model.explain($0) },
                            canStepUp: model.breadcrumbs.count > 1,
                            selectedRef: model.selectedRef,
                            onMove: { model.moveSelection(by: $0, among: $1) },
                            onOpenSelection: { model.openSelection() }
                        )
                    case .treemap:
                        TreemapCanvasView(
                            tree: tree,
                            zoomRoot: zoomRoot,
                            colorMode: model.colorMode,
                            showLogicalSizes: model.showLogicalSizes,
                            onSelect: { model.selectedRef = $0 },
                            onDrillDown: { model.drillDown(to: $0) },
                            onStage: { model.addToReviewList($0) },
                            onExplain: { model.explain($0) },
                            selectedRef: model.selectedRef,
                            onMove: { model.moveSelection(by: $0, among: $1) },
                            onOpenSelection: { model.openSelection() },
                            onStepUp: { model.stepUp() },
                            onEscape: { model.escape() },
                            canStepUp: model.breadcrumbs.count > 1
                        )
                    }
                }
                // Room for the floating controls; the chart itself stays plain content.
                .padding(EdgeInsets(top: 50, leading: 12, bottom: 8, trailing: 12))

                chartControls
                    .padding(.horizontal, 12)
                    .padding(.top, 10)

                // What the colors mean, when they mean something.
                if model.colorMode != .folders {
                    ChartLegendView(mode: model.colorMode)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        // Clear of the chart's own info card (bottom left) and the item list (right).
                        .padding(.leading, 12)
                        .padding(.bottom, 12)
                        .padding(.trailing, showsItemPanel ? 12 + 340 + 10 : 12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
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

    @State private var showsDiskDetails = false

    /// The startup disk in one compact card: a small live orb and the two numbers that matter.
    /// Capacity detail is one click away.
    private var diskOrbCard: some View {
        Button {
            showsDiskDetails.toggle()
        } label: {
            HStack(spacing: 12) {
                DotOrbView(mood: orbMood, level: diskUsedFraction)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let cap = diskCapacity, let used = diskUsedFraction {
                        Text("\(Int((used * 100).rounded())) % used")
                            .font(.sectrValue.monospacedDigit())
                        Text("\(SizeFormatter.string(fromBytes: cap.availableBytes)) free")
                            .font(.sectrCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Startup disk")
                            .font(.sectrValue)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .sectrGlass(interactive: true, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .popover(isPresented: $showsDiskDetails, arrowEdge: .trailing) { diskDetailsContent }
        .accessibilityLabel(diskUsageText ?? "Startup disk")
        .accessibilityHint("Shows capacity details")
    }

    /// Capacity, used and available, and why a scan can find less than the disk says: shown from the sidebar
    /// card and from the Overview ring.
    @ViewBuilder
    private var diskDetailsContent: some View {
        if let cap = diskCapacity {
            VStack(alignment: .leading, spacing: 8) {
                Text("Startup disk").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    detailRow("Capacity", SizeFormatter.string(fromBytes: cap.totalBytes))
                    detailRow("Used", SizeFormatter.string(fromBytes: cap.usedBytes))
                    detailRow("Available", SizeFormatter.string(fromBytes: cap.availableBytes))
                }
                .font(.callout)
                if let r = reconciliation { reconciliationBlock(r) }
            }
            .padding(16)
        }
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
        let fresh = model.demoCapacity ?? VolumeTelemetry.statfsCapacity(path: "/")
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
        toast("exclamationmark.shield.fill",
              "Full Disk Access is off, so protected folders (Desktop, Documents, Downloads, Containers, Mail, Photos) are skipped.",
              tint: .orange) {
            Button("Grant Full Disk Access") {
                FileActions.openFullDiskAccessSettings()
            }
            .buttonStyle(.bordered)
            Button {
                withAnimation { fdaBannerDismissed = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss. Click the skipped count in the status bar to see this again.")
            .accessibilityLabel("Dismiss")
        }
    }

    private var rescanBanner: some View {
        toast("arrow.triangle.2.circlepath",
              "Some file changes couldn't be tracked while Sectr was away. Rescan to make sure the totals are exact.",
              tint: .blue) {
            Button(model.rescanTitle) {
                model.rescan()
            }
            .buttonStyle(.bordered)
        }
    }

    private func actionFeedbackBanner(_ message: String) -> some View {
        toast("info.circle.fill", message) {
            if !model.lastTrashedItems.isEmpty, message == model.undoableMessage {
                Button("Undo") {
                    model.undoLastTrash()
                }
                .buttonStyle(.bordered)
                .help("Put the items back where they were")
            }
            Button {
                model.lastActionMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
    }

    @State private var showsScanDetails = false

    /// Only what you act on sits in the pill: how fresh the data is and what was skipped.
    /// The rest (timings, counts, snapshots) is one click away.
    private var statusPill: some View {
        HStack(spacing: 10) {
            if let meta = model.tree?.metadata {
                if meta.isSummary {
                    Text("Folder summary from \(meta.timestamp.formatted(.relative(presentation: .named)))")
                    Button(model.rescanTitle) { model.rescan() }
                        .buttonStyle(.link)
                        .disabled(model.isScanning)
                        .help("Rescan to see files and add items to the Review List.")
                } else {
                    Text("Scanned \(meta.timestamp.formatted(.relative(presentation: .named)))")
                }

                if meta.inaccessibleCount > 0 {
                    Text("•")
                    let label = meta.fdaGranted ? "system-protected" : "skipped/protected"
                    Button {
                        withAnimation { fdaBannerDismissed = false }
                    } label: {
                        Text("\(meta.inaccessibleCount) \(label)")
                            .foregroundStyle(Color.sectrAttention)
                    }
                    .buttonStyle(.plain)
                    .help(meta.fdaGranted ? "Protected by macOS itself" : "Protected folders were skipped. Click for how to include them.")
                }

                Button {
                    showsScanDetails.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain)
                .help("Scan details")
                .accessibilityLabel("Scan details")
                .popover(isPresented: $showsScanDetails, arrowEdge: .top) { scanDetails(meta) }
            } else if let banner = model.statusBanner {
                Text(banner)
            } else {
                Text("Ready")
            }
        }
        .font(.sectrCaption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .sectrGlass()
    }

    /// Used space on the disk against what this scan found, when both are comparable.
    private var reconciliation: ScanReconciliation? {
        guard let tree = model.tree, let cap = diskCapacity else { return nil }
        let meta = tree.metadata
        return ScanReconciliation.make(
            usedBytes: cap.usedBytes,
            scannedBytes: tree.allocatedSize(of: tree.rootRef),
            isWholeVolumeScan: meta.isFullDataVolume,
            isSummary: meta.isSummary,
            purgeableBytes: meta.approximatePurgeableBytes ?? model.approximatePurgeableBytes,
            localSnapshotCount: meta.localSnapshotCount,
            inaccessibleCount: meta.inaccessibleCount,
            fdaGranted: meta.fdaGranted
        )
    }

    private func explanation(for possible: ScanReconciliation.Possible) -> String {
        switch possible {
        case .purgeable(let bytes): "about \(SizeFormatter.string(fromBytes: bytes)) macOS can give back when it needs room"
        case .localSnapshots(let count): "\(count) local snapshot\(count == 1 ? "" : "s") still holding deleted files"
        case .skippedFolders(let count): "\(count) folder\(count == 1 ? "" : "s") skipped without Full Disk Access"
        case .systemProtected(let count): "\(count) folder\(count == 1 ? "" : "s") macOS protects itself"
        }
    }

    /// "Why the disk says more than the chart", in the words of what was measured. Never claims a cause.
    @ViewBuilder
    private func reconciliationBlock(_ r: ScanReconciliation) -> some View {
        Divider()
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            detailRow("Used on disk", SizeFormatter.string(fromBytes: r.usedOnDisk))
            detailRow("Found by the scan", SizeFormatter.string(fromBytes: r.scanned))
            detailRow("Not in the chart", SizeFormatter.string(fromBytes: r.notScanned), color: .sectrAttention)
        }
        .font(.callout)
        VStack(alignment: .leading, spacing: 3) {
            Text(r.possible.isEmpty
                 ? "macOS keeps some space (system files, caches, snapshots) that a folder scan can't see."
                 : "That gap may include:")
                .font(.sectrCaption)
                .foregroundStyle(.secondary)
            ForEach(r.possible, id: \.self) { item in
                Text("• " + explanation(for: item))
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
            }
        }
        // The popover inherits the status pill's one-line limit; this note needs to wrap.
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 300, alignment: .leading)
    }

    private func scanDetails(_ meta: SnapshotMetadata) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scan details").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                if !meta.isSummary {
                    detailRow("Scanned in", String(format: "%.2f s", meta.scanDurationSeconds))
                    detailRow("Entries", model.tree?.nodeCount.formatted() ?? "0")
                }
                detailRow("Taken", meta.timestamp.formatted(date: .abbreviated, time: .shortened))
                if meta.inaccessibleCount > 0 {
                    detailRow(meta.fdaGranted ? "System-protected" : "Skipped or protected", "\(meta.inaccessibleCount)")
                }
                if meta.datalessDirCount > 0 || meta.datalessFileCount > 0 {
                    detailRow("In iCloud only", "\(meta.datalessFileCount) files, \(meta.datalessDirCount) folders", color: .sectrCloud)
                }
                if meta.localSnapshotCount > 0 {
                    detailRow("Local snapshots", "\(meta.localSnapshotCount)")
                }
                if let purgeable = model.approximatePurgeableBytes {
                    detailRow("Purgeable (approx.)", SizeFormatter.string(fromBytes: purgeable))
                }
            }
            .font(.callout)
            if let r = reconciliation { reconciliationBlock(r) }
        }
        .padding(16)
        .frame(minWidth: 280)
    }

    private func detailRow(_ title: String, _ value: String, color: Color = .primary) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit().foregroundStyle(color).gridColumnAlignment(.trailing)
        }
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

private extension WorkspaceTab {
    /// Each section's mood for the sky behind it; Storage keeps the plain sky.
    var skyTint: SkyTintStyle {
        switch self {
        case .overview: .violet
        case .explorer, .cloud: .none
        case .snapshots: .cyan
        case .devBloat: .emerald
        case .apps: .rose
        }
    }

    var sidebarSymbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .explorer: "internaldrive"
        case .snapshots: "chart.line.uptrend.xyaxis"
        case .devBloat: "hammer"
        case .apps: "square.stack.3d.up"
        case .cloud: "icloud"
        }
    }
}
