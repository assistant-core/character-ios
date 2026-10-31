import MochiKit
import SwiftUI

/// Three dots that show the conversation state, and what Mochi is doing.
struct StatusPill: View {
    enum Content: Equatable {
        case state(CharacterState)
        case muted
        case ended
        case notice(Conversation.Notice)
        case error(ConversationError)
    }

    let content: Content
    /// Microphone level, 0...1, for the "hearing" dots.
    let level: Float
    var openSettings: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            if case let .error(error) = content {
                // Dots read as "working on it"; an error needs a sign.
                Image(systemName: error == .microphoneDenied ? "mic.slash.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 22)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            } else {
                Indicator(mode: indicatorMode, level: CGFloat(level), animated: !reduceMotion)
            }
            Text(text)
                .multilineTextAlignment(isError ? .leading : .center)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            if case .error(.microphoneDenied) = content, let openSettings {
                Spacer(minLength: 0)
                Button(action: openSettings) {
                    Text("Settings")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 32)
                        .background(Color.mochiDanger, in: .capsule)
                }
                .buttonStyle(PressableStyle(scale: 0.94))
                .fixedSize()
                .accessibilityHint(Text("Opens Settings to allow the microphone."))
            }
        }
        .font(.subheadline.weight(.bold))
        .foregroundStyle(isError ? Color.mochiDanger : Color.mochiMuted)
        .padding(.vertical, 7)
        .padding(.leading, 12)
        .padding(.trailing, 16)
        .frame(minHeight: 36)
        .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: 480)
        .animation(.easeOut(duration: 0.25), value: content)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var isError: Bool {
        if case .error = content { true } else { false }
    }

    private var text: LocalizedStringResource {
        switch content {
        case let .state(state): StatusText.state(state)
        case .muted: "Microphone is muted"
        case .ended: "Conversation ended"
        case let .notice(notice): StatusText.notice(notice)
        case let .error(error): StatusText.error(error)
        }
    }

    private var indicatorMode: Indicator.Mode {
        switch content {
        case let .state(state):
            switch state {
            case .idle: .rest
            case .connecting: .bounce(.mochiThinking)
            case .listening: .breathe
            case .hearing: .level
            case .thinking: .bounce(.mochiThinking)
            case .speaking: .equalize
            }
        case .muted, .ended: .rest
        case .notice: .solid(.mochiThinking)
        case .error: .solid(.mochiDanger)
        }
    }
}

/// The pill's three dots.
private struct Indicator: View {
    enum Mode: Equatable {
        case rest, breathe, level, equalize
        case bounce(Color)
        case solid(Color)
    }

    let mode: Mode
    let level: CGFloat
    let animated: Bool

    var body: some View {
        TimelineView(.animation(paused: !animated || isStatic)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { i in
                    let dot = dot(i, time: t - Double(i) * 0.15)
                    Capsule()
                        .fill(color)
                        .opacity(dot.opacity)
                        .frame(width: 5, height: dot.height)
                        .scaleEffect(dot.scale)
                        .offset(y: dot.offset)
                }
            }
            .frame(width: 22, height: 18)
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }

    private var isStatic: Bool {
        switch mode {
        case .rest, .solid, .level: true
        default: false
        }
    }

    private var color: Color {
        switch mode {
        case .rest: .mochiMuted
        case .breathe, .level: .mochiListening
        case .equalize: .mochiSpeaking
        case let .bounce(color), let .solid(color): color
        }
    }

    private func dot(_ index: Int, time: Double) -> (height: CGFloat, offset: CGFloat, scale: CGFloat, opacity: Double) {
        // Ease-in-out wave in 0...1 for a period.
        func wave(_ period: Double) -> Double { animated ? 0.5 - 0.5 * cos(2 * .pi * time / period) : 0.5 }
        switch mode {
        case .rest: return (5, 0, 1, 0.6)
        case .solid: return (5, 0, 1, 1)
        case .level: return (5 + level * (index == 1 ? 16 : 11), 0, 1, 1)
        case .breathe:
            let w = wave(2.4)
            return (5, 0, 0.85 + 0.3 * w, 0.55 + 0.45 * w)
        case .bounce:
            return (5, 2 - 5 * wave(1.1), 1, 1)
        case .equalize:
            return (5 + 10 * wave(0.9), 0, 1, 1)
        }
    }
}
