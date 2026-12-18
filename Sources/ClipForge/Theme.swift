import SwiftUI

/// ClipForge's look: warm "ember" accent on calm neutral surfaces, one strong
/// colour moment per screen, and controls that answer the pointer (lift on
/// hover, give on press).
enum Theme {
    static let ember = Color(red: 0.93, green: 0.36, blue: 0.24)
    static let amber = Color(red: 0.98, green: 0.62, blue: 0.27)
    static let teal = Color(red: 0.16, green: 0.70, blue: 0.64)
    static var emberGradient: LinearGradient {
        LinearGradient(colors: [ember, amber], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    /// A soft wash of the accent for selected things.
    static var wash: Color { ember.opacity(0.13) }
    static let quick = Animation.spring(duration: 0.22, bounce: 0.25)
}

/// The main action: ember gradient, glows a little on hover, dips on press.
struct PrimaryButtonStyle: ButtonStyle {
    var large = false
    func makeBody(configuration: Configuration) -> some View { StyledBody(configuration: configuration, large: large) }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: large ? 14 : 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, large ? 18 : 14).frame(minHeight: large ? 36 : 28)
                .background(RoundedRectangle(cornerRadius: large ? 10 : 8).fill(Theme.emberGradient))
                .overlay(RoundedRectangle(cornerRadius: large ? 10 : 8).fill(.white.opacity(hover && enabled ? 0.12 : 0)))
                .shadow(color: Theme.ember.opacity(hover && enabled ? 0.45 : 0.18), radius: hover ? 10 : 4, y: hover ? 4 : 2)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.45)
                .animation(Theme.quick, value: hover)
                .animation(Theme.quick, value: configuration.isPressed)
                .onHover { hover = $0 }
                .contentShape(Rectangle())
        }
    }
}

/// Everything else: a quiet fill that firms up on hover and dips on press.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledBody(configuration: configuration) }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12).frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hover && enabled ? 0.11 : 0.06)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(enabled ? 1 : 0.45)
                .animation(Theme.quick, value: hover)
                .animation(Theme.quick, value: configuration.isPressed)
                .onHover { hover = $0 }
                .contentShape(Rectangle())
        }
    }
}

/// For whole cards that are buttons: lift on hover, settle on press.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledBody(configuration: configuration) }

    private struct StyledBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.98 : hover ? 1.015 : 1)
                .shadow(color: .black.opacity(hover ? 0.16 : 0), radius: 14, y: 6)
                .animation(Theme.quick, value: hover)
                .animation(Theme.quick, value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var primaryLarge: PrimaryButtonStyle { PrimaryButtonStyle(large: true) }
}
extension ButtonStyle where Self == SoftButtonStyle { static var soft: SoftButtonStyle { SoftButtonStyle() } }
extension ButtonStyle where Self == CardButtonStyle { static var card: CardButtonStyle { CardButtonStyle() } }
