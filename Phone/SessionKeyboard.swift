import SwiftUI
import UIKit

/// A session-scoped responder, independent of the optional touch keyboard.
/// This is not a text field, so taking focus never opens the system keyboard.
struct SessionKeyboard: UIViewRepresentable {
    let enabled: Bool
    var optionShortcuts = true
    var macGestures = false
    var swapCommandOption = false
    let send: (RemoteEvent) -> Void
    let focusChanged: (Bool) -> Void

    func makeUIView(context: Context) -> KeyboardReceiver { KeyboardReceiver() }
    func updateUIView(_ view: KeyboardReceiver, context: Context) {
        view.send = send
        view.focusChanged = focusChanged
        view.optionShortcuts = optionShortcuts
        view.macGestures = macGestures
        view.swapCommandOption = swapCommandOption
        view.enabled = enabled
    }

    static func dismantleUIView(_ view: KeyboardReceiver, coordinator: ()) {
        view.enabled = false
        view.send = nil
        view.focusChanged = nil
    }
}

final class KeyboardReceiver: UIView {
    var send: ((RemoteEvent) -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var optionShortcuts = true
    var macGestures = false {
        didSet { if macGestures != oldValue { spotlight.cancel() } }
    }
    var swapCommandOption = false {
        didSet {
            if swapCommandOption != oldValue {
                spotlight.cancel()
                cancelRepeat()
            }
        }
    }
    var enabled = false {
        didSet {
            if !enabled { releaseFocus() }
            else if !oldValue || !isFirstResponder { requestFocus() }
        }
    }

    private var held = Set<Int>()
    private var spotlight = SpotlightTap()
    private var repeating: Int?
    private var repeatTask: Task<Void, Never>?
    private var ready = false

    override var canBecomeFirstResponder: Bool { enabled }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        spotlight.cancel()
        let center = NotificationCenter.default
        center.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: UIWindow.didResignKeyNotification, object: nil)
        guard let window else { releaseFocus(); return }
        center.addObserver(self, selector: #selector(requestFocus), name: UIWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(releaseFocus), name: UIWindow.didResignKeyNotification, object: window)
        requestFocus()
    }

    private var active: Bool {
        enabled && window?.isKeyWindow == true && window?.windowScene?.activationState == .foregroundActive
    }

    @objc private func requestFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            if !self.isFirstResponder { self.becomeFirstResponder() }
            self.reportFocus(self.isFirstResponder)
        }
    }

    @objc private func releaseFocus() {
        spotlight.cancel()
        cancelRepeat()
        held.removeAll()
        if isFirstResponder { _ = resignFirstResponder() }
        reportFocus(false)
    }

    private func reportFocus(_ value: Bool) {
        guard ready != value else { return }
        ready = value
        focusChanged?(value)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            spotlight.cancel()
            cancelRepeat()
            held.removeAll()
            reportFocus(false)
        }
        return resigned
    }

    private static func modifiers(_ flags: UIKeyModifierFlags) -> [String] {
        var mods = [String]()
        if flags.contains(.command) { mods.append("cmd") }
        if flags.contains(.control) { mods.append("ctrl") }
        if flags.contains(.alternate) { mods.append("alt") }
        if flags.contains(.shift) { mods.append("shift") }
        return mods
    }

    // Priority applies to in-app focus and editing. iPadOS can still take
    // Command-Space and Command-Tab before they reach any app responder.
    override var keyCommands: [UIKeyCommand]? {
        guard enabled else { return nil }
        var commands = [UIKeyCommand]()
        let editing: [UIKeyModifierFlags] = swapCommandOption ? [.command, .alternate] : [.command]
        for modifier in editing {
            for input in ["a", "c", "x", "v", "z", "s", "f", "w", "n", "t"] {
                commands.append(keyCommand(input, modifier))
            }
            commands.append(keyCommand("z", [modifier, .shift]))
        }
        for modifier: UIKeyModifierFlags in [.command, .alternate] {
            commands.append(keyCommand(" ", modifier))
            commands.append(keyCommand("\t", modifier))
            commands.append(keyCommand("\t", [modifier, .shift]))
        }
        return commands
    }

    private func keyCommand(_ key: String, _ flags: UIKeyModifierFlags) -> UIKeyCommand {
        let command = UIKeyCommand(input: key, modifierFlags: flags, action: #selector(forwardShortcut(_:)))
        command.wantsPriorityOverSystemBehavior = true
        command.allowsAutomaticLocalization = false
        return command
    }

    @objc private func forwardShortcut(_ command: UIKeyCommand) {
        spotlight.cancel()
        guard active, isFirstResponder, let input = command.input else { return }
        cancelRepeat()
        send?(HardwareStroke.shortcut(input, mods: Self.modifiers(command.modifierFlags),
                                      optionShortcuts: optionShortcuts, swapCommandOption: swapCommandOption).event)
    }

    private func trackCommand(_ presses: Set<UIPress>, event: UIPressesEvent?, down: Bool) {
        guard macGestures, active, isFirstResponder, held.isEmpty, presses.count == 1,
              let press = presses.first, let key = press.key,
              event?.allPresses.contains(where: { $0 !== press && $0.phase != .ended && $0.phase != .cancelled }) != true else {
            spotlight.cancel()
            return
        }
        let flags = key.modifierFlags.union(event?.modifierFlags ?? [])
        if let stroke = spotlight.press(usage: key.keyCode.rawValue, down: down, time: event?.timestamp ?? press.timestamp,
                                        mods: Self.modifiers(flags), swapCommandOption: swapCommandOption) {
            send?(stroke.event)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        trackCommand(presses, event: event, down: true)
        var remaining = presses
        for press in presses.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard active, isFirstResponder, let key = press.key else { continue }
            let code = key.keyCode.rawValue
            let flags = key.modifierFlags.union(event?.modifierFlags ?? [])
            guard let stroke = HardwareStroke.translate(usage: code, characters: key.characters,
                base: key.charactersIgnoringModifiers, mods: Self.modifiers(flags),
                optionShortcuts: optionShortcuts, swapCommandOption: swapCommandOption) else {
                cancelRepeat()
                continue
            }
            remaining.remove(press)
            guard held.insert(code).inserted else { continue }
            cancelRepeat()
            send?(stroke.event)
            if stroke.repeatable { startRepeat(stroke, code: code) }
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let remaining = presses.filter { !held.contains($0.key?.keyCode.rawValue ?? -1) }
        if !remaining.isEmpty { super.pressesChanged(remaining, with: event) }
    }

    private func finish(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
            guard let code = press.key?.keyCode.rawValue else { return true }
            if code == repeating || (0xE0...0xE7).contains(code) { cancelRepeat() }
            return held.remove(code) == nil
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        trackCommand(presses, event: event, down: false)
        let remaining = finish(presses)
        if !remaining.isEmpty { super.pressesEnded(remaining, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        spotlight.cancel()
        cancelRepeat()
        let remaining = finish(presses)
        if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
    }

    private func cancelRepeat() {
        repeatTask?.cancel()
        repeatTask = nil
        repeating = nil
    }

    private func startRepeat(_ stroke: HardwareStroke, code: Int) {
        repeating = code
        repeatTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(440))
                while !Task.isCancelled {
                    guard let self, self.active, self.isFirstResponder, self.repeating == code else { return }
                    self.send?(stroke.event)
                    try await Task.sleep(for: .milliseconds(55))
                }
            } catch { return }
        }
    }
}
