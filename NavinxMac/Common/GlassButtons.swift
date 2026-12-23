import SwiftUI

/// The iPhone's `GlassCircleButton` (`Navinx/Player/NowPlayingPieces.swift`): a glyph on a glass disc, for the
/// shared views that use it (New's mix card; M5's player).
struct GlassCircleButton: View {
    let label: String
    let systemImage: String
    let size: CGFloat
    let iconSize: CGFloat
    var color: Color = .white
    var persistent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize))
                .foregroundStyle(color)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(GlassDiscStyle(size: size, persistent: persistent))
        .accessibilityLabel(label)
    }
}

/// The iPhone's `GlassMenuButton` (D30): a `GlassCircleButton` that opens a menu next to itself. A Mac menu
/// draws its own label, so the disc is the label's (`persistent` false: the glyph alone, as the iPhone's at rest).
struct GlassMenuButton<Items: View>: View {
    let label: String
    let systemImage: String
    let size: CGFloat
    let iconSize: CGFloat
    var color: Color = .white
    var persistent = true
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: iconSize))
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .background {
                    if persistent {
                        Color.clear.frame(width: size, height: size).appGlass(in: .circle)
                    }
                }
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct GlassDiscStyle: ButtonStyle {
    let size: CGFloat
    let persistent: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .scaleEffect(isPressed ? 0.92 : 1)
            .background {
                if persistent || isPressed {
                    Color.clear
                        .frame(width: size, height: size)
                        .appGlass(in: .circle)
                        .scaleEffect(isPressed ? 1.1 : 1)
                        .transition(.opacity.combined(with: .scale(scale: 0.72)))
                }
            }
            .animation(isPressed ? .easeOut(duration: 0.12) : .easeOut(duration: 0.32), value: isPressed)
            .animation(.easeOut(duration: 0.22), value: persistent)
    }
}

/// The Mac's glass button with no colour in its glass (M9). On a Mac `.buttonStyle(.glass)` takes the window's
/// tint (the accent) as the glass's colour, so the accent text the iPhone puts on it couldn't be read (the owner,
/// 2026-12-06). This draws the app's untinted glass itself; its label uses `Palette.accentLabel`, shaded to 4.5:1.
/// `prominent` is the solid button (the iPhone's `.glassProminent`): `Palette.accentFill` under white text.
struct NeutralGlassButtonStyle<S: Shape>: ButtonStyle {
    var shape: S
    var prominent = false
    var horizontalPadding: CGFloat = 14
    var verticalPadding: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        NeutralGlassButtonBody(configuration: configuration, shape: shape, prominent: prominent,
                               horizontalPadding: horizontalPadding, verticalPadding: verticalPadding)
    }
}

extension NeutralGlassButtonStyle where S == Capsule {
    init(prominent: Bool = false, horizontalPadding: CGFloat = 14, verticalPadding: CGFloat = 6) {
        self.init(shape: Capsule(), prominent: prominent, horizontalPadding: horizontalPadding, verticalPadding: verticalPadding)
    }
}

private struct NeutralGlassButtonBody<S: Shape>: View {
    let configuration: ButtonStyleConfiguration
    let shape: S
    let prominent: Bool
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isPressed = configuration.isPressed
        Group {
            if prominent {
                configuration.label
                    .foregroundStyle(.white)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .background(Palette.accentFill, in: shape)
            } else {
                configuration.label
                    .foregroundStyle(Palette.accentLabel)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .appGlass(in: shape, interactive: true)
            }
        }
        .contentShape(shape)
        .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        .scaleEffect(isPressed ? 0.97 : 1)
        .animation(.easeOut(duration: 0.15), value: isPressed)
    }
}
