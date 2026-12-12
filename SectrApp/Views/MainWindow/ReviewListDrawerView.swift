import SectrCore
import SwiftUI

public struct ReviewListDrawerView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Review List (\(model.reviewItems.count))", systemImage: "tray.full.fill")
                    .font(.headline)
                Spacer()
                Text(SizeFormatter.string(fromBytes: model.reviewTotalBytes))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                Button("Clear") {
                    model.clearReviewList()
                }
                .disabled(model.reviewItems.isEmpty)
                Button {
                    model.isReviewListExpanded = false
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Collapse the Review List")
                .accessibilityLabel("Collapse Review List")
            }

            if model.reviewItems.isEmpty {
                Text("Nothing staged. Right-click an item in the chart or the list and choose \"Add to Review List\", or stage safe caches from Dev & AI Bloat. Nothing is moved until you confirm.")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.reviewItems) { item in
                            HStack(spacing: 8) {
                                Text(item.name)
                                    .font(.system(size: 12, weight: .medium))
                                Text(item.displayPath)
                                    .font(.sectrCaption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                if DeletionGuard.isCloudSynced(path: item.diskPath) {
                                    Image(systemName: "icloud")
                                        .foregroundStyle(.orange)
                                        .help("Synced to the cloud: trashing it removes it from your other devices too")
                                        .accessibilityLabel("Cloud-synced")
                                }
                                Spacer()
                                Text(SizeFormatter.string(fromBytes: item.allocatedSize))
                                    .font(.sectrCaption.monospacedDigit())
                                Button {
                                    FileActions.revealInFinder(path: item.diskPath)
                                } label: {
                                    Image(systemName: "magnifyingglass")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Reveal in Finder")
                                .accessibilityLabel("Reveal \(item.name) in Finder")
                                Button {
                                    model.removeReviewItem(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove from Review List")
                                .accessibilityLabel("Remove \(item.name) from Review List")
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }

            HStack(spacing: 10) {
                Label {
                    let snapCount = model.tree?.metadata.localSnapshotCount ?? 0
                    if snapCount > 0 {
                        Text("Moving to Trash does not reclaim space until Trash is emptied, and \(snapCount) local snapshot(s) may still hold blocks until expired.")
                    } else {
                        Text("Moving items to Trash does not reclaim disk space until Trash is emptied.")
                    }
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.sectrCaption)
                .foregroundStyle(.secondary)

                Spacer()

                Button(role: .destructive) {
                    model.requestMoveToTrash()
                } label: {
                    Label("Move to Trash…", systemImage: "trash")
                }
                .help("Review and confirm before anything is moved")
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.reviewItems.isEmpty)
            }
        }
        .padding(16)
    }
}


/// Shown before anything is moved. Cancel is the default button; nothing is trashed without
/// an explicit click on "Move to Trash".
public struct TrashConfirmationSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        let items = model.reviewItems
        let largest = items.sorted { $0.allocatedSize > $1.allocatedSize }.prefix(5)
        let cloudItems = model.cloudReviewItems
        let snapCount = model.tree?.metadata.localSnapshotCount ?? 0

        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text("Move \(items.count) item\(items.count == 1 ? "" : "s") (\(SizeFormatter.string(fromBytes: model.reviewTotalBytes))) to the Trash?")
                    .font(.headline)
            } icon: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(largest)) { item in
                    HStack {
                        Text(item.displayPath)
                            .font(.sectrCaption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(SizeFormatter.string(fromBytes: item.allocatedSize))
                            .font(.sectrCaption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if items.count > largest.count {
                    Text("and \(items.count - largest.count) more")
                        .font(.sectrCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            if !cloudItems.isEmpty {
                Label {
                    Text("\(cloudItems.count) item\(cloudItems.count == 1 ? " is" : "s are") synced to iCloud Drive or a cloud storage provider. Trashing removes \(cloudItems.count == 1 ? "it" : "them") from your other devices too. To free space on this Mac only, use Remove Download in Finder instead.")
                        .font(.sectrCaption)
                } icon: {
                    Image(systemName: "exclamationmark.icloud.fill")
                        .foregroundStyle(.orange)
                }
            }

            Label {
                Text(snapCount > 0
                    ? "Items go to the Trash and can be put back. Space is freed only after you empty the Trash, and \(snapCount) local snapshot(s) may keep it a while longer."
                    : "Items go to the Trash and can be put back. Space is freed only after you empty the Trash.")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    model.isConfirmingTrash = false
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)

                Button("Move to Trash", role: .destructive) {
                    model.recycleReviewItems()
                    dismiss()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
