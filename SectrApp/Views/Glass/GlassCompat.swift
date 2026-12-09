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
