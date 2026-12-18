import SwiftUI

/// ClipForge Studio's look (the owner's reference, 2026-12-18): deep violet
/// surfaces, an orange → magenta → violet accent like the icon's ring, amber
/// highlights, and controls that answer the pointer (lift on hover, give on press).
enum Theme {
    /// The warm accent (name kept so older views don't change).
    static let ember = Color(red: 1.00, green: 0.54, blue: 0.12)
    static let amber = Color(red: 1.00, green: 0.69, blue: 0.13)
    static let magenta = Color(red: 0.88, green: 0.25, blue: 0.78)
    static let violet = Color(red: 0.48, green: 0.23, blue: 1.00)
    static let lavender = Color(red: 0.66, green: 0.55, blue: 1.00)
    static let teal = Color(red: 0.16, green: 0.70, blue: 0.64)
    static let ok = Color(red: 0.26, green: 0.80, blue: 0.42)
    static var emberGradient: LinearGradient {
        LinearGradient(colors: [ember, magenta, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    /// The reference's solid orange for main buttons and the chosen chip.
    static var orangeFill: LinearGradient {
        LinearGradient(colors: [Color(red: 1.0, green: 0.55, blue: 0.20), Color(red: 0.96, green: 0.40, blue: 0.10)], startPoint: .top, endPoint: .bottom)
    }
    /// A soft wash of the accent for selected things.
    static var wash: Color { ember.opacity(0.16) }
    static let quick = Animation.spring(duration: 0.22, bounce: 0.25)

    // Surfaces (dark: deep violet; light: the system's).
    static let canvasDark = Color(red: 0.055, green: 0.035, blue: 0.11)
    static let railDark = Color(red: 0.085, green: 0.055, blue: 0.16)
    static let panelDark = Color(red: 0.13, green: 0.085, blue: 0.24)
    /// Behind the video player.
    static let stageDark = Color(red: 0.035, green: 0.02, blue: 0.08)
}

/// The window's backdrop: deep violet with the reference's orange-violet glow top right.
struct StudioBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if scheme == .dark {
            ZStack {
                Theme.canvasDark
                RadialGradient(colors: [Theme.magenta.opacity(0.28), Theme.violet.opacity(0.12), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 620)
                RadialGradient(colors: [Theme.ember.opacity(0.16), .clear], center: UnitPoint(x: 0.95, y: -0.05),
                               startRadius: 0, endRadius: 260)
            }
            .ignoresSafeArea()
        } else {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
        }
    }
}

/// A page or sheet in the Studio look: violet backdrop, lists and forms see-through.
struct StudioSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background { StudioBackdrop() }
    }
}

/// Sidebar + detail without NavigationSplitView's own grey backgrounds.
struct StudioSplit<Sidebar: View, Detail: View>: View {
    var width: CGFloat = 236
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var detail: Detail
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: width).frame(maxHeight: .infinity)
                .background(scheme == .dark ? AnyShapeStyle(Theme.railDark.opacity(0.55)) : AnyShapeStyle(.background.secondary))
            Divider().opacity(0.4)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A card surface: violet panel with a faint border in dark mode.
struct PanelBackground: ViewModifier {
    var radius: CGFloat = 14
    var highlighted = false
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: radius)
                .fill(highlighted
                      ? AnyShapeStyle(LinearGradient(colors: [Theme.ember.opacity(0.55), Theme.ember.opacity(0.22)], startPoint: .top, endPoint: .bottom))
                      : scheme == .dark ? AnyShapeStyle(Theme.panelDark.opacity(0.85)) : AnyShapeStyle(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(highlighted ? Theme.amber.opacity(0.9) : (scheme == .dark ? Theme.lavender.opacity(0.18) : Color.primary.opacity(0.08)),
                                  lineWidth: highlighted ? 1.5 : 1))
        }
    }
}

extension View {
    func studioSurface() -> some View { modifier(StudioSurface()) }
    func panel(radius: CGFloat = 14, highlighted: Bool = false) -> some View {
        modifier(PanelBackground(radius: radius, highlighted: highlighted))
    }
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
                .background(RoundedRectangle(cornerRadius: large ? 10 : 8).fill(Theme.orangeFill))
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
