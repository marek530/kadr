import SwiftUI

enum Theme {
    /// Instructions that need action.
    static let action = Color(red: 1.0, green: 0.79, blue: 0.30)
    /// The frame is right.
    static let ready = Color(red: 0.42, green: 0.91, blue: 0.66)
    static let panel = Color(white: 0.11)
}

extension View {
    /// Liquid Glass on iOS 26 and later, a plain blur before that.
    @ViewBuilder
    func controlSurface<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Dims while pressed, like the system camera's buttons.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var tint: Color = .white
    var rotation: Double = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .rotationEffect(.degrees(rotation))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}
