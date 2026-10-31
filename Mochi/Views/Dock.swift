import MochiKit
import SwiftUI

/// The call button, with the mute button beside it during a call.
struct Dock: View {
    let status: ConversationStatus
    let state: CharacterState
    let muted: Bool
    let level: Float
    let toggleCall: () -> Void
    let toggleMute: () -> Void

    private var inCall: Bool { status == .live || status == .connecting }

    var body: some View {
        HStack(spacing: 14) {
            if status == .live {
                MuteButton(muted: muted, level: listening ? level : nil, action: toggleMute)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            CallButton(inCall: inCall, action: toggleCall)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: status == .live)
    }

    private var listening: Bool { state == .listening || state == .hearing }
}

/// Starts and ends the call: a gradient pill that turns into a red "End".
private struct CallButton: View {
    let inCall: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: inCall ? "xmark" : "mic.fill")
                    .font(.system(size: 19, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(inCall ? "End" : "Talk to Mochi")
                    .font(.system(.headline, design: .rounded, weight: .heavy))
                    .contentTransition(.interpolate)
            }
            .foregroundStyle(.white)
            .padding(.leading, inCall ? 22 : 24)
            .padding(.trailing, inCall ? 26 : 30)
            .frame(height: 62)
            .background {
                ZStack {
                    LinearGradient(colors: [.ctaFrom, .ctaTo], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .opacity(inCall ? 0 : 1)
                    Color.mochiDanger.opacity(inCall ? 1 : 0)
                    if !inCall && !reduceMotion { Sheen() }
                }
                .clipShape(.capsule)
            }
            .overlay {
                // The top edge catches the light.
                Capsule()
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0)], startPoint: .top, endPoint: .center),
                        lineWidth: 1)
            }
            .shadow(color: shadowColor.opacity(colorScheme == .dark ? 0.75 : 0.6), radius: 15, y: 12)
            .shadow(color: (inCall ? Color.mochiDanger : .ctaFrom).opacity(0.4), radius: 5, y: 3)
            .contentShape(.capsule)
        }
        .buttonStyle(PressableStyle(scale: 0.96))
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: inCall)
        .accessibilityLabel(inCall ? Text("End conversation") : Text("Talk to Mochi"))
    }

    private var shadowColor: Color { inCall ? Color(hex: 0xFF4F78) : Color(hex: 0x8B5CF6) }
}

/// A slow highlight that sweeps across the idle call button.
private struct Sheen: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.5) / 4.5
            // Rest for the first 60% of each cycle, then sweep.
            let p = t < 0.6 ? 0 : (t - 0.6) / 0.4
            let eased = p * p * (3 - 2 * p)
            GeometryReader { geo in
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.35), .init(color: .white.opacity(0.35), location: 0.5), .init(color: .clear, location: 0.65)],
                    startPoint: UnitPoint(x: 0, y: 0.4), endPoint: UnitPoint(x: 1, y: 0.6))
                    .frame(width: geo.size.width)
                    .offset(x: (eased * 2 - 1) * geo.size.width)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Mutes the microphone; a ring around it follows the voice level.
private struct MuteButton: View {
    let muted: Bool
    /// Shown while Mochi listens.
    let level: Float?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(muted ? Color.mochiDanger : Color.mochiForeground)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 58, height: 58)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle(scale: 0.94))
        .glassEffect(.regular.interactive(), in: .circle)
        .background {
            Circle()
                .strokeBorder(Color.mochiAccent.opacity(0.5), lineWidth: 3)
                .padding(-5)
                .scaleEffect(1 + CGFloat(level ?? 0) * 0.22)
                .opacity(level != nil && !muted ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: level)
                .animation(.easeOut(duration: 0.2), value: muted)
        }
        .accessibilityLabel(muted ? Text("Unmute microphone") : Text("Mute microphone"))
        .accessibilityAddTraits(muted ? .isSelected : [])
    }
}
