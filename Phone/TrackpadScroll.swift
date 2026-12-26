import GameController
import UIKit

/// Hardware scrolling has no touch count. Keep it separate from finger pans,
/// clicks and keyboard presses, including when the pointer is over a key.
@MainActor
final class TrackpadScroll: NSObject {
    private let pan = UIPanGestureRecognizer()
    private let wheel = UIPanGestureRecognizer()
    private var origin: CGPoint?
    private var initialFlags: UIKeyModifierFlags = []
    private weak var desktop: UIImageView?
    private var route = ScrollRoute()
    private var send: (RemoteEvent) -> Void = { _ in }
    var macGestures = false {
        didSet { if macGestures != oldValue { cancel() } }
    }

    var enabled: Bool {
        get { pan.isEnabled }
        set {
            guard newValue != pan.isEnabled else { return }
            cancel()
            pan.isEnabled = newValue
            wheel.isEnabled = newValue
        }
    }

    var dragging: Bool { route.dragging }

    func target(_ point: CGPoint, modifiers: UIKeyModifierFlags) {
        origin = point
        initialFlags = modifiers
    }

    // Some indirect scroll events carry no modifiers on the pan recognizer.
    // Sample only modifier keys, only once, while the pointer is on the desktop.
    private func modifiers() -> UIKeyModifierFlags {
        let relevant: UIKeyModifierFlags = [.control, .alternate, .command, .shift]
        var flags = initialFlags.union(pan.modifierFlags).intersection(relevant)
        guard flags.isEmpty, let input = GCKeyboard.coalesced?.keyboardInput else { return flags }
        func held(_ code: GCKeyCode) -> Bool { input.button(forKeyCode: code)?.isPressed == true }
        if held(.leftControl) || held(.rightControl) { flags.insert(.control) }
        if held(.leftAlt) || held(.rightAlt) { flags.insert(.alternate) }
        if held(.leftShift) || held(.rightShift) { flags.insert(.shift) }
        if held(.leftGUI) || held(.rightGUI) { flags.insert(.command) }
        return flags
    }

    func cancel() {
        origin = nil
        initialFlags = []
        route.finish(send: send)
    }

    func install(on view: UIView, desktop: UIImageView? = nil, send: @escaping (RemoteEvent) -> Void) {
        self.desktop = desktop
        self.send = send
        // A physical wheel should only scroll, even with a modifier held.
        pan.allowedScrollTypesMask = .continuous
        wheel.allowedScrollTypesMask = .discrete
        for gesture in [pan, wheel] {
            gesture.allowedTouchTypes = []
            gesture.allowedPressTypes = []
            gesture.addTarget(self, action: #selector(scroll))
            gesture.isEnabled = false
            view.addGestureRecognizer(gesture)
        }
    }

    @objc private func scroll(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view, view.window != nil, gesture.isEnabled else { cancel(); return }
        switch gesture.state {
        case .began:
            route.finish(send: send)
            if gesture === pan, desktop != nil, view.traitCollection.userInterfaceIdiom == .pad {
                let flags = modifiers()
                if flags == .control || (macGestures && flags.isEmpty) { route = ScrollRoute(mode: .spaces) }
                if flags == .alternate { route = ScrollRoute(mode: .drag) }
            }
            if origin == nil { origin = gesture.location(in: view) }
        case .changed, .ended: break
        default: cancel(); return
        }
        guard let origin else { return }
        // A short wheel notch can arrive entirely in the first callback.
        let delta = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        route.forward(delta: delta, cursor: origin, imageFrame: desktop?.frame,
                      ending: gesture.state == .ended, send: send)
        if gesture.state == .ended { cancel() }
    }
}
