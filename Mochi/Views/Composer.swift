import SwiftUI

/// Type to Mochi when talking out loud is not an option. Mochi still answers
/// out loud.
struct Composer: View {
    let send: (String) -> Void
    let dismiss: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                TextField("Message Mochi", text: $text, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(Color.mochiForeground)
                    .focused($focused)
                    .submitLabel(.send)
                    .onChange(of: text) { _, new in
                        // A vertical field types Return as a newline and never
                        // calls onSubmit, so the send key arrives here.
                        guard new.contains("\n") else { return }
                        text = new.replacingOccurrences(of: "\n", with: " ")
                        submit()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24, style: .continuous))
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(
                            LinearGradient(colors: [.ctaFrom, .ctaTo], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: .circle)
                        .opacity(canSend ? 1 : 0.45)
                }
                .buttonStyle(PressableStyle(scale: 0.9))
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
            }
        }
        .onAppear { focused = true }
        .onChange(of: focused) { _, isFocused in
            if !isFocused && text.isEmpty { dismiss() }
        }
    }

    private func submit() {
        guard canSend else { return }
        send(text)
        text = ""
    }
}
