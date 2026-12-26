import UIKit

/// Hardware scrolling has no touch count. Keep it separate from finger pans,
/// clicks and keyboard presses, including when the pointer is over a key.
@MainActor
final class TrackpadScroll: NSObject {
    private let pan = UIPanGestureRecognizer()
    var origin: CGPoint?
    private weak var desktop: UIImageView?
    private var route = ScrollRoute()
    private var send: (RemoteEvent) -> Void = { _ in }

    var enabled: Bool {
        get { pan.isEnabled }
        set {
            guard newValue != pan.isEnabled else { return }
            origin = nil
            pan.isEnabled = newValue
            route = ScrollRoute()
        }
    }

    func install(on view: UIView, desktop: UIImageView? = nil, send: @escaping (RemoteEvent) -> Void) {
        self.desktop = desktop
        self.send = send
        pan.allowedTouchTypes = []
        pan.allowedPressTypes = []
        pan.allowedScrollTypesMask = [.continuous, .discrete]
        pan.addTarget(self, action: #selector(scroll))
        pan.isEnabled = false
        view.addGestureRecognizer(pan)
    }

    @objc private func scroll(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view, view.window != nil, pan.isEnabled else { return }
        switch pan.state {
        case .began: route = ScrollRoute()
        case .changed, .ended: break
        default: origin = nil; return
        }
        // A short wheel notch can arrive entirely in the first callback.
        let delta = pan.translation(in: view)
        pan.setTranslation(.zero, in: view)
        route.forward(delta: delta, cursor: origin ?? pan.location(in: view), imageFrame: desktop?.frame, send: send)
        if pan.state == .ended { origin = nil }
    }
}
