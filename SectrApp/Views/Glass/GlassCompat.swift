import SwiftUI

/// Liquid Glass on macOS 26 and later, with a material fallback on macOS 15.
///
/// Glass is for controls floating over content: the orb, charts and lists stay plain
/// content, and controls that sit together share one `SectrGlassContainer`, so they
/// blend and morph instead of stacking glass on glass.
extension View {
    /// A glass background in `shape`. `tint` is for meaning only (warnings, the primary action).
    @ViewBuilder
    func sectrGlass(
        tint: Color? = nil,
        interactive: Bool = false,
        in shape: some Shape = Capsule()
    ) -> some View {
        if #available(macOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background {
                shape.fill(.regularMaterial)
                if let tint { shape.fill(tint.opacity(0.12)) }
            }
            .overlay { shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5) }
        }
    }

    /// Ties this glass shape to others with the same id, so it morphs between them (macOS 26+).
    @ViewBuilder
    func sectrGlassID(_ id: some Hashable & Sendable, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26, *) {
            glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// The glass button style (bordered on macOS 15).
    @ViewBuilder
    func sectrGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else {
            if prominent {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.bordered)
            }
        }
    }
}

/// Groups nearby glass shapes so they render and morph together. A plain stack on macOS 15.
struct SectrGlassContainer<Content: View>: View {
    var spacing: CGFloat?
    @ViewBuilder var content: Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
/// The app's type scale and semantic colours, so sizes and meanings are chosen in one place.
///
/// macOS has no Dynamic Type, and its built-in `.caption` and `.caption2` are both 10 pt, which is
/// small for information people act on. `sectrCaption` is 12 pt (it was 11; the first-time-user review found 11 too small on glass).
extension Font {
    /// The big number on an overview card.
    static let sectrDisplay = Font.system(size: 40, weight: .bold, design: .rounded)
    static let sectrHero = Font.system(size: 26, weight: .bold, design: .rounded)
    static let sectrValueLarge = Font.system(size: 20, weight: .semibold, design: .rounded)
    static let sectrTitle = Font.system(size: 17, weight: .semibold)
    /// A size or delta in a row.
    static let sectrValue = Font.system(size: 15, weight: .semibold, design: .rounded)
    /// Secondary lines, badges and notes.
    static let sectrCaption = Font.system(size: 12)
}

extension Color {
    /// Needs your attention: skipped folders, stale data, warnings. Nothing else uses it as a status.
    static let sectrAttention = Color.sectrAdaptive(dark: NSColor.systemOrange, light: NSColor(red: 0.76, green: 0.36, blue: 0.0, alpha: 1))
    /// Something grew. Paired with ▲ glyphs and a + sign, never colour alone.
    static let sectrGrowth = Color.sectrAdaptive(dark: NSColor.systemOrange, light: NSColor(red: 0.78, green: 0.37, blue: 0.0, alpha: 1))
    /// Something shrank. Teal rather than green, so growth and shrink stay apart for red-green colour blindness.
    static let sectrShrink = Color.sectrAdaptive(dark: NSColor.systemTeal, light: NSColor(red: 0.0, green: 0.42, blue: 0.47, alpha: 1))
    /// Text-weight colors need a darker shade on a light window; these pick one per appearance.
    static func sectrAdaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    /// Lives in iCloud, not on this disk.
    static let sectrCloud = Color.sectrAdaptive(dark: NSColor.systemCyan, light: NSColor(red: 0.0, green: 0.46, blue: 0.62, alpha: 1))
    /// A verdict that is fine to act on (a cache that rebuilds itself). Always with a label or glyph.
    static let sectrSafe = Color.sectrAdaptive(dark: NSColor.systemGreen, light: NSColor(red: 0.07, green: 0.5, blue: 0.2, alpha: 1))
}
