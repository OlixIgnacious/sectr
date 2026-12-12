import SectrCore
import SwiftUI

/// What the colors mean, for the two modes that carry meaning. By Folder needs no key: the
/// breadcrumb and labels already name every shape.
struct ChartLegendView: View {
    let mode: ChartColorMode

    var body: some View {
        switch mode {
        case .folders:
            EmptyView()
        case .age:
            ageLegend
        case .status:
            statusLegend
        }
    }

    private var ageLegend: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Last changed")
                .font(.sectrCaption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(AgeBucket.allCases, id: \.self) { bucket in
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(ChartPalette.ageColor(bucket))
                            .frame(width: 14, height: 10)
                        Text(bucket.label)
                            .font(.sectrCaption)
                    }
                }
            }
        }
        .modifier(LegendPlate())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colors show when an item last changed: " + AgeBucket.allCases.map(\.label).joined(separator: ", "))
    }

    private var statusLegend: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Status")
                .font(.sectrCaption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(StatusCategory.allCases, id: \.self) { category in
                    HStack(spacing: 7) {
                        // Swatch and symbol together: the legend never relies on color alone.
                        Image(systemName: category.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 18, height: 14)
                            .background(ChartPalette.statusColor(category), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Text(category.label)
                            .font(.sectrCaption)
                    }
                }
            }
        }
        .modifier(LegendPlate())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colors show status: " + StatusCategory.allCases.map(\.label).joined(separator: ", "))
    }
}

private struct LegendPlate: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .sectrGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
