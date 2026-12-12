import SectrCore
import SwiftUI

/// "What is this?": a glass panel over the content that explains one item. The sizes are the scan's;
/// the words come from Apple Intelligence on this Mac, or from Sectr's own rules.
struct ExplainPanel: View {
    let explainer: ItemExplainer
    /// Whether the item can go on the Review List (not a summary, not protected).
    let canStage: Bool
    let onStage: (NodeRef) -> Void
    let onReveal: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        if let facts = explainer.facts {
            VStack(alignment: .leading, spacing: 12) {
                header(facts)
                Divider()
                answer(facts)
                details(facts)
                actions(facts)
            }
            .padding(16)
            .frame(width: 340, alignment: .leading)
            .sectrGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .onExitCommand(perform: onClose)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What is \(facts.name)?")
        }
    }

    private func header(_ facts: ItemFacts) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: facts.disk?.app != nil ? "app.fill" : facts.isDirectory ? "folder.fill" : "doc.fill")
                    .foregroundStyle(.tint)
                Text(facts.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close")
                .accessibilityLabel("Close")
            }
            Text(facts.displayPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text(sizeLine(facts))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func answer(_ facts: ItemFacts) -> some View {
        switch explainer.phase {
        case .idle:
            EmptyView()
        case .working:
            VStack(alignment: .leading, spacing: 8) {
                if explainer.partialSummary.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking into it on this Mac…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(explainer.partialSummary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .transition(.opacity)
        case .done(let explanation):
            VStack(alignment: .leading, spacing: 10) {
                Text(explanation.summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let maker = explanation.createdBy {
                    Label("Made by \(maker)", systemImage: "hammer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let verdict = explanation.verdict {
                    verdictView(verdict, reason: explanation.reason)
                } else if let reason = explanation.reason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
                sourceLine(explanation.source)
            }
            .transition(.opacity)
        }
    }

    /// The metadata the answer rests on, so it can be checked at a glance.
    @ViewBuilder
    private func details(_ facts: ItemFacts) -> some View {
        let rows = detailRows(facts)
        if !rows.isEmpty {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                ForEach(rows, id: \.0) { label, value in
                    GridRow {
                        Text(label)
                            .foregroundStyle(.tertiary)
                            .gridColumnAlignment(.trailing)
                        Text(value)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
        }
    }

    private func detailRows(_ facts: ItemFacts) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let app = facts.disk?.app {
            var value = [app.name, app.version].compactMap { $0 }.joined(separator: " ")
            if app.fromAppStore { value += " · App Store" }
            if !value.isEmpty { rows.append(("App", value)) }
            if let category = app.category { rows.append(("Category", category)) }
        } else if let kind = facts.disk?.kind, kind.lowercased() != "folder" {
            rows.append(("Kind", kind))
        }
        if !facts.contents.projectHints.isEmpty {
            rows.append(("Looks like", facts.contents.projectHints.prefix(2).joined(separator: ", ")))
        }
        if !facts.contents.typeMix.isEmpty {
            rows.append(("Made of", facts.contents.typeMix.prefix(3).map { "\($0.label) \(ItemFacts.percent($0.fraction))" }.joined(separator: ", ")))
        }
        if facts.isDirectory, facts.contents.fileCount > 0 {
            rows.append(("Contains", "\(facts.contents.fileCount.formatted())\(facts.contents.isPartial ? "+" : "") files, \(facts.contents.folderCount.formatted()) folders"))
        }
        if let newest = facts.contents.newestChange {
            rows.append(("Newest", "changed \(newest.formatted(.relative(presentation: .named)))"))
        }
        if let opened = facts.disk?.lastOpened {
            rows.append(("Opened", opened.formatted(.relative(presentation: .named))))
        }
        if let source = facts.disk?.downloadedFrom {
            rows.append(("From", source))
        }
        return rows
    }

    private func verdictView(_ verdict: KnownLocation.Verdict, reason: String?) -> some View {
        let (title, symbol, color): (String, String, Color) = switch verdict {
        case .regenerates: ("Rebuilt when needed", "arrow.clockwise.circle.fill", Color.sectrSafe)
        case .reviewFirst: ("Check before removing", "exclamationmark.circle.fill", Color.sectrAttention)
        case .keep: ("Keep", "lock.circle.fill", .blue)
        }
        return VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(color)
            if let reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func sourceLine(_ source: ItemExplanation.Source) -> some View {
        switch source {
        case .appleIntelligence:
            Label("Written by Apple Intelligence on this Mac. Sizes are from your scan.", systemImage: "sparkles")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        case .builtIn(let hint):
            VStack(alignment: .leading, spacing: 2) {
                Label("From Sectr's built-in knowledge.", systemImage: "book.closed")
                if let hint { Text(hint) }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
    }

    private func actions(_ facts: ItemFacts) -> some View {
        let verdict: KnownLocation.Verdict? = {
            if case .done(let e) = explainer.phase { return e.verdict }
            return nil
        }()
        return HStack(spacing: 8) {
            Button("Add to Review List") { onStage(facts.ref) }
                .disabled(!canStage || facts.protectionReason != nil || verdict == .keep)
                .help(facts.isSummary ? "Rescan to add items to the Review List" : "Review it before anything is moved")
            Button("Reveal in Finder") { onReveal(facts.diskPath) }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }

    private func sizeLine(_ facts: ItemFacts) -> String {
        var parts = [SizeFormatter.string(fromBytes: facts.size)]
        if facts.isDirectory && facts.itemCount > 0 {
            parts.append("\(facts.itemCount.formatted()) item\(facts.itemCount == 1 ? "" : "s")")
        }
        if let modified = facts.modified {
            parts.append("changed \(modified.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: " · ")
    }
}
