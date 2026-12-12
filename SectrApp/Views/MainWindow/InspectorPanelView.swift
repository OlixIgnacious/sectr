import SectrCore
import SwiftUI

/// The top of the item panel: what is selected, in plain words, and what you can do with it.
/// A single click in any chart (or on a list row) selects; this panel describes the selection.
/// With nothing selected it describes the folder you are looking at.
struct InspectorPanelView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let tree = model.tree, let focus = model.selectedRef ?? model.zoomRoot, let node = tree.node(at: focus) {
            let isFolderView = focus == model.zoomRoot
            let size = model.effectiveSize(of: focus)
            let parent = tree.parentRef(of: focus)
            let parentSize = parent.map { model.effectiveSize(of: $0) } ?? 0
            let share = parentSize > 0 ? Double(size) / Double(parentSize) : nil
            let category = StatusCategory.category(flags: node.flags)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(isFolderView ? "This folder" : "Selected")
                        .font(.sectrCaption.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if category != .normal {
                        Label(category.label, systemImage: category.symbolName)
                            .font(.sectrCaption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                            .foregroundStyle(.secondary)
                        Text(tree.name(of: focus))
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(tree.displayPath(for: focus))
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(SizeFormatter.string(fromBytes: size))
                        .font(.sectrValueLarge.monospacedDigit())
                    if let share {
                        Text(String(format: "%.1f %% of %@", share * 100, tree.name(of: parent!)))
                            .font(.sectrCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if node.modTime > 0 {
                    Text("Changed \(Date(timeIntervalSince1970: TimeInterval(node.modTime)).formatted(.relative(presentation: .named)))"
                         + (node.isDirectory && node.descendantCount > 0 ? " · \(node.descendantCount.formatted()) items inside" : ""))
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }

                if !node.isVirtual {
                    HStack(spacing: 8) {
                        Button {
                            model.addToReviewList(focus)
                        } label: {
                            Label("Add to Review List", systemImage: "tray.and.arrow.down")
                        }
                        .sectrGlassButton(prominent: true)
                        // Folders Sectr never removes (the disk root, home, /Users…) can't be staged: don't offer it.
                        .disabled(model.isShowingSummary || model.isInReviewList(tree.fullDiskPath(for: focus))
                                  || DeletionGuard.protectionReason(forPath: tree.fullDiskPath(for: focus),
                                                                    ownDataDirectories: AppModel.ownDataExclusionPaths) != nil)
                        .help("Nothing is moved until you confirm in the Review List.")

                        Button {
                            model.explain(focus)
                        } label: {
                            Label("What Is This?", systemImage: "questionmark.circle")
                        }
                        .sectrGlassButton()
                    }
                    .controlSize(.small)

                    HStack(spacing: 14) {
                        if node.isDirectory && !isFolderView {
                            Button("Open") { model.drillDown(to: focus) }
                        }
                        Button("Reveal in Finder") {
                            FileActions.revealInFinder(path: tree.fullDiskPath(for: focus))
                        }
                        Button("Copy Path") {
                            FileActions.copyToPasteboard(tree.displayPath(for: focus))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary.opacity(0.85))
                    .font(.sectrCaption.weight(.medium))
                } else {
                    Text("Not a real folder on disk, so there is nothing to open or remove.")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A new selection fades in instead of snapping; with Reduce Motion it just changes.
            .id(focus)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focus)
            .accessibilityElement(children: .contain)
        }
    }
}
