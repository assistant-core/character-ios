import SwiftUI

/// What was said, in a bubble pointing up at Mochi: the user's last words
/// small on top, Mochi's current sentence below.
struct CaptionBubble: View {
    let user: String
    let assistant: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isEmpty: Bool { user.isEmpty && assistant.isEmpty }

    var body: some View {
        VStack(spacing: 4) {
            if !user.isEmpty {
                Text("“\(user)”")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.mochiMuted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if !assistant.isEmpty {
                Text(assistant)
                    .font(sizeClass == .compact ? .body.weight(.bold) : .title3.weight(.bold))
                    .foregroundStyle(Color.mochiForeground)
                    .lineLimit(3)
                    .lineSpacing(2)
                    .contentTransition(.opacity)
                    .id(assistant)
                    .transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 28)
        .padding(.horizontal, sizeClass == .compact ? 18 : 22)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .glassEffect(.regular, in: BubbleShape(cornerRadius: sizeClass == .compact ? 22 : 26))
        .frame(maxWidth: 576)
        .opacity(isEmpty ? 0 : 1)
        .scaleEffect(isEmpty && !reduceMotion ? 0.96 : 1, anchor: .top)
        .offset(y: isEmpty && !reduceMotion ? 8 : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.62), value: isEmpty)
        .animation(.easeOut(duration: 0.3), value: assistant)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(isEmpty)
    }
}
