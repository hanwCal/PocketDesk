import AppKit
import CoreVideo

/// In-memory practice surface for a paired phone. No screen, accessibility,
/// microphone, file, or pasteboard access. The host owns the encoder lifetime.
@MainActor
final class PracticeDesk {
    private let stream: DeskCapture
    private let width = 1200, height = 620
    private var pool: CVPixelBufferPool?
    private var timer: Timer?
    private var text: [Character] = []
    private var caret = 0
    private var accent = 0
    private var pointer = CGPoint(x: 378, y: 265)
    private var destination = CGPoint(x: 378, y: 265)
    private var pulse: TimeInterval = -.infinity
    private var dirty = true
    private var status = "Tap a color"
    private var lastSecond = -1
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private let clearButton = CGRect(x: 946, y: 180, width: 194, height: 116)
    private let shades: [NSColor] = [
        .init(srgbRed: 0.44, green: 0.92, blue: 0.82, alpha: 1),
        .init(srgbRed: 0.49, green: 0.75, blue: 1, alpha: 1),
        .init(srgbRed: 0.78, green: 0.66, blue: 1, alpha: 1),
        .init(srgbRed: 1, green: 0.69, blue: 0.50, alpha: 1)
    ]

    init(stream: DeskCapture) { self.stream = stream }

    func start() throws {
        let attrs: [CFString: Any] = [
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess else {
            throw NSError(domain: "PocketDesk.Practice", code: 1)
        }
        try stream.startPractice(width: width, height: height)
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 24, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.tick()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pool = nil
        text.removeAll()
        caret = 0
    }

    private func target(_ index: Int) -> CGRect {
        CGRect(x: 60 + 222 * index, y: 180, width: 198, height: 116)
    }

    func handle(_ event: [String: Any]) {
        guard timer != nil, let kind = event["type"] as? String else { return }
        func number(_ key: String) -> CGFloat {
            guard let value = event[key] as? Double, value.isFinite else { return 0 }
            return CGFloat(value)
        }
        switch kind {
        case "move", "point":
            let x = kind == "point" ? number("x") * 1200 : destination.x + number("dx")
            let y = kind == "point" ? number("y") * 620 : destination.y + number("dy")
            destination = CGPoint(x: min(1199, max(0, x)), y: min(619, max(0, y)))
        case "click", "down":
            pointer = destination
            pulse = ProcessInfo.processInfo.systemUptime
            status = event["button"] as? String == "right" ? "Right click" :
                (event["count"] as? Int == 2 ? "Double click" : "Click")
            if clearButton.contains(pointer) {
                text.removeAll()
                caret = 0
                status = "Cleared"
            } else if let i = shades.indices.first(where: { target($0).contains(pointer) }) {
                accent = i
                status = ["Mint", "Sky", "Iris", "Peach"][i]
            }
        case "scroll":
            status = number("dy") >= 0 ? "Scroll ↑" : "Scroll ↓"
        case "text":
            guard let value = event["text"] as? String else { return }
            insert(value)
        case "key":
            guard let key = event["key"] as? String else { return }
            let modifiers = event["mods"] as? [String] ?? []
            if modifiers.contains("cmd") {
                status = "⌘ " + key.prefix(6).uppercased()
                if key == "backspace" { text.removeFirst(caret); caret = 0 }
            } else {
                status = key.prefix(8).capitalized
                switch key {
                case "backspace": if caret > 0 { caret -= 1; text.remove(at: caret) }
                case "delete": if caret < text.count { text.remove(at: caret) }
                case "space": insert(" ")
                case "tab": insert("    ")
                case "return", "enter": insert(" ↵ ")
                case "left": caret = max(0, caret - 1)
                case "right": caret = min(text.count, caret + 1)
                case "home", "up": caret = 0
                case "end", "down": caret = text.count
                default: if key.count == 1 { insert(key) }
                }
            }
        default: return
        }
        dirty = true
    }

    private func insert(_ string: String) {
        let chars = string.prefix(256).map { $0.isNewline ? Character("↵") : $0 }
        text.insert(contentsOf: chars, at: caret)
        caret += chars.count
        let excess = max(0, text.count - 256)
        text.removeFirst(excess)
        caret = max(0, caret - excess)
        status = "Typing"
    }

    private func tick() {
        let second = Int(Date().timeIntervalSince1970)
        let elapsed = ProcessInfo.processInfo.systemUptime - pulse
        let dx = destination.x - pointer.x, dy = destination.y - pointer.y
        let moving = hypot(dx, dy) > 1
        guard dirty || moving || second != lastSecond || elapsed < 0.36 else { return }
        pointer = moving ? CGPoint(x: pointer.x + dx * 0.72, y: pointer.y + dy * 0.72) : destination
        lastSecond = second
        dirty = false
        guard let pool else { return }
        var pixels: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels) == kCVReturnSuccess, let pixels,
              draw(pixels, elapsed: elapsed) else { return }
        stream.submitPractice(pixels)
    }

