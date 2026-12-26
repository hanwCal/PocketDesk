import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// AppKit frames use a bottom-left origin. Quartz and Accessibility use the
/// upper-left of the primary display. Use the chosen display's local insets
/// so displays to the left of, above or below the primary all work.
enum DeskGeometry {
    static func workspace(screen: CGRect, visible: CGRect, bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + (visible.minX - screen.minX),
               y: bounds.minY + (screen.maxY - visible.maxY),
               width: visible.width, height: visible.height)
    }

    static func bounded(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(bounds.maxX - 1, max(bounds.minX, point.x)),
                y: min(bounds.maxY - 1, max(bounds.minY, point.y)))
    }

    static func target(for size: CGSize, in area: CGRect) -> CGRect {
        CGRect(x: area.minX + max(0, (area.width - size.width) / 2).rounded(.down),
               y: area.minY + max(0, (area.height - size.height) / 2).rounded(.down),
               width: size.width, height: size.height)
    }

    static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 &&
        abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
}

/// All events come from the authenticated owner of the active desktop session.
@MainActor
final class DeskInput {
    var notice: ((String) -> Void)?
    private var display = CGMainDisplayID()
    private var activation: Task<Void,Never>?
    private var bounds: CGRect { CGDisplayBounds(display) }
    private let source = CGEventSource(stateID: .privateState)
    private var isDragging = false
    private var lastPoint: CGPoint?
    private var lastMove = -Double.infinity
    private var scrollRemainder = CGPoint.zero
    private var icons: [pid_t: String] = [:]
    private struct Placement {
        let window: AXUIElement
        let original: CGRect
        let applied: CGRect
    }
    private var fitted: [Placement] = []

    func selectDisplay(_ id: CGDirectDisplayID) {
        cancelInteraction()
        display = id
    }

    func cancelInteraction() {
        activation?.cancel()
        activation = nil
        endDrag()
        lastPoint = nil
        scrollRemainder = .zero
    }

