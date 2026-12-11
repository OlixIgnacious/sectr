import SectrCore
import SwiftUI

public struct SidebarListView: View {
    @Bindable var model: AppModel
    @State private var hoveredRef: NodeRef?
    @State private var showsEmpty = false

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let tree = model.tree, let zoomRoot = model.zoomRoot {
                if model.hasStaleChanges(around: zoomRoot) {
                    staleNotice(tree: tree, zoomRoot: zoomRoot)
                    Divider()
                }

                if !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResultsList(tree: tree)
                } else {
                    childrenList(tree: tree, zoomRoot: zoomRoot)
                }
            } else {
                ContentUnavailableView(
                    "No Scan Loaded",
                    systemImage: "internaldrive",
                    description: Text("Scan Macintosh HD or choose a folder to inspect storage.")
                )
            }
        }
    }

    /// Some folders here changed after the scan and were too large to refresh automatically.
    private func staleNotice(tree: FileTree, zoomRoot: NodeRef) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
            Text(model.isShowingSummary
                 ? "Some folders changed since this summary was saved."
                 : "Some folders here changed since the scan.")
                .font(.sectrCaption)
            Spacer()
            // A change marked on the scan root could be anywhere: only a rescan clears it.
            if model.isShowingSummary || zoomRoot == tree.rootRef || model.isScanRootStale {
                Button(model.rescanTitle) { model.rescan() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isScanning)
            } else {
                Button("Refresh \(tree.name(of: zoomRoot))") { model.refreshFolder(zoomRoot) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }

    private func childrenList(tree: FileTree, zoomRoot: NodeRef) -> some View {
        let children = tree.children(of: zoomRoot)
        let parentTotal = max(1, model.effectiveSize(of: zoomRoot))
        let midFractions = computeMidFractions(children: children, total: parentTotal)
        let indexed = Array(children.enumerated())
        let sized = indexed.filter { model.effectiveSize(of: $0.element) > 0 }
        let empty = indexed.filter { model.effectiveSize(of: $0.element) == 0 }

        return List(selection: $model.selectedRef) {
            ForEach(sized, id: \.element) { idx, ref in
                childRow(tree: tree, ref: ref, idx: idx, parentTotal: parentTotal, midFraction: midFractions[idx])
            }
            if !empty.isEmpty {
                Button {
                    withAnimation(.smooth(duration: 0.2)) { showsEmpty.toggle() }
                } label: {
                    Label("\(empty.count) empty or system item\(empty.count == 1 ? "" : "s")",
                          systemImage: showsEmpty ? "chevron.down" : "chevron.right")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Items that take no space on disk")
                if showsEmpty {
                    ForEach(empty, id: \.element) { idx, ref in
                        childRow(tree: tree, ref: ref, idx: idx, parentTotal: parentTotal, midFraction: midFractions[idx])
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func childRow(tree: FileTree, ref: NodeRef, idx: Int, parentTotal: UInt64, midFraction: Double) -> some View {
        let node = tree.node(at: ref)
        let size = model.effectiveSize(of: ref)
        let share = Double(size) / Double(parentTotal)
        let swatch = ChartPalette.color(
            depth: 0,
            siblingIndex: idx,
            angleFraction: midFraction,
            mode: model.colorMode,
            flags: node?.flags ?? [],
            modTime: node?.modTime ?? 0,
            isOther: false
        )
        let isHovered = hoveredRef == ref

        return HStack(spacing: 8) {
            Circle()
                .fill(swatch)
                .frame(width: 9, height: 9)

            Image(systemName: iconName(for: node))
                .foregroundStyle(iconColor(for: node))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 3) {
                Text(tree.name(of: ref))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let badge = statusBadge(for: node, fdaGranted: model.fdaGranted) {
                    Text(badge)
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
                if model.isStale(ref) {
                    Label("Changed since scan", systemImage: "arrow.triangle.2.circlepath")
                        .font(.sectrCaption)
                        .foregroundStyle(.orange)
                        .help("Files in this folder changed after the scan. Right-click and choose Refresh This Folder.")
                }
                // How big this is next to its siblings, at a glance.
                GeometryReader { geo in
                    Capsule()
                        .fill(swatch.opacity(0.75))
                        .frame(width: max(2, geo.size.width * min(1, share)))
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            }

            Spacer(minLength: 4)

            if isHovered, node?.isVirtual == false {
                HStack(spacing: 2) {
                    rowButton("info.circle", "What Is This?") { model.explain(ref) }
                    rowButton("plus.circle", "Add to Review List") { model.addToReviewList(ref) }
                        .disabled(model.isShowingSummary)
                }
                .transition(.opacity)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text(SizeFormatter.string(fromBytes: size))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                Text(String(format: "%.1f%%", share * 100.0))
                    .font(.sectrCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .tag(ref)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredRef = ref } else if hoveredRef == ref { hoveredRef = nil }
        }
        .onTapGesture(count: 2) {
            if node?.isDirectory == true {
                model.drillDown(to: ref)
            }
        }
        .contextMenu {
            if node?.isVirtual == false {
                Button("What Is This?") { model.explain(ref) }
                Divider()
            }
            if node?.isDirectory == true {
                Button("Zoom In") { model.drillDown(to: ref) }
            }
            if node?.isDirectory == true && node?.isVirtual == false && !model.isShowingSummary {
                Button("Refresh This Folder") { model.refreshFolder(ref) }
            }
            if node?.isVirtual == false {
                Button("Add to Review List") { model.addToReviewList(ref) }
                    .disabled(model.isShowingSummary)
                if !model.isShowingSummary && node?.isDataless == false && node?.isDatalessDir == false {
                    let path = tree.fullDiskPath(for: ref)
                    if path.contains("/Library/Mobile Documents") {
                        Button("Evict Local Copy (Free SSD Space)") {
                            model.evictLocalCopy(ref)
                        }
                    }
                }
                Divider()
                Button("Reveal in Finder") {
                    FileActions.revealInFinder(path: tree.fullDiskPath(for: ref))
                }
                Button("Copy Path") {
                    FileActions.copyToPasteboard(tree.displayPath(for: ref))
                }
            }
        }
    }

    private func rowButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(title)
        .accessibilityLabel(title)
    }

    private func searchResultsList(tree: FileTree) -> some View {
        Group {
            if model.isSearching {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchQuery)
            } else {
                List(model.searchResults, id: \.ref) { match in
                    HStack {
                        Image(systemName: match.isDirectory ? "folder.fill" : "doc.fill")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.name)
                                .font(.system(size: 13, weight: .medium))
                            Text(match.displayPath)
                                .font(.sectrCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer()
                        Text(SizeFormatter.string(fromBytes: match.allocatedSize))
                            .font(.system(size: 12).monospacedDigit())
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if match.isDirectory {
                            model.drillDown(to: match.ref)
                        }
                    }
                    .contextMenu {
                        Button("What Is This?") { model.explain(match.ref) }
                        Divider()
                        Button("Add to Review List") { model.addToReviewList(match.ref) }
                            .disabled(model.isShowingSummary)
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: tree.fullDiskPath(for: match.ref))
                        }
                        Button("Copy Path") {
                            FileActions.copyToPasteboard(match.displayPath)
                        }
                    }
                }
            }
        }
    }

    private func iconName(for node: FileNode?) -> String {
        guard let node else { return "doc" }
        if node.isVirtual { return "internaldrive" }
        if node.isDatalessDir { return "icloud.and.arrow.down" }
        if node.isInaccessible { return "lock.fill" }
        if node.isDirectory { return "folder.fill" }
        if node.isDataless { return "icloud" }
        if node.isSymlink { return "link" }
        return "doc"
    }

    private func iconColor(for node: FileNode?) -> Color {
        guard let node else { return .secondary }
        if node.isDataless || node.isDatalessDir { return .cyan }
        if node.isInaccessible { return .orange }
        if node.isVirtual { return .secondary }
        return node.isDirectory ? .primary.opacity(0.75) : .secondary
    }

    private func statusBadge(for node: FileNode?, fdaGranted: Bool) -> String? {
        guard let node else { return nil }
        if node.isVirtual { return "Virtual Summary" }
        if node.isDatalessDir { return "Cloud-only folder, size unknown" }
        if node.isDataless { return "Cloud-only (0 local blocks)" }
        if node.isInaccessible { return fdaGranted ? "System-protected" : "Permission required" }
        if node.isHardLinkDup { return "Hard-link duplicate (0 counted)" }
        if node.isCompressed { return "APFS compressed" }
        return nil
    }

    private func computeMidFractions(children: [NodeRef], total: UInt64) -> [Double] {
        var result: [Double] = []
        result.reserveCapacity(children.count)
        let denom = Double(max(1, total))
        var running: UInt64 = 0
        for ref in children {
            let sz = model.effectiveSize(of: ref)
            let mid = (Double(running) + Double(sz) * 0.5) / denom
            result.append(mid)
            running &+= sz
        }
        return result
    }
}
