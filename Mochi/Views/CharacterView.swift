import MetalKit
import SwiftUI

/// The 3D character, full bleed. Dragging a finger draws Mochi's gaze; a tap
/// on Mochi is a poke.
struct CharacterView: UIViewRepresentable {
    let model: AppModel
    /// Window-space y of the top bar's bottom edge and of the overlay's top
    /// edge; Mochi is framed between them.
    var chrome: (topBarBottom: CGFloat, overlayTop: CGFloat)
    /// No GPU work is allowed in the background.
    var paused = false
    var onPoke: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onPoke: onPoke) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero)
        view.isOpaque = true
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        view.isAccessibilityElement = false
        let renderer = CharacterRenderer(view: view)
        renderer?.update = { [weak model] dt in
            model?.frame(dt) ?? StageFrame(pose: .init(), theme: .light)
        }
        context.coordinator.renderer = renderer

        let pan = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.track(_:)))
        pan.minimumPressDuration = 0
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        context.coordinator.observeLowPower(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.onPoke = onPoke
        let chrome = (top: Float(chrome.topBarBottom), bottom: Float(chrome.overlayTop))
        if let renderer = context.coordinator.renderer, renderer.chrome != chrome { renderer.chrome = chrome }
        if view.isPaused != paused { view.isPaused = paused }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: AppModel
        var onPoke: () -> Void
        var renderer: CharacterRenderer?
        private var lowPowerObserver: (any NSObjectProtocol)?

        init(model: AppModel, onPoke: @escaping () -> Void) {
            self.model = model
            self.onPoke = onPoke
        }

        @objc func track(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, gesture.state == .began || gesture.state == .changed else { return }
            let p = gesture.location(in: view)
            let x = Float(p.x / max(1, view.bounds.width)) * 2 - 1
            let y = 1 - Float(p.y / max(1, view.bounds.height)) * 2
            model.point(at: [x, y])
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, let renderer, renderer.hits(gesture.location(in: view)) else { return }
            if model.poke() { onPoke() }
        }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

        func observeLowPower(_ view: MTKView) {
            lowPowerObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
            ) { [weak view] _ in
                MainActor.assumeIsolated {
                    view?.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
                }
            }
        }

        isolated deinit {
            if let lowPowerObserver { NotificationCenter.default.removeObserver(lowPowerObserver) }
        }
    }
}
