import Foundation

typealias RemoteEvent = [String: Any]

/// Over an image the cursor points at an absolute position, even while zoomed.
/// Over the touch deck use the current Mac pointer without repositioning it.
struct ScrollRoute {
    private var anchor: CGPoint?

    mutating func forward(delta: CGPoint, cursor: CGPoint, imageFrame: CGRect?, send: (RemoteEvent) -> Void) {
        guard delta.x.isFinite, delta.y.isFinite, delta != .zero else { return }
        if let frame = imageFrame {
            guard !frame.isEmpty, frame.contains(cursor) else { return }
            let point = CGPoint(x: (cursor.x - frame.minX) / frame.width,
                                y: (cursor.y - frame.minY) / frame.height)
            if point != anchor {
                anchor = point
                send(["type":"point", "x":point.x, "y":point.y])
            }
        }
        // The host retains fractional pixels. Preserve both axes and UIKit's
        // scroll direction without the velocity multiplier used for a pointer.
        send(["type":"scroll", "dx":delta.x, "dy":delta.y])
    }
}
