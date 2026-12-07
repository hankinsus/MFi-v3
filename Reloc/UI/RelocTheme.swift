import SwiftUI
import UIKit

/// Unified visual tokens, surface styles, and haptic helpers for Reloc.
enum RelocTheme {
    static let accent = Color(red: 0.17, green: 0.45, blue: 0.96)
    static let accentDeep = Color(red: 0.11, green: 0.32, blue: 0.84)
    static let emerald = Color(red: 0.09, green: 0.72, blue: 0.48)
    static let amber = Color(red: 0.95, green: 0.60, blue: 0.12)
    static let crimson = Color(red: 0.90, green: 0.25, blue: 0.27)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accent, accentDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var emeraldGradient: LinearGradient {
        LinearGradient(
            colors: [emerald, Color(red: 0.05, green: 0.56, blue: 0.40)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var crimsonGradient: LinearGradient {
        LinearGradient(
            colors: [crimson, Color(red: 0.76, green: 0.16, blue: 0.20)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func hapticLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func hapticMedium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func hapticSuccess() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Matches the system 「Apple 地图样式」 menu. Ultra-thin blur keeps the map visible.
/// The system menu also lays a warm cream (light) or light-gray (dark) wash on that
/// blur. Ultra-thin alone keeps the dark-mode vibrancy, which reads black.
enum RelocPopoverChrome {
    static let cornerRadius: CGFloat = 28
    static let material: Material = .ultraThinMaterial
    static let stroke = Color.primary.opacity(0.10)
    static let strokeWidth: CGFloat = 0.5
    static let shadow = Color.black.opacity(0.14)
    static let shadowRadius: CGFloat = 2
    static let shadowY: CGFloat = 1

    static func lift(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark:
            return Color.white.opacity(0.20)
        default:
            return Color(red: 0.99, green: 0.975, blue: 0.94).opacity(0.62)
        }
    }
}

struct RelocPopoverPlate<S: InsettableShape>: View {
    @Environment(\.colorScheme) private var colorScheme
    var shape: S

    var body: some View {
        shape.fill(RelocPopoverChrome.material)
            .overlay { shape.fill(RelocPopoverChrome.lift(colorScheme)) }
            .overlay { shape.strokeBorder(RelocPopoverChrome.stroke, lineWidth: RelocPopoverChrome.strokeWidth) }
    }
}

struct RelocPopoverSurface: ViewModifier {
    var cornerRadius: CGFloat = RelocPopoverChrome.cornerRadius

    func body(content: Content) -> some View {
        content
            .background {
                RelocPopoverPlate(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .shadow(color: RelocPopoverChrome.shadow, radius: RelocPopoverChrome.shadowRadius, y: RelocPopoverChrome.shadowY)
    }
}

/// Elevated glass surface for floating map cards and controls.
struct RelocGlassCard: ViewModifier {
    var cornerRadius: CGFloat = RelocPopoverChrome.cornerRadius
    var padding: CGFloat = 15

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .modifier(RelocPopoverSurface(cornerRadius: cornerRadius))
    }
}

extension View {
    func relocPopoverSurface(cornerRadius: CGFloat = RelocPopoverChrome.cornerRadius) -> some View {
        modifier(RelocPopoverSurface(cornerRadius: cornerRadius))
    }

    func relocGlassCard(cornerRadius: CGFloat = RelocPopoverChrome.cornerRadius, padding: CGFloat = 15) -> some View {
        modifier(RelocGlassCard(cornerRadius: cornerRadius, padding: padding))
    }

    @ViewBuilder
    func relocOnChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            self.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

/// Compact pill-shaped floating icon button for the map HUD.
struct MapHUDIconButton: View {
    let systemName: String
    var isActive: Bool = false
    var activeColor: Color = RelocTheme.accent
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button {
            RelocTheme.hapticLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isActive ? .white : (tint ?? .primary))
                .frame(width: 44, height: 44)
                .background {
                    if isActive {
                        Circle().fill(activeColor)
                    } else {
                        RelocPopoverPlate(shape: Circle())
                    }
                }
                .shadow(color: RelocPopoverChrome.shadow, radius: RelocPopoverChrome.shadowRadius, y: RelocPopoverChrome.shadowY)
        }
        .buttonStyle(.plain)
    }
}

/// Primary gradient capsule CTA button used on floating map sheets.
struct RelocPrimaryButton: View {
    let title: String
    let systemImage: String
    var gradient: LinearGradient = RelocTheme.accentGradient
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            RelocTheme.hapticMedium()
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.bold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(disabled ? LinearGradient(colors: [.gray.opacity(0.45), .gray.opacity(0.45)], startPoint: .top, endPoint: .bottom) : gradient)
            )
            .shadow(color: disabled ? .clear : .black.opacity(0.15), radius: 6, y: 3)
        }
        .disabled(disabled)
    }
}

/// Settings-style rounded colored icon badge.
struct SettingsIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Subtle animated pulsing dot for live NMEA states.
struct PulsingStatusDot: View {
    let color: Color
    let isPulsing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            if isPulsing && !reduceMotion {
                Circle()
                    .fill(color.opacity(0.35))
                    .frame(width: 15, height: 15)
                    .scaleEffect(pulse ? 1.35 : 0.75)
                    .opacity(pulse ? 0.0 : 0.85)
                    .animation(.easeOut(duration: 1.25).repeatForever(autoreverses: false), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        .onAppear {
            if isPulsing && !reduceMotion { pulse = true }
        }
        .relocOnChange(of: isPulsing) { active in
            pulse = active && !reduceMotion
        }
        .relocOnChange(of: reduceMotion) { reduced in
            pulse = isPulsing && !reduced
        }
    }
}
