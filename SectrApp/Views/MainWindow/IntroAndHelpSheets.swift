import SectrCore
import SwiftUI

/// Which Help sheet is open. The first-run introduction is the same sheet Help ▸ Replay Introduction shows.
public enum HelpSheet: String, Identifiable, Sendable {
    case intro, shortcuts, colors
    public var id: String { rawValue }
}

/// Three things worth knowing before the first click, and nothing else. Shown once on a fresh install.
struct IntroSheet: View {
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    private let points: [(symbol: String, title: String, text: String)] = [
        ("circle.hexagongrid", "See what takes the space",
         "The chart shows your biggest folders. Click to select one, double-click to open it. Esc or ⌘↑ goes back."),
        ("questionmark.circle", "Ask before you decide",
         "Choose What Is This? on anything and Sectr tells you what it is and whether it is safe to remove."),
        ("tray.and.arrow.down", "Nothing goes without your say",
         "Items wait on the Review List until you confirm. They move to the Trash and can be put back."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Welcome to Sectr")
                .font(.sectrTitle)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.title).font(.headline)
                            Text(point.text)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    // The three points arrive one after another; with Reduce Motion they are simply there.
                    .opacity(reduceMotion || shown ? 1 : 0)
                    .offset(y: reduceMotion || shown ? 0 : 10)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.5).delay(0.15 + Double(index) * 0.12), value: shown)
                }
            }
            HStack {
                Text("You can see this again from the Help menu.")
                    .font(.sectrCaption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Get Started", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(26)
        .frame(width: 480)
        .onAppear { shown = true }
    }
}

/// Every shortcut in one place; the menus show the same ones.
struct ShortcutsSheet: View {
    let onDone: () -> Void

    private let groups: [(title: String, rows: [(keys: String, what: String)])] = [
        ("Charts", [
            ("Click", "Select an item"),
            ("Double-click", "Open a folder"),
            ("← ↑ → ↓", "Move the selection through the items"),
            ("Return", "Open the selected folder"),
            ("Esc", "Clear the selection, then go up a folder"),
            ("⌘↑", "Go up to the enclosing folder"),
            ("⌥⌘1 · ⌥⌘2 · ⌥⌘3", "Orbs · Sunburst · Treemap"),
        ]),
        ("Sections", [
            ("⌘0 · ⌘1 · ⌘2 · ⌘3 · ⌘4", "Overview · Storage · Dev & AI Bloat · Apps · Growth Diff"),
            ("⌘R", "Rescan"),
            ("⌘,", "Settings"),
        ]),
        ("Cleanup", [
            ("⇧⌘⌫", "Move the Review List to the Trash…"),
            ("⌥⌘Z", "Put back the last items moved to the Trash"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard Shortcuts").font(.sectrTitle)
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title)
                        .font(.sectrCaption.weight(.semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                        ForEach(group.rows, id: \.keys) { row in
                            GridRow {
                                Text(row.keys).font(.callout.monospaced()).frame(width: 150, alignment: .leading)
                                Text(row.what).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
        }
        .padding(26)
        .frame(width: 480)
    }
}

/// What the chart colors mean, in each of the three modes.
struct ColorsHelpSheet: View {
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What the Colors Mean").font(.sectrTitle)
            section("By Folder", "Each top-level folder gets its own color, shared by everything inside it.") {
                EmptyView()
            }
            section("By Age", "How long ago an item last changed.") {
                ForEach(AgeBucket.allCases, id: \.self) { bucket in
                    swatchRow(ChartPalette.ageColor(bucket), symbol: nil, label: bucket.label)
                }
            }
            section("By Status", "Items in a special state. Everything else stays a calm blue-grey.") {
                ForEach(StatusCategory.allCases, id: \.self) { category in
                    swatchRow(ChartPalette.statusColor(category), symbol: category.symbolName, label: category.label)
                }
            }
            Text("Change the colors with the palette button above the chart, or in Settings.")
                .font(.sectrCaption)
                .foregroundStyle(.secondary)
            HStack { Spacer(); Button("Done", action: onDone).keyboardShortcut(.defaultAction) }
        }
        .padding(26)
        .frame(width: 480)
    }

    private func section<Content: View>(_ title: String, _ note: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(note).font(.callout).foregroundStyle(.secondary)
            rows()
        }
    }

    private func swatchRow(_ color: Color, symbol: String?, label: String) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color)
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                }
            }
            .frame(width: 20, height: 13)
            Text(label).font(.callout)
        }
    }
}
