import Foundation

typealias RemoteEvent = [String: Any]

/// Over an image the cursor points at an absolute position, even while zoomed.
/// Over the touch deck use the current Mac pointer without repositioning it.
struct ScrollRoute {
    enum Mode { case scroll, drag, spaces }
    private var mode: Mode
    private var anchor: CGPoint?
    private var travel = CGPoint.zero
    private var switched = false
    private(set) var dragging = false

    init(mode: Mode = .scroll) { self.mode = mode }

    mutating func finish(send: (RemoteEvent) -> Void) {
        if dragging { send(["type":"up"]) }
        self = ScrollRoute()
    }

    mutating func forward(delta: CGPoint, cursor: CGPoint, imageFrame: CGRect?, ending: Bool = false,
                          send: (RemoteEvent) -> Void) {
        guard !switched, delta.x.isFinite, delta.y.isFinite,
              delta != .zero || (ending && mode == .spaces) else { return }
        if let frame = imageFrame {
            guard !frame.isEmpty, frame.contains(cursor) else { return }
            let point = CGPoint(x: (cursor.x - frame.minX) / frame.width,
                                y: (cursor.y - frame.minY) / frame.height)
            // Keep a modified slide on its original action through lift-off,
            // even when the modifier is released before the fingers.
            if mode != .scroll {
                travel.x += delta.x
                travel.y += delta.y
            }
            if mode == .spaces {
                // Decide the axis once. Replay the entire vertical movement,
                // including a tiny scroll that ended before reaching the threshold.
                if (abs(travel.y) >= 8 || ending) && abs(travel.y) > abs(travel.x) {
                    mode = .scroll
                    forward(delta: travel, cursor: cursor, imageFrame: frame, send: send)
                    return
                }
                guard abs(travel.x) >= 40, abs(travel.x) > 1.5 * abs(travel.y) else { return }
                switched = true
                send(["type":"point", "x":point.x, "y":point.y])
                send(["type":"system", "action":travel.x < 0 ? "spaceRight" : "spaceLeft"])
                return
            }
            if mode == .drag {
                if !dragging {
                    guard hypot(travel.x, travel.y) >= 4 else { return }
                    dragging = true
                    anchor = point
                    send(["type":"point", "x":point.x, "y":point.y])
                    send(["type":"down"])
                }
                guard let anchor else { return }
                send(["type":"point", "x":min(1, max(0, anchor.x + travel.x / frame.width)),
                      "y":min(1, max(0, anchor.y + travel.y / frame.height))])
                return
            }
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
