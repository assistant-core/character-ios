import SwiftUI

/// Mochi's name with a presence dot, and the overlay toggles.
struct TopBar: View {
    let status: ConversationStatus
    @Binding var captionsOn: Bool
    @Binding var composing: Bool
    var showSettings: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Nameplate(status: status)
            Spacer(minLength: 0)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if status == .live {
                        IconButton(
                            symbol: "keyboard", active: composing,
                            label: composing ? Text("Hide keyboard") : Text("Type a message")
                        ) { composing.toggle() }
                        .transition(.scale.combined(with: .opacity))
                    }
                    IconButton(
                        symbol: captionsOn ? "captions.bubble.fill" : "captions.bubble", active: captionsOn,
                        label: captionsOn ? Text("Hide captions") : Text("Show captions")
                    ) { captionsOn.toggle() }
                    if let showSettings {
                        IconButton(symbol: "slider.horizontal.3", active: false, label: Text("Developer settings"), action: showSettings)
                    }
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.75), value: status == .live)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct Nameplate: View {
    let status: ConversationStatus

    var body: some View {
        HStack(spacing: 10) {
            PresenceDot(status: status)
            Text("Mochi")
                .font(.system(.headline, design: .rounded, weight: .heavy))
                .foregroundStyle(Color.mochiForeground)
        }
        .padding(.leading, 14)
        .padding(.trailing, 18)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Mochi"))
        .accessibilityValue(status == .live ? Text("In a call") : Text(verbatim: ""))
        .accessibilityAddTraits(.isHeader)
    }
}

/// Grey when idle, amber while connecting, a pulsing green during a call.
private struct PresenceDot: View {
    let status: ConversationStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .opacity(status == .live || status == .connecting ? 1 : 0.55)
            .frame(width: 10, height: 10)
            .background {
                if status == .live && !reduceMotion {
                    Circle()
                        .stroke(Color.mochiListening, lineWidth: 2)
                        .frame(width: 18, height: 18)
                        .scaleEffect(pulse ? 1.6 : 0.6)
                        .opacity(pulse ? 0 : 0.8)
                        .onAppear { pulse = false; withAnimation(.easeOut(duration: 2).repeatForever(autoreverses: false)) { pulse = true } }
                }
            }
            .animation(.easeOut(duration: 0.3), value: status)
    }

    private var color: Color {
        switch status {
        case .live: .mochiListening
        case .connecting: .mochiThinking
        case .idle, .ended: .mochiMuted
        }
    }
}

private struct IconButton: View {
    let symbol: String
    let active: Bool
    let label: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? Color.mochiAccent : Color.mochiMuted)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle(scale: 0.92))
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
