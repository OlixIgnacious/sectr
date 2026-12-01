import SectrCore
import SwiftUI

public struct SidebarListView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let overlay = model.overlay, let zoomRoot = model.zoomRoot {
                breadcrumbBar(overlay: overlay)
                Divider()

                if !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResultsList(overlay: overlay)
                } else {
                    childrenList(overlay: overlay, zoomRoot: zoomRoot)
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

    private func breadcrumbBar(overlay: ArenaOverlay) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(model.breadcrumbs.enumerated()), id: \.offset) { idx, ref in
                    if idx > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Button(overlay.name(of: ref)) {
                        model.drillDown(to: ref)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: idx == model.breadcrumbs.count - 1 ? .semibold : .regular))
                    .foregroundStyle(idx == model.breadcrumbs.count - 1 ? .primary : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private func childrenList(overlay: ArenaOverlay, zoomRoot: NodeRef) -> some View {
        let children = overlay.children(of: zoomRoot, sortedByEffectiveSize: true)
        let parentTotal = max(1, model.effectiveSize(of: zoomRoot))
        let midFractions = computeMidFractions(children: children, total: parentTotal)

        return List(selection: $model.selectedRef) {
            ForEach(Array(children.enumerated()), id: \.element) { idx, ref in
                let node = overlay.node(at: ref)
                let size = model.effectiveSize(of: ref)
                let share = Double(size) / Double(parentTotal)
                let swatch = ChartPalette.color(
                    depth: 0,
                    siblingIndex: idx,
                    angleFraction: midFractions[idx],
                    mode: model.colorMode,
                    flags: node?.flags ?? [],
                    modTime: node?.modTime ?? 0,
                    isOther: false
                )

                HStack(spacing: 8) {
                    Circle()
                        .fill(swatch)
                        .frame(width: 9, height: 9)

                    Image(systemName: iconName(for: node))
                        .foregroundStyle(iconColor(for: node))
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(overlay.name(of: ref))
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let badge = statusBadge(for: node, fdaGranted: model.fdaGranted) {
                            Text(badge)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(SizeFormatter.string(fromBytes: size))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                        Text(String(format: "%.1f%%", share * 100.0))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .tag(ref)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if node?.isDirectory == true {
                        model.drillDown(to: ref)
                    }
                }
                .contextMenu {
                    if node?.isDirectory == true {
                        Button("Zoom In") { model.drillDown(to: ref) }
                    }
                    if node?.isVirtual == false {
                        Button("Stage in Collector") { model.stageInCollector(ref) }
                        if node?.isDataless == false && node?.isDatalessDir == false {
                            let path = overlay.fullDiskPath(for: ref)
                            if path.contains("/Library/Mobile Documents") {
                                Button("Evict Local Copy (Free SSD Space)") {
                                    model.evictLocalCopy(ref)
                                }
                            }
                        }
                        Divider()
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: overlay.fullDiskPath(for: ref))
                        }
                        Button("Copy Path") {
                            FileActions.copyToPasteboard(overlay.displayPath(for: ref))
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func searchResultsList(overlay: ArenaOverlay) -> some View {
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
                                .font(.caption2)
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
                        Button("Stage in Collector") { model.stageInCollector(match.ref) }
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: overlay.fullDiskPath(for: match.ref))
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