    func handle(_ event: [String: Any]) {
        guard let type = event["type"] as? String, AXIsProcessTrusted(),
              CGDisplayIsActive(display) != 0, !bounds.isEmpty else { return }
        func number(_ key: String) -> CGFloat? {
            guard let value = event[key] as? Double, value.isFinite else { return nil }
            return CGFloat(value)
        }

        switch type {
        case "move":
            guard let dx = number("dx"), let dy = number("dy") else { return }
            let p = currentPoint()
            move(to: CGPoint(x: p.x + dx, y: p.y + dy))
        case "point":
            guard let x = number("x"), let y = number("y"),
                  (0...1).contains(x), (0...1).contains(y) else { return }
            move(to: CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height))
        case "click":
            guard !isDragging else { return }
            activation?.cancel()
            activation = nil
            let right = event["button"] as? String == "right"
            let point = currentPoint()
            let count = event["count"] as? Int == 2 ? 2 : 1
            for click in 1...count {
                mouse(right ? .rightMouseDown : .leftMouseDown, at: point, count: click)
                mouse(right ? .rightMouseUp : .leftMouseUp, at: point, count: click)
            }
        case "down":
            if !isDragging {
                activation?.cancel()
                activation = nil
                let start = currentPoint()
                lastPoint = start
                mouse(.leftMouseDown, at: start, count: 1)
                isDragging = true
            }
        case "up":
            endDrag()
        case "scroll":
            guard let dx = number("dx"), let dy = number("dy") else { return }
            scroll(dx: dx, dy: dy)
        case "text":
            guard let text = event["text"] as? String, text.utf8.count <= 65536, keyboardVisible() else { return }
            typeText(text)
        case "key":
            guard let key = event["key"] as? String, let code = Self.codes[key.lowercased()] else { return }
            var flags: CGEventFlags = key == "+" ? .maskShift : []
            for modifier in event["mods"] as? [String] ?? [] {
                switch modifier {
                case "cmd": flags.insert(.maskCommand)
                case "ctrl": flags.insert(.maskControl)
                case "alt": flags.insert(.maskAlternate)
                case "shift": flags.insert(.maskShift)
                default: return
                }
            }
            if code == kVK_Tab, flags.contains(.maskCommand) {
                cancelInteraction()
                let previous = NSWorkspace.shared.frontmostApplication?.processIdentifier
                keyStroke(code, flags: flags)
                scheduleFit(afterSwitchFrom: previous)
            } else if keyboardVisible() {
                keyStroke(code, flags: flags)
            }
        case "activate":
            guard let id = event["id"] as? String, let pid = pid_t(id),
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { return }
            cancelInteraction()
            let priorApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if app.isHidden { app.unhide() }
            app.activate(options: [])
            scheduleFit(target: app.processIdentifier, afterSwitchFrom: priorApp)
        case "fit":
            cancelInteraction()
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            scheduleFit(target: app.processIdentifier, toggle: true)
        default:
            break
        }
    }

    func reset() {
        cancelInteraction()
        if AXIsProcessTrusted() {
            for saved in fitted where canRestore(saved) { setFrame(saved.original, for: saved.window) }
        }
        fitted.removeAll()
        icons.removeAll()
    }

    func apps() -> [[String: Any]] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier > 0
        }
        let pids = Set(apps.map(\.processIdentifier))
        icons = icons.filter { pids.contains($0.key) }
        return apps.map { app in
            let pid = app.processIdentifier
            if icons[pid] == nil { icons[pid] = Self.icon(app.icon) }
            return ["id": String(pid), "name": app.localizedName ?? "App",
                    "icon": icons[pid] ?? "", "active": app.isActive]
        }
    }

    private static func icon(_ image: NSImage?) -> String {
        guard let image,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return "" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 40, height: 40), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
    }

    // A tap and its preceding absolute move may arrive together, before the WindowServer
    // cursor catches up. Re-read the hardware cursor after a brief idle interval.
    private func currentPoint() -> CGPoint {
        if let lastPoint, isDragging || ProcessInfo.processInfo.systemUptime - lastMove < 0.12 {
            return lastPoint
        }
        if let p = CGEvent(source: nil)?.location, bounds.contains(p) { return p }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func move(to point: CGPoint) {
        let target = DeskGeometry.bounded(point, in: bounds)
        mouse(isDragging ? .leftMouseDragged : .mouseMoved, at: target)
        lastPoint = target
        lastMove = ProcessInfo.processInfo.systemUptime
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, count: Int = 0) {
        let right = type == .rightMouseDown || type == .rightMouseUp
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { return }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        event.post(tap: .cghidEventTap)
    }

    private func endDrag() {
        if isDragging {
            mouse(.leftMouseUp, at: currentPoint(), count: 1)
            isDragging = false
        }
    }

    private func scroll(dx: CGFloat, dy: CGFloat) {
        let x = min(4096, max(-4096, dx + scrollRemainder.x))
        let y = min(4096, max(-4096, dy + scrollRemainder.y))
        scrollRemainder = CGPoint(x: x - x.rounded(.towardZero), y: y - y.rounded(.towardZero))
        guard Int32(x) != 0 || Int32(y) != 0,
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return }
        event.location = currentPoint()
        event.flags = []
        event.post(tap: .cghidEventTap)
    }

    private func keyStroke(_ code: CGKeyCode, flags: CGEventFlags = [], text: [UniChar] = []) {
        // The system app switcher waits for the Command release. Send the entire
        // chord synchronously so losing a connection cannot leave modifiers held.
        let modifiers: [(CGEventFlags, Int)] = [(.maskControl, kVK_Control), (.maskAlternate, kVK_Option),
                                               (.maskShift, kVK_Shift), (.maskCommand, kVK_Command)]
        var active: CGEventFlags = []
        func post(_ key: CGKeyCode, down: Bool, unicode: [UniChar] = []) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
            event.flags = active
            if !unicode.isEmpty { event.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            event.post(tap: .cghidEventTap)
        }
        for (flag, key) in modifiers where flags.contains(flag) {
            active.insert(flag)
            post(CGKeyCode(key), down: true)
        }
        post(code, down: true, unicode: text)
        post(code, down: false, unicode: text)
        for (flag, key) in modifiers.reversed() where flags.contains(flag) {
            active.remove(flag)
            post(CGKeyCode(key), down: false)
        }
    }

    private func typeText(_ text: String) {
        // Quartz keyboard events carry a small UTF-16 buffer. Avoid splitting surrogate pairs,
        // and send Return and Tab as physical keys so terminals and controls recognize them.
        var chunk: [UniChar] = []
        func flush() {
            if !chunk.isEmpty {
                keyStroke(0, text: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar {
            case "\r", "\n":
                flush()
                keyStroke(CGKeyCode(kVK_Return))
            case "\t":
                flush()
                keyStroke(CGKeyCode(kVK_Tab))
            default:
                if chunk.count + scalar.utf16.count > 16 { flush() }
                chunk.append(contentsOf: scalar.utf16)
            }
        }
        flush()
    }

    private static let codes: [String: CGKeyCode] = {
        var map = [
            "return": kVK_Return, "enter": kVK_Return, "escape": kVK_Escape, "esc": kVK_Escape,
            "space": kVK_Space, " ": kVK_Space, "tab": kVK_Tab, "backspace": kVK_Delete,
            "delete": kVK_ForwardDelete, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "home": kVK_Home, "end": kVK_End,
            "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "mute": kVK_Mute,
            "volumeup": kVK_VolumeUp, "volumedown": kVK_VolumeDown,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "`": kVK_ANSI_Grave, "\\": kVK_ANSI_Backslash
        ]
        let keys = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
                    kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
                    kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
                    kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
                    kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
                    kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (key, code) in zip("abcdefghijklmnopqrstuvwxyz0123456789", keys) {
            map[String(key)] = code
        }
        for (index, code) in [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                              kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12].enumerated() {
            map["f\(index + 1)"] = code
        }
        return map.mapValues(CGKeyCode.init)
    }()

    private var usableArea: CGRect? {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }) else { return nil }
        return DeskGeometry.workspace(screen: screen.frame, visible: screen.visibleFrame, bounds: bounds)
    }

    // The frontmost app and its focused window often become available on
    // different run-loop turns. Pin the first success to this request. Never
    // steal focus back after someone has selected a different app or display.
    private func scheduleFit(target: pid_t? = nil, afterSwitchFrom previous: pid_t? = nil, toggle: Bool = false) {
        let selected = display
        activation = Task { [weak self] in
            defer { if !Task.isCancelled { self?.activation = nil } }
            var pid = target
            var found = false
            var restored = false
            for delay in [toggle ? 0 : 65, 90, 140, 220, 320, 400] {
                if delay != 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard let self, !Task.isCancelled, self.display == selected, CGDisplayIsActive(selected) != 0,
                      AXIsProcessTrusted(), let area = self.usableArea, !area.isEmpty else { return }
                guard let app = NSWorkspace.shared.frontmostApplication,
                      app.activationPolicy == .regular, !app.isHidden else { continue }
                if pid == nil && app.processIdentifier != previous { pid = app.processIdentifier }
                guard pid == app.processIdentifier else {
                    if found { return }
                    // Activation can be ignored when the app has only minimized
                    // windows. Retry once, only while the previous app retains focus.
                    if delay == 90, app.processIdentifier == previous, let target,
                       let requested = NSRunningApplication(processIdentifier:target),
                       requested.activationPolicy == .regular {
                        if let window = self.selectedWindow(requested),
                           self.attribute(window, kAXMinimizedAttribute) as? Bool == true {
                            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                            restored = true
                        }
                        AXUIElementSetAttributeValue(self.process(requested), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    }
                    continue
                }
                found = true
                guard let window = self.selectedWindow(app) else { continue }
                if self.attribute(window, "AXFullScreen") as? Bool == true {
                    self.notice?("Leave full screen on the Mac before fitting this window.")
                    return
                }
                if self.attribute(window, kAXMinimizedAttribute) as? Bool == true {
                    if !restored {
                        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        restored = true
                    }
                    continue
                }
                guard let frame = self.frame(of: window), !frame.isEmpty else { continue }
                guard app.isActive, !Task.isCancelled else { return }
                self.fit(window, from: frame, in: area, toggle: toggle)
                return
            }
            if !Task.isCancelled {
                self?.notice?(found ? "No movable window is available for this app." : "Couldn’t switch apps. Tap an app to try again.")
            }
        }
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func process(_ app: NSRunningApplication) -> AXUIElement {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.12)
        return element
    }

    private func window(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let item = attribute(element, key), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        let window = item as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.12)
        return window
    }

    private func selectedWindow(_ app: NSRunningApplication) -> AXUIElement? {
        let root = process(app)
        func eligible(_ window: AXUIElement) -> Bool {
            guard attribute(window, kAXRoleAttribute) as? String == kAXWindowRole else { return false }
            guard let role = attribute(window, kAXSubroleAttribute) as? String else { return true }
            return role == kAXStandardWindowSubrole || role == kAXDialogSubrole
        }
        for key in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let candidate = window(root, key), eligible(candidate) { return candidate }
        }
        // A regular app with only minimized windows can have neither a main nor a focused window.
        let candidates = attribute(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        var minimized: AXUIElement?
        for item in candidates.prefix(32) {
            AXUIElementSetMessagingTimeout(item, 0.12)
            guard eligible(item) else { continue }
            if attribute(item, kAXMinimizedAttribute) as? Bool != true { return item }
            if minimized == nil { minimized = item }
        }
        return minimized
    }

    private func keyboardVisible() -> Bool {
        if activation != nil {
            notice?("Wait for the app to finish switching before typing.")
            return false
        }
        guard NSScreen.screens.count > 1 else { return true }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let focused = window(process(app), kAXFocusedWindowAttribute),
              let rect = frame(of: focused), !rect.intersection(bounds).isEmpty else {
            notice?("Click a window on this display before typing.")
            return false
        }
        return true
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard read(window, kAXPositionAttribute, .cgPoint, into: &origin),
              read(window, kAXSizeAttribute, .cgSize, into: &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func canRestore(_ saved: Placement) -> Bool {
        guard let actual = frame(of: saved.window), DeskGeometry.matches(actual, saved.applied),
              attribute(saved.window, "AXFullScreen") as? Bool != true,
              attribute(saved.window, kAXMinimizedAttribute) as? Bool != true else { return false }
        let title = CGPoint(x: saved.original.midX, y: saved.original.minY + 12)
        return NSScreen.screens.contains { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return false }
            return CGDisplayBounds(id).contains(title)
        }
    }

    private func fit(_ window: AXUIElement, from frame: CGRect, in area: CGRect, toggle: Bool) {
        var original = frame
        if let index = fitted.firstIndex(where: { CFEqual($0.window,window) }) {
            let saved = fitted.remove(at:index)
            if canRestore(saved) {
                // When switching monitors, keep the pre-session frame even if
                // this same window has already been fitted on another screen.
                original = saved.original
                if toggle && bounds.contains(CGPoint(x:frame.midX,y:frame.midY)) {
                    setFrame(original, for:window)
                    return
                }
            }
        }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &writable) == .success, writable.boolValue else {
            notice?("This window can’t be moved.")
            return
        }
        let resizable = AXUIElementIsAttributeSettable(window,kAXSizeAttribute as CFString,&writable) == .success && writable.boolValue
        let desired = resizable ? area : DeskGeometry.target(for:frame.size, in:area)
        if !DeskGeometry.matches(frame,desired) {
            setFrame(desired, for:window, resize:resizable)
        }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard var actual = self.frame(of: window) else {
            notice?("Couldn’t verify the window position.")
            return
        }
        if !DeskGeometry.matches(actual,area) {
            let centered = DeskGeometry.target(for:actual.size, in:area)
            if !DeskGeometry.matches(actual,centered) {
                setFrame(centered, for:window, resize:false)
                actual = self.frame(of:window) ?? actual
            }
            if !actual.intersects(area) { notice?("Couldn’t move the window to this display.") }
            else if !resizable { notice?("This window has a fixed size.") }
            else { notice?("The app limits the size of this window.") }
        }
        if !DeskGeometry.matches(actual,original) {
            fitted.append(Placement(window:window,original:original,applied:actual))
        }
    }

    private func read(_ window: AXUIElement, _ key: String, _ type: AXValueType, into buffer: UnsafeMutableRawPointer) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, key as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(value as! AXValue, type, buffer)
    }

    private func setFrame(_ frame: CGRect, for window: AXUIElement, resize: Bool = true) {
        var origin = frame.origin, size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let dimensions = AXValueCreate(.cgSize, &size) else { return }
        // Let an oversized window pass onto a smaller monitor before expanding
        // it on its destination. Some apps constrain frame changes per display.
        if resize, let old = self.frame(of:window), old.width > frame.width || old.height > frame.height {
            var compact = CGSize(width:min(old.width,size.width),height:min(old.height,size.height))
            if let value = AXValueCreate(.cgSize,&compact) {
                AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,value)
            }
        }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        if resize {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions)
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        }
    }
}
