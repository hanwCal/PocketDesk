import SwiftUI
import UIKit

/// Keep the rendered frame and touch transform together. Resizing or rotating resets
/// the zoom so the host's full desktop always remains reachable.
struct RemoteCanvas: UIViewRepresentable {
    let image: UIImage
    let control: Bool
    let reset: Int
    var macGestures = false
    let send: (RemoteEvent) -> Void

    func makeUIView(context: Context) -> DesktopSurface { DesktopSurface() }

    func updateUIView(_ view: DesktopSurface, context: Context) {
        view.update(image, control: control, reset: reset, macGestures: macGestures, send: send)
    }
}

final class DesktopSurface: UIView, UIGestureRecognizerDelegate {
    private let screen = UIImageView()
    private let hardwareScroll = TrackpadScroll()
    private var previousSize = CGSize.zero
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var reset = 0
    private var dragging = false
    private var pressOrigin: CGPoint?
    private var controlling = false
    private var handler: (RemoteEvent) -> Void = { _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isMultipleTouchEnabled = true
        addSubview(screen)
        isAccessibilityElement = true
        accessibilityLabel = "Mac display"
        accessibilityHint = "Tap to click, tap with two fingers to right-click. Pinch to zoom. Hold and move to drag."
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(magnify))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(movePointer))
        pan.allowedScrollTypesMask = []
        let drag = UILongPressGestureRecognizer(target: self, action: #selector(hold))
        let direct = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        pan.allowedTouchTypes = direct
        drag.allowedTouchTypes = direct
        drag.minimumPressDuration = 0.36
        pan.maximumNumberOfTouches = 1
        let pointerDrag = UIPanGestureRecognizer(target: self, action: #selector(clickDrag))
        pointerDrag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pointerDrag.allowedScrollTypesMask = []
        pointerDrag.delegate = self
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scroll))
        scroll.allowedScrollTypesMask = []
        scroll.minimumNumberOfTouches = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tap))
        let double = UITapGestureRecognizer(target: self, action: #selector(tap))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let right = UITapGestureRecognizer(target: self, action: #selector(tap))
        right.numberOfTouchesRequired = 2
        let secondary = UITapGestureRecognizer(target: self, action: #selector(tap))
        secondary.allowedTouchTypes = pointerDrag.allowedTouchTypes
        secondary.buttonMaskRequired = .secondary
        [pinch, pan, drag, pointerDrag, scroll, single, double, right, secondary].forEach(addGestureRecognizer)
        hardwareScroll.install(on: self, desktop: screen) { [weak self] event in
            guard let self, self.controlling, !self.dragging else { return }
            self.handler(event)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancelInteraction),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ image: UIImage, control: Bool, reset token: Int, macGestures: Bool = false,
                send: @escaping (RemoteEvent) -> Void) {
        if (controlling && !control) || reset != token { cancelInteraction() }
        handler = send
        controlling = control
        hardwareScroll.macGestures = macGestures
        hardwareScroll.enabled = control
        if reset != token || image.size != screen.image?.size {
            reset = token
            fit()
        }
        screen.image = image
        if screen.frame.isEmpty { setNeedsLayout() }
    }

    // A scroll hit test uses the actual pointer. By the first pan callback
    // the gesture location already includes some of the scroll movement.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        if let event, event.type == .scroll, target != nil {
            hardwareScroll.target(point, modifiers: event.modifierFlags)
        }
        return target
    }

    private func fit() {
        zoom = 1
        offset = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != previousSize {
            cancelInteraction()
            previousSize = bounds.size
            zoom = 1
            offset = .zero
        }
        guard let size = screen.image?.size, size.width > 0, size.height > 0 else { return }
        let ratio = min(bounds.width / size.width, bounds.height / size.height) * zoom
        let w = size.width * ratio
        let h = size.height * ratio
        let dx = max(0, (w - bounds.width) / 2)
        let dy = max(0, (h - bounds.height) / 2)
        offset.x = min(dx, max(-dx, offset.x))
        offset.y = min(dy, max(-dy, offset.y))
        screen.frame = CGRect(x: bounds.midX - w/2 + offset.x, y: bounds.midY - h/2 + offset.y, width: w, height: h)
    }

    @objc private func magnify(_ g: UIPinchGestureRecognizer) {
        let focus = g.location(in: self)
        let previous = zoom
        zoom = max(1, min(6, previous * g.scale))
        g.scale = 1
        let factor = 1 - zoom / previous
        offset.x += (focus.x - bounds.midX - offset.x) * factor
        offset.y += (focus.y - bounds.midY - offset.y) * factor
        setNeedsLayout()
    }

    @discardableResult
    private func point(_ g: UIGestureRecognizer) -> Bool {
        guard controlling else { return false }
        let location = g.location(in: screen)
        guard screen.bounds.contains(location), !screen.bounds.isEmpty else { return false }
        handler(["type":"point", "x": location.x / screen.bounds.width, "y": location.y / screen.bounds.height])
        return true
    }

    @objc private func movePointer(_ g: UIPanGestureRecognizer) {
        if zoom <= 1 {
            point(g)
        } else {
            let change = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            offset.x += change.x
            offset.y += change.y
            setNeedsLayout()
        }
    }

    @objc private func scroll(_ g: UIPanGestureRecognizer) {
        guard controlling else { return }
        let delta = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        handler(["type":"scroll", "dx":delta.x * 1.5, "dy":delta.y * 1.5])
    }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        guard !hardwareScroll.dragging, !dragging else { return }
        guard point(g) else { return }
        let right = g.numberOfTouchesRequired == 2 || g.buttonMaskRequired == .secondary
        handler(["type":"click", "button":right ? "right" : "left", "count":g.numberOfTapsRequired])
    }

    @objc private func hold(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard !hardwareScroll.dragging, point(g) else { return }
            dragging = true
            handler(["type":"down"])
        case .changed:
            if dragging { point(g) }
        default:
            if dragging { handler(["type":"up"]) }
            dragging = false
        }
    }

    // Remember the button-down location before the pan threshold is crossed.
    // A short click still belongs to the ordinary tap recognizers.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard controlling, touch.type == .indirectPointer, !hardwareScroll.dragging else { return false }
        pressOrigin = touch.location(in: screen)
        return true
    }

    @objc private func clickDrag(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            guard controlling, !dragging, !hardwareScroll.dragging,
                  !gesture.buttonMask.contains(.secondary),
                  let start = pressOrigin, screen.bounds.contains(start) else { return }
            handler(["type":"point", "x":start.x / screen.bounds.width, "y":start.y / screen.bounds.height])
            handler(["type":"down"])
            dragging = true
        }
        guard dragging else { return }
        if gesture.state != .cancelled { point(gesture) }
        if gesture.state == .ended || gesture.state == .cancelled { cancelInteraction() }
    }

    @objc private func cancelInteraction() {
        pressOrigin = nil
        hardwareScroll.cancel()
        if dragging { handler(["type":"up"]); dragging = false }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { cancelInteraction() }
        super.willMove(toWindow: newWindow)
    }
}
