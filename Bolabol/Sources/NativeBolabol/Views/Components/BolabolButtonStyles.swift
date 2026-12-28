import SwiftUI

// MARK: - Toolbar Icon Button Style

/// Unified button style for all toolbar icon buttons throughout the app.
/// Provides consistent sizing, hover feedback, and press animation.
struct BolabolToolbarButtonStyle: ButtonStyle {
    var size: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? .white.opacity(0.10) : .white.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 0.5)
            )
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Modern Record Button

/// A stylish record button that transforms from a circle to a rounded square when active.
struct ModernRecordButton: View {
    let isRecording: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5)
                    .frame(width: 44, height: 44)
                
                RoundedRectangle(cornerRadius: isRecording ? 6 : 16, style: .continuous)
                    .strokeBorder(Color.red, lineWidth: isRecording ? 9 : 2.5)
                    .frame(width: isRecording ? 18 : 32, height: isRecording ? 18 : 32)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: isRecording)
    }
}

// MARK: - Surface Container

/// A reusable glass-morphism container used to group related controls.
struct ControlSurface<Content: View>: View {
    var cornerRadius: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.15), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.07), lineWidth: 0.5)
            )
    }
}

// MARK: - High-Contrast Prominent & Destructive Button Styles

/// High-contrast button styles that remain legible in macOS Dark Mode
/// regardless of the user's system Accent Color (including Graphite).
struct BolabolProminentButtonStyle: ButtonStyle {
    var tint: Color = .blue
    var padded: Bool = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let label = configuration.label
            .foregroundStyle(Color.white.opacity(isEnabled ? 1.0 : 0.72))
            .padding(.horizontal, padded ? 11 : 0)
            .padding(.vertical, padded ? 5 : 0)

        Group {
            if padded {
                label.font(.callout.weight(.medium))
            } else {
                label
            }
        }
        .background(
            tint.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 0.92) : 0.35),
            in: shape
        )
        .overlay(
            shape.stroke(Color.white.opacity(isEnabled ? 0.16 : 0.08), lineWidth: 0.75)
        )
        .contentShape(shape)
    }
}

struct BolabolDestructiveButtonStyle: ButtonStyle {
    var compact: Bool = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(compact ? .caption.weight(.semibold) : .callout.weight(.medium))
            .foregroundStyle(Color(nsColor: .systemRed).opacity(isEnabled ? 1.0 : 0.45))
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 4 : 5)
            .background(
                Color.red.opacity(isEnabled ? (configuration.isPressed ? 0.28 : 0.16) : 0.08),
                in: shape
            )
            .overlay(
                shape.stroke(Color.red.opacity(isEnabled ? 0.55 : 0.22), lineWidth: 0.85)
            )
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == BolabolProminentButtonStyle {
    static var bolabolProminent: BolabolProminentButtonStyle {
        BolabolProminentButtonStyle()
    }

    static func bolabolProminent(
        tint: Color = .blue,
        padded: Bool = true
    ) -> BolabolProminentButtonStyle {
        BolabolProminentButtonStyle(tint: tint, padded: padded)
    }
}

extension ButtonStyle where Self == BolabolDestructiveButtonStyle {
    static var bolabolDestructive: BolabolDestructiveButtonStyle {
        BolabolDestructiveButtonStyle()
    }

    static func bolabolDestructive(compact: Bool = true) -> BolabolDestructiveButtonStyle {
        BolabolDestructiveButtonStyle(compact: compact)
    }
}
