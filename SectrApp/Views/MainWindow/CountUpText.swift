import SwiftUI

/// A number that counts up to its value the first time it appears, and glides when it changes.
/// With Reduce Motion it simply shows the value. VoiceOver always reads the real value, never a
/// number partway through counting.
struct CountUp: View {
    let target: Double
    let format: (Double) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double = 0

    var body: some View {
        CountUpText(value: reduceMotion ? target : shown, format: format)
            .accessibilityLabel(format(target))
            .onAppear { glide(to: target, duration: 0.9) }
            .onChange(of: target) { _, new in glide(to: new, duration: 0.6) }
    }

    private func glide(to value: Double, duration: Double) {
        if reduceMotion {
            shown = value
        } else {
            withAnimation(.easeOut(duration: duration)) { shown = value }
        }
    }
}

private struct CountUpText: View, @MainActor Animatable {
    var value: Double
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(value))
    }
}
