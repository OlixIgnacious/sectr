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
            }

            if model.reviewItems.isEmpty {
                Text("Right-click any file or folder in the chart or sidebar and choose \"Add to Review List\" to review before moving to Trash.")
                    .font(.caption)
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
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                                Text(SizeFormatter.string(fromBytes: item.allocatedSize))
                                    .font(.caption.monospacedDigit())
                                Button {
                                    model.removeReviewItem(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }

            HStack(spacing: 10) {
                Label {
                    let snapCount = model.overlay?.baseSnapshot.metadata.localSnapshotCount ?? 0
                    if snapCount > 0 {
                        Text("Moving to Trash does not reclaim space until Trash is emptied, and \(snapCount) local snapshot(s) may still hold blocks until expired.")
                    } else {
                        Text("Moving items to Trash does not reclaim disk space until Trash is emptied.")
                    }
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                Spacer()

                Button(role: .destructive) {
                    model.recycleReviewItems()
                } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.reviewItems.isEmpty)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
