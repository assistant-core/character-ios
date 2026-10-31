import MochiKit
import SwiftUI

/// Mochi full screen, with the conversation UI floating over it.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    /// Window-space edges of the UI floating over Mochi.
    @State private var topBarBottom: CGFloat = 72
    @State private var overlayTop: CGFloat = 0
    @State private var composing = false
    @State private var settingsShown = false
    @State private var pokes = 0

    var body: some View {
        @Bindable var model = model
        let conversation = model.conversation

        ZStack {
            CharacterView(
                model: model,
                chrome: (topBarBottom, overlayTop),
                paused: scenePhase == .background,
                onPoke: { pokes += 1 })
                .ignoresSafeArea()
                .accessibilityElement()
                .accessibilityLabel(Text("Mochi"))
                .accessibilityHint(Text("A plush bunny who talks with you."))
                .accessibilityAction(named: Text("Poke Mochi")) { if model.poke() { pokes += 1 } }

            VStack(spacing: 0) {
                TopBar(
                    status: model.status,
                    captionsOn: $model.captionsOn,
                    composing: $composing,
                    showSettings: settingsAction)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { topBarBottom = $0 }

                Spacer(minLength: 0)

                VStack(spacing: 14) {
                    CaptionBubble(user: bubble.user, assistant: bubble.assistant)
                    // Above the keyboard there is little room; Mochi's face
                    // shows the state, so the pill steps aside.
                    if !(composing && model.status == .live) {
                        StatusPill(content: pill, level: conversation?.level ?? 0, openSettings: openSettings)
                            .transition(.opacity)
                    }
                    if composing && model.status == .live {
                        Composer(send: { conversation?.send(text: $0) }, dismiss: { composing = false })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        Dock(
                            status: model.status,
                            state: conversation?.state ?? .idle,
                            muted: conversation?.muted ?? false,
                            level: conversation?.level ?? 0,
                            toggleCall: model.toggleCall,
                            toggleMute: { conversation.map { $0.setMuted(!$0.muted) } })
                            .transition(.opacity)
                        Text("Press once, then just talk. Interrupt any time.")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.mochiMuted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 384)
                            .opacity(model.isLive ? 0 : 1)
                            .accessibilityHidden(model.isLive)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { overlayTop = $0 }
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: composing)
            }
        }
        .fontDesign(.rounded)
        .background(Color(light: 0xD9D3F6, dark: 0x140F2E))
        .sheet(isPresented: $settingsShown) {
            SettingsView().environment(model)
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: pokes)
        .sensoryFeedback(trigger: model.status) { old, new in
            switch (old, new) {
            case (_, .live): .start
            case (.live, .ended): .stop
            default: nil
            }
        }
        .sensoryFeedback(.selection, trigger: conversation?.muted ?? false)
        .sensoryFeedback(.error, trigger: conversation?.error) { _, new in new != nil }
        .onChange(of: colorScheme, initial: true) { _, scheme in
            model.theme = scheme == .dark ? .dark : .light
        }
        .onChange(of: reduceMotion, initial: true) { _, reduce in
            model.reducedMotion = reduce
        }
        .onChange(of: model.isLive, initial: true) { _, live in
            // A call is like a phone call: keep the screen on.
            UIApplication.shared.isIdleTimerDisabled = live
            if !live { composing = false }
        }
    }

    private var bubble: Caption {
        if model.greeting {
            return Caption(user: "", assistant: String(localized: "Hi there! I'm Mochi. Want to chat?"))
        }
        guard model.captionsOn, let conversation = model.conversation, conversation.status == .live else { return Caption() }
        return conversation.caption
    }

    private var pill: StatusPill.Content {
        guard let conversation = model.conversation else { return .state(.idle) }
        if let error = conversation.error { return .error(error) }
        if conversation.status == .live, let notice = conversation.notice { return .notice(notice) }
        if conversation.status == .live && conversation.muted { return .muted }
        if conversation.status == .ended { return .ended }
        return .state(conversation.state)
    }

    private var openSettings: () -> Void {
        { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
    }

    private var settingsAction: (() -> Void)? {
        #if DEBUG
        { settingsShown = true }
        #else
        nil
        #endif
    }
}
