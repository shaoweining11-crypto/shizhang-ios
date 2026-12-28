import SwiftUI

// The system owns material, highlights, contrast and touch feedback.
// Keep separate controls apart at rest (8 pt is below their 14–16 pt gaps).
extension View {
    @ViewBuilder func glassGroup() -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8) { self }
        } else {
            self
        }
    }

    @ViewBuilder func glassPanel(radius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    @ViewBuilder func glassAction(prominent: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) }
            else { buttonStyle(.bordered) }
        }
    }
}