    private func draw(_ buffer: CVPixelBuffer, elapsed: TimeInterval) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let bits = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let cg = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                 bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bits) else { return false }
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let ink = NSColor(srgbRed: 0.035, green: 0.065, blue: 0.12, alpha: 1)
        let muted = NSColor(srgbRed: 0.67, green: 0.75, blue: 0.86, alpha: 1)
        let selected = shades[accent]
        func label(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                   _ color: NSColor, _ weight: NSFont.Weight = .medium) {
            (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color
            ])
        }
        func box(_ rect: CGRect, _ color: NSColor, radius: CGFloat = 24) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        ink.setFill()
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        label("Practice", 60, 34, 48, .white, .bold)
        label("•  Live from your Mac", 277, 45, 34, selected, .semibold)
        label(clock.string(from: Date()), 942, 43, 40, .white, .semibold)
        label("Slide to move the pointer. Tap a color or try typing.", 61, 108, 32, muted)
        for i in shades.indices {
            let rect = target(i)
            box(rect, shades[i])
            if i == accent {
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -6, dy: -6), xRadius: 29, yRadius: 29)
                NSColor.white.setStroke()
                ring.lineWidth = 3
                ring.stroke()
            }
            label(["Mint", "Sky", "Iris", "Peach"][i], rect.minX + [61, 71, 74, 53][i], 217, 34, ink, .bold)
        }
        box(clearButton, .white.withAlphaComponent(0.12))
        label("Clear", 1001, 217, 33, .white, .semibold)
        box(CGRect(x: 60, y: 332, width: 1080, height: 167), .white.withAlphaComponent(0.075))
        label("Scratchpad", 90, 350, 29, selected, .semibold)
        label(status, 918, 350, 27, muted)
        let font = NSFont.monospacedSystemFont(ofSize: 43, weight: .medium)
        let content = String(text)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let advance = (String(text.prefix(caret)) as NSString).size(withAttributes: attrs).width
        let start = 93 - max(0, advance - 1000)
        cg.saveGState()
        cg.clip(to: CGRect(x: 90, y: 403, width: 1020, height: 72))
        if text.isEmpty { label("Type here to test the keyboard", 104, 406, 40, muted, .regular) }
        (content as NSString).draw(at: CGPoint(x: start, y: 405), withAttributes: attrs)
        box(CGRect(x: start + advance - 2, y: 406, width: 4, height: 53), selected, radius: 2)
        cg.restoreGState()
        label("Allow PocketDesk Host in Mac Privacy & Security for desktop access.", 61, 539, 30, muted)
        cg.translateBy(x: pointer.x, y: pointer.y)
        if elapsed < 0.33 {
            let radius = 12 + 130 * elapsed
            selected.withAlphaComponent(1 - elapsed / 0.33).setStroke()
            let ring = NSBezierPath(ovalIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
            ring.lineWidth = 6
            ring.stroke()
        }
        let arrow = NSBezierPath()
        arrow.move(to: .zero)
        for p in [CGPoint(x: 6, y: 46), CGPoint(x: 17, y: 36), CGPoint(x: 26, y: 54),
                  CGPoint(x: 35, y: 49), CGPoint(x: 25, y: 31), CGPoint(x: 41, y: 29)] { arrow.line(to: p) }
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 4
        ink.setStroke()
        NSColor.white.setFill()
        arrow.fill()
        arrow.stroke()
        return true
    }
}
