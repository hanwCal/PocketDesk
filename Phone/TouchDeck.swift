import SwiftUI
import UIKit

/// Key buttons and pointer gestures share one touch surface. A pan cancels the
/// pending key press, so scrolling never leaves characters in the active app.
struct TouchDeck: UIViewRepresentable {
    let pad: Bool
    let send: (RemoteEvent) -> Void

    func makeUIView(context: Context) -> KeySurface { KeySurface() }
    func updateUIView(_ view: KeySurface, context: Context) {
        view.send = send
        view.pad = pad
    }
}

private final class Cap: UIButton {
    var token = ""
    var weight: CGFloat = 1
    var baseColor = UIColor.clear
    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? .systemGray : baseColor }
    }
}

final class KeySurface: UIView {
    var send: (RemoteEvent) -> Void = { _ in }
    private let hardwareScroll = TrackpadScroll()
    private var dragging = false
    var pad = false {
        didSet {
            if oldValue != pad {
                endHold()
                hardwareScroll.enabled = pad
                modifiers.removeAll()
                renderKeys()
            }
        }
    }
    private let modifiersAllowed: Set<String> = ["shift", "cmd", "alt", "ctrl"]
    private var modifiers: Set<String> = []
    private var symbols = false
    private var rows: [[Cap]] = []
    private var repeatTimer: Timer?
    private let padHint = UILabel()
    private let feedback = UISelectionFeedbackGenerator()
    private let accent = UIColor(red: 0.48, green: 0.89, blue: 0.86, alpha: 1)
    private let names: [String: String] = [
        "escape":"esc", "shift":"⇧", "backspace":"⌫", "return":"↵", "cmd":"⌘",
        "ctrl":"⌃", "alt":"⌥", "tab":"⇥", "space":"space", "left":"←", "right":"→",
        "up":"↑", "down":"↓", "click":"Click"
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        padHint.numberOfLines = 0
        padHint.textAlignment = .center
        padHint.font = .systemFont(ofSize: 15, weight: .medium)
        padHint.textColor = .secondaryLabel
        padHint.backgroundColor = .white.withAlphaComponent(0.05)
        padHint.layer.cornerRadius = 18
        padHint.layer.cornerCurve = .continuous
        padHint.clipsToBounds = true
        padHint.text = "Slide to move • Tap to click\nTwo fingers to scroll or right-click"
        addSubview(padHint)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(swipe))
        pan.allowedScrollTypesMask = []
        let right = UITapGestureRecognizer(target: self, action: #selector(rightClick))
        right.numberOfTouchesRequired = 2
        right.delaysTouchesEnded = true
        let left = UITapGestureRecognizer(target: self, action: #selector(leftClick))
        left.delegate = self
        let double = UITapGestureRecognizer(target: self, action: #selector(leftClick))
        double.numberOfTapsRequired = 2
        double.delegate = self
        left.require(toFail: double)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(hold))
        hold.minimumPressDuration = 0.38
        hold.delegate = self
        [pan, right, left, double, hold].forEach(addGestureRecognizer)
        hardwareScroll.install(on: self) { [weak self] event in
            guard let self, self.pad else { return }
            self.send(event)
        }
        renderKeys()
    }

    required init?(coder: NSCoder) { nil }

    private var layout: [[String]] {
        let utility = ["escape", "tab", "ctrl", "alt", "cmd", "left", "up", "down", "right", "click"]
        let letters = symbols ? "1234567890" : "qwertyuiop"
        let middle = symbols ? (modifiers.contains("shift") ? "~^|\\{}<>`" : "-/:;()$&@") : "asdfghjkl"
        let bottom = symbols ? (modifiers.contains("shift") ? "+*=_%€£" : "[]#?!\"'") : "zxcvbnm"
        return [utility, letters.map(String.init), middle.map(String.init) + ["backspace"],
                ["shift"] + bottom.map(String.init) + [symbols ? "=" : ";"],
                [symbols ? "ABC" : "123", ",", "space", ".", "/", "return"]]
    }

    private func renderKeys() {
        padHint.isHidden = !pad
        rows.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        rows = []
        if pad { return }
        for (i, tokens) in layout.enumerated() {
            var caps: [Cap] = []
            for token in tokens {
                let cap = Cap(type: .custom)
                cap.token = token
                switch token {
                case "click": cap.weight = 1.35
                case "space": cap.weight = 4.1
                case "123", "ABC", "shift", "return": cap.weight = 1.42
                default: break
                }
                let size: CGFloat = ["escape", "click", "123", "ABC", "space"].contains(token) ? 14 : 21
                cap.titleLabel?.font = .systemFont(ofSize: size, weight: .medium)
                cap.titleLabel?.adjustsFontSizeToFitWidth = true
                cap.titleLabel?.minimumScaleFactor = 0.65
                cap.layer.cornerCurve = .continuous
                cap.layer.cornerRadius = 8
                cap.accessibilityLabel = token
                cap.accessibilityTraits = .keyboardKey
                cap.tag = i
                cap.addTarget(self, action: #selector(typeKey), for: .touchUpInside)
                addSubview(cap)
                caps.append(cap)
            }
            rows.append(caps)
        }
        refresh()
        setNeedsLayout()
    }

    private func refresh() {
        let shifted = modifiers.contains("shift")
        for cap in rows.flatMap({ $0 }) {
            let token = cap.token
            let selected = modifiers.contains(token)
            cap.setTitle(names[token] ?? (shifted ? token.uppercased() : token), for: .normal)
            if selected { cap.accessibilityTraits.insert(.selected) }
            else { cap.accessibilityTraits.remove(.selected) }
            cap.setTitleColor(selected ? .black : token == "click" ? accent : .white, for: .normal)
            let utility = cap.tag == 0 || (names[token] != nil && token != "space")
            cap.baseColor = selected ? accent : UIColor(white: utility ? 0.18 : 0.275, alpha: 1)
            cap.backgroundColor = cap.baseColor
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        padHint.frame = bounds
        guard !rows.isEmpty else { return }
        let gap: CGFloat = bounds.width < 420 ? 3 : 5
        let line = bounds.height / CGFloat(rows.count)
        for (i, row) in rows.enumerated() {
            let unit = bounds.width / row.reduce(0) { $0 + $1.weight }
            var x: CGFloat = 0
            for key in row {
                key.frame = CGRect(x: x, y: CGFloat(i) * line, width: key.weight * unit, height: line)
                    .insetBy(dx: gap / 2, dy: gap / 2)
                x += key.weight * unit
            }
        }
    }

    @objc private func typeKey(_ key: Cap) {
        let token = key.token
        feedback.selectionChanged()
        if modifiersAllowed.contains(token) {
            if !modifiers.insert(token).inserted { modifiers.remove(token) }
            if symbols && token == "shift" { renderKeys() } else { refresh() }
            return
        }
        if token == "123" || token == "ABC" {
            symbols.toggle()
            modifiers.removeAll()
            renderKeys()
            return
        }
        if token == "click" {
            send(["type":"click", "button":"left", "count":1])
        } else if names[token] == nil && modifiers.isSubset(of: ["shift"]) {
            send(["type":"text", "text":modifiers.contains("shift") ? token.uppercased() : token])
        } else {
            send(["type":"key", "key":token, "mods":Array(modifiers)])
        }
        if !modifiers.isEmpty {
            let resetSymbols = symbols && modifiers.contains("shift")
            modifiers.removeAll()
            if resetSymbols { renderKeys() } else { refresh() }
        }
    }

    @objc private func swipe(_ g: UIPanGestureRecognizer) {
        guard g.state == .changed else { return }
        let p = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let scroll = g.numberOfTouches >= 2
        let v = g.velocity(in: self)
        let speed = scroll ? 1.7 : min(5, 0.9 + hypot(v.x, v.y) / 240)
        send(["type": scroll ? "scroll" : "move", "dx":p.x * speed, "dy":p.y * speed])
    }

    @objc private func leftClick(_ g: UITapGestureRecognizer) {
        send(["type":"click", "button":"left", "count":g.numberOfTapsRequired])
    }
    @objc private func rightClick() {
        send(["type":"click", "button":"right", "count":1])
    }

    @objc private func hold(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began where pad:
            dragging = true
            send(["type":"down"])
            feedback.selectionChanged()
        case .changed where dragging:
            let point = g.location(in: self)
            let dx = point.x - lastPoint.x, dy = point.y - lastPoint.y
            send(["type":"move", "dx":dx * 2.5, "dy":dy * 2.5])
        case .began:
            send(["type":"key", "key":"backspace", "mods":[String]()])
            repeatTimer?.invalidate()
            repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.078, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                self.send(["type":"key", "key":"backspace", "mods":[String]()])
            }
        case .ended, .cancelled, .failed:
            endHold()
        default: break
        }
        lastPoint = g.location(in: self)
    }

    private var lastPoint = CGPoint.zero

    private func endHold() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        if dragging {
            dragging = false
            send(["type":"up"])
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { endHold() }
        super.willMove(toWindow: newWindow)
    }
}

extension KeySurface: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UILongPressGestureRecognizer {
            return pad || (touch.view as? Cap)?.token == "backspace"
        }
        return pad
    }
}
