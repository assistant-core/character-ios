import SwiftUI

/// The web build's design tokens.
extension Color {
    static let mochiForeground = Color(light: 0x2B2245, dark: 0xF4F0FF)
    static let mochiMuted = Color(light: 0x6E6488, dark: 0xB4AACF)
    static let mochiAccent = Color(light: 0x8B7BFF, dark: 0xAB9FFF)
    static let mochiDanger = Color(hex: 0xFF5F7E)
    static let mochiListening = Color(hex: 0x2FCF8F)
    static let mochiThinking = Color(hex: 0xFFB648)
    static let mochiSpeaking = Color(hex: 0xFF7EB6)
    static let ctaFrom = Color(hex: 0xFF7EB6)
    static let ctaTo = Color(hex: 0x8B7BFF)

    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity)
    }

    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
        })
    }
}

/// Shrinks a little while pressed, springing back on release.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// A speech bubble with its tail pointing up at the character.
struct BubbleShape: Shape {
    var cornerRadius: CGFloat = 24
    var tail: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let body = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
        let tip = Path(roundedRect: CGRect(x: -tail / 2, y: -tail / 2, width: tail, height: tail), cornerRadius: 4)
            .applying(CGAffineTransform(rotationAngle: .pi / 4))
            .applying(CGAffineTransform(translationX: rect.midX, y: rect.minY + 3))
        return body.union(tip)
    }
}
