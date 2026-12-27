import AppKit

@main @MainActor struct Checks {
    static func main() throws {
        let primary = CGRect(x:0,y:0,width:1280,height:800)
        for screen in [
            primary,
            CGRect(x:-1004,y:800,width:1720,height:720),
            CGRect(x:716,y:800,width:1720,height:720),
            CGRect(x:80,y:-1100,width:900,height:1100)
        ] {
            let desktop = CGRect(x:screen.minX,y:primary.height-screen.maxY,width:screen.width,height:screen.height)
            let visible = CGRect(x:screen.minX+50,y:screen.minY+7,width:screen.width-50,height:screen.height-37)
            let goal = DeskGeometry.workspace(screen:screen,visible:visible,bounds:desktop)
            precondition(goal.minY == desktop.minY+30 && goal.minX == desktop.minX+50)
            precondition(goal.size == visible.size)
            let point = DeskGeometry.bounded(CGPoint(x:-5000,y:5000),in:desktop)
            precondition(point == CGPoint(x:desktop.minX,y:desktop.maxY-1))
        }
        print("PASS window placement, menu and Dock insets, pointer bounds")

        let open: [String:Any] = ["id":UUID().uuidString, "stream":"desk", "cols":80, "rows":24]
        precondition(TerminalProtocol.canOpen(open, stream:"desk", allowed:true))
        precondition(!TerminalProtocol.canOpen(open, stream:"stale", allowed:true))
        precondition(!TerminalProtocol.canOpen(open, stream:"desk", allowed:false))
        precondition(!TerminalProtocol.validSize(Int.max, 30) && !TerminalProtocol.validSize(80, -1))
        let raw = Data([0, 3, 9, 27, 255, 240, 160])
        precondition(TerminalProtocol.payload(["data":raw.base64EncodedString()]) == raw)
        precondition(TerminalProtocol.payload(["data":"malformed"]) == nil)
        let oversized = Data(repeating:65, count:TerminalProtocol.maxBytes + 1)
        precondition(TerminalProtocol.payload(["data":oversized.base64EncodedString()]) == nil)
        print("PASS terminal access, stream binding, size limits and binary data")

        let alphabet = KeyboardLayout.letters.rows
        precondition(alphabet[1].joined() == "qwertyuiop" && alphabet[2].joined() == "asdfghjkl")
        precondition(alphabet[3] == ["shift"] + "zxcvbnm".map(String.init) + ["shift"])
        precondition(KeyboardLayout.destination(for: "123") == .numbers)
        precondition(KeyboardLayout.destination(for: "#+=") == .symbols)
        precondition(KeyboardLayout.destination(for: "ABC") == .letters)
        precondition(KeyboardLayout.numbers.rows[1].joined() == "1234567890")
        precondition(KeyboardLayout.character("q", shifted: true) == "Q")
        precondition(KeyboardLayout.character("4", shifted: true) == "$")
        precondition(KeyboardLayout.character("123", shifted: true) == "123")
        var printable = Set<String>()
        for page in KeyboardLayout.allCases {
            let keys = page.rows.flatMap { $0 }
            precondition(!keys.contains("click") && keys.filter { $0 == "backspace" }.count == 1)
            precondition(page.rows[0] == alphabet[0] && page.rows[0].last == "backspace")
            precondition(page.rows[3].last == "shift")
            precondition(page.rows[4] == [page == .letters ? "123" : "ABC", ",", "space", ".", "return"])
            for (index, row) in page.rows.enumerated() where index > 0 {
                let total = row.reduce(CGFloat.zero) { $0 + KeyboardLayout.width(for: $1) }
                precondition(total == (page == .letters && index == 2 ? 9 : 10))
            }
            printable.formUnion(keys.filter { $0.count == 1 })
        }
        for character in "0123456789!@#$%^&*()_+-=[]{}\\|;:'\",.<>/?~\u{60}€£" {
            precondition(printable.contains(String(character)))
        }
        print("PASS touch keyboard geometry, Delete and Return placement, page switches and punctuation")

        func stroke(_ usage: Int, _ characters: String = "", _ base: String = "", _ mods: [String] = []) -> HardwareStroke? {
            HardwareStroke.translate(usage: usage, characters: characters, base: base, mods: mods)
        }
        precondition(stroke(0x04, "a", "a") == .text("a"))
        precondition(stroke(0x04, "A", "a", ["shift"]) == .text("A"))
        precondition(stroke(0x1E, "!", "1", ["shift"]) == .text("!"))
        precondition(stroke(0x08, "é", "e") == .text("é"))
        precondition(stroke(0x2C) == .key("space", []))
        for (usage, input, name) in [(0x2C, " ", "space"), (0x2B, "\t", "tab")] {
            let mac = HardwareStroke.key(name, ["cmd"])
            precondition(stroke(usage, input, input, ["cmd"]) == mac)
            precondition(stroke(usage, input, input, ["alt"]) == mac)
            precondition(HardwareStroke.shortcut(input, mods: ["alt"], optionShortcuts: true) == mac)
            precondition(HardwareStroke.shortcut(input, mods: ["cmd"], optionShortcuts: false) == mac)
            precondition(HardwareStroke.shortcut(input, mods: ["alt"], optionShortcuts: false) == .key(name, ["alt"]))
            precondition(HardwareStroke.translate(usage: usage, characters: input, base: input,
                mods: ["alt"], optionShortcuts: false) == .key(name, ["alt"]))
            precondition(stroke(usage, input, input, ["ctrl","alt"]) == .key(name, ["ctrl","alt"]))
            precondition(!mac.repeatable)
        }
        precondition(stroke(0x2B, "", "", ["alt","shift"]) == .key("tab", ["cmd","shift"]))
        precondition(stroke(0x2C, "", "", ["alt","shift"]) == .key("space", ["alt","shift"]))
        precondition(stroke(0x2C, "", "", ["cmd","alt"]) == .key("space", ["cmd","alt"]))
        precondition(stroke(0x2C, "", "", ["ctrl"]) == .key("space", ["ctrl"]))
        precondition(stroke(0x50, "", "", ["alt"]) == .key("left", ["alt"]))
        precondition(stroke(0x2A) == .key("backspace", []))
        precondition(stroke(0x4C) == .key("delete", []))
        precondition(stroke(0x50, "", "", ["alt", "shift"]) == .key("left", ["alt", "shift"]))
        precondition(stroke(0x2B, "", "", ["shift"]) == .key("tab", ["shift"]))
        precondition(stroke(0x28) == .key("return", []) && stroke(0x58) == .key("return", []))
        precondition(stroke(0x29) == .key("escape", []) && stroke(0x45) == .key("f12", []))
        precondition(stroke(0x06, "c", "c", ["cmd"]) == .key("c", ["cmd"]))
        precondition(stroke(0x06, "", "с", ["ctrl"]) == .key("c", ["ctrl"]))
        precondition(stroke(0x2E, "+", "=", ["cmd","shift"]) == .key("=", ["cmd","shift"]))
        precondition(stroke(0x1D, "y", "y", ["cmd"]) == .key("y", ["cmd"]))
        precondition(stroke(0xE1) == nil && stroke(0x39) == nil && stroke(0xE3) == nil)
        precondition(stroke(0x68, "\u{F710}") == nil && stroke(0x04, "\u{1}") == nil)
        precondition(stroke(0x2A)?.repeatable == true && stroke(0x4F)?.repeatable == true)
        precondition(stroke(0x28)?.repeatable == false && stroke(0x2A, "", "", ["cmd"])?.repeatable == false)
        print("PASS hardware typing, shortcuts, layout changes, navigation, modifiers and repeat policy")

        for (key, swapped) in [(0xE3, false), (0xE7, false), (0xE2, true), (0xE6, true)] {
            var taps = SpotlightTap()
            func tap(_ time: Double, duration: Double = 0.06) -> HardwareStroke? {
                precondition(taps.press(usage: key, down: true, time: time,
                    mods: [swapped ? "alt" : "cmd"], swapCommandOption: swapped) == nil)
                return taps.press(usage: key, down: false, time: time + duration, swapCommandOption: swapped)
            }
            precondition(tap(0) == nil && tap(0.2) == .key("space", ["cmd"]))
            precondition(tap(0.4) == nil)
            taps.cancel()
            precondition(tap(0.6) == nil && tap(1.2) == nil)
            precondition(taps.press(usage: key, down: true, time: 1.3, swapCommandOption: swapped) == nil)
            precondition(taps.press(usage: 0x06, down: true, time: 1.32, swapCommandOption: swapped) == nil)
            precondition(taps.press(usage: key, down: false, time: 1.36, swapCommandOption: swapped) == nil)
            precondition(tap(1.44) == nil && tap(1.6, duration: 0.5) == nil && tap(2.2) == nil)
        }
        precondition(HardwareStroke.shortcut(" ", mods: ["cmd"], optionShortcuts: true,
            swapCommandOption: true) == .key("space", ["alt"]))
        precondition(HardwareStroke.shortcut("\t", mods: ["alt","shift"], optionShortcuts: false,
            swapCommandOption: true) == .key("tab", ["cmd","shift"]))
        precondition(HardwareStroke.translate(usage: 0x50, characters: "", base: "", mods: ["alt","shift"],
            swapCommandOption: true) == .key("left", ["cmd","shift"]))
        precondition(HardwareStroke.translate(usage: 0x06, characters: "ç", base: "c", mods: ["alt"],
            swapCommandOption: true) == .key("c", ["cmd"]))
        precondition(HardwareStroke.translate(usage: 0x06, characters: "", base: "c", mods: ["cmd","alt"],
            swapCommandOption: true) == .key("c", ["cmd","alt"]))
        print("PASS double Command, long holds, interrupted taps, key swap and shortcut precedence")

        var bar = QuickBarPreferences(pinApps: true)
        precondition(bar.actions == [.display, .fit, .trackpad, .keyboard] && !bar.collapsed)
        precondition(QuickBarPreferences(rawValue: bar.rawValue) == bar)
        bar.actions = [.lock, .keyboard, .trackpad]
        bar.collapsed = true
        bar.showDisconnect = false
        bar.showCurrentApp = false
        precondition(QuickBarPreferences(rawValue: bar.rawValue + ",lock,unknown") == bar)
        bar.actions = []
        bar.pinApps = false
        precondition(QuickBarPreferences(rawValue: bar.rawValue) == bar)
        precondition(QuickBarPreferences(rawValue: "v1,true,wrong,true,true") == nil)
        precondition(QuickAction.system.map(\.rawValue) == SystemActions.supported)
        for width: CGFloat in [280, 320, 375, 507, 768, 1024, 1366] {
            for count in [0, 1, 4, QuickAction.allCases.count] {
                for inline in [true, false] {
                    let prefs = QuickBarPreferences(pinApps: inline)
                    let sizes = QuickBarWidths(width: width, preferences: prefs, count: count,
                                               inline: inline, handle: true)
                    let free = width - 12 - 3 * 44 - sizes.title - sizes.actions
                    precondition(free >= (inline ? 44 : 0))
                    precondition(sizes.actions >= (count > 0 ? 44 : 0))
                    precondition(sizes.scrollActions == (sizes.actions < CGFloat(count) * 44))
                }
            }
        }
        print("PASS quick bar preferences, empty and reordered buttons, app space and action overflow")

        var route = ScrollRoute()
        var events: [RemoteEvent] = []
        let zoomed = CGRect(x: -200, y: 40, width: 1200, height: 600)
        let pointer = CGPoint(x: 100, y: 340)
        func scroll(_ delta: CGPoint, at cursor: CGPoint, in frame: CGRect?) {
            route.forward(delta: delta, cursor: cursor, imageFrame: frame) { events.append($0) }
        }
        scroll(.zero, at: pointer, in: zoomed)
        scroll(CGPoint(x: CGFloat.nan, y: 2), at: pointer, in: zoomed)
        scroll(CGPoint(x: 1, y: 2), at: .zero, in: zoomed) // Letterbox
        precondition(events.isEmpty)
        scroll(CGPoint(x: -0.75, y: 1.25), at: pointer, in: zoomed)
        scroll(CGPoint(x: 2, y: 0), at: pointer, in: zoomed)
        scroll(CGPoint(x: 0, y: -5), at: CGPoint(x: 400, y: 340), in: zoomed)
        precondition(events.compactMap { $0["type"] as? String } == ["point","scroll","scroll","point","scroll"])
        precondition(events[0]["x"] as? CGFloat == 0.25 && events[0]["y"] as? CGFloat == 0.5)
        precondition(events[1]["dx"] as? CGFloat == -0.75 && events[1]["dy"] as? CGFloat == 1.25)
        precondition(events[3]["x"] as? CGFloat == 0.5)
        events.removeAll()
        scroll(CGPoint(x: 0, y: -1), at: pointer, in: nil)
        precondition(events.count == 1 && events[0]["type"] as? String == "scroll")
        print("PASS trackpad scroll targeting, zoom, letterbox, fractional axes and relative mode")

        for direction: CGFloat in [-1, 1] {
            events.removeAll()
            route = ScrollRoute(mode: .spaces)
            scroll(CGPoint(x: 160, y: 0), at: .zero, in: zoomed)
            scroll(CGPoint(x: 20 * direction, y: 2), at: pointer, in: zoomed)
            precondition(events.isEmpty)
            scroll(CGPoint(x: 40 * direction, y: -5), at: pointer, in: zoomed)
            scroll(CGPoint(x: 300 * direction, y: 2), at: pointer, in: zoomed)
            route.finish { events.append($0) }
            precondition(events.compactMap { $0["type"] as? String } == ["point", "system"])
            precondition(events[1]["action"] as? String == (direction < 0 ? "spaceRight" : "spaceLeft"))
        }
        events.removeAll()
        route = ScrollRoute(mode: .spaces)
        scroll(CGPoint(x: 2, y: -6), at: pointer, in: zoomed)
        scroll(CGPoint(x: 2, y: -11), at: pointer, in: zoomed)
        precondition(events.last?["type"] as? String == "scroll" && events.last?["dy"] as? CGFloat == -17)
        scroll(CGPoint(x: 80, y: 1), at: pointer, in: zoomed)
        precondition(events.last?["type"] as? String == "scroll") // No switch mid-scroll.
        events.removeAll()
        route = ScrollRoute(mode: .spaces)
        scroll(CGPoint(x: 0.1, y: 1.25), at: pointer, in: zoomed)
        route.forward(delta: .zero, cursor: pointer, imageFrame: zoomed, ending: true) { events.append($0) }
        precondition(events.last?["dy"] as? CGFloat == 1.25)
        events.removeAll()
        route = ScrollRoute(mode: .spaces)
        scroll(CGPoint(x: 26, y: 0.5), at: pointer, in: zoomed)
        route.finish { events.append($0) }
        precondition(events.isEmpty)
        events.removeAll()
        route = ScrollRoute(mode: .drag)
        scroll(CGPoint(x: 100, y: 120), at: .zero, in: zoomed)
        scroll(CGPoint(x: 0, y: 2), at: pointer, in: zoomed)
        precondition(events.isEmpty && !route.dragging)
        scroll(CGPoint(x: 300, y: -152), at: pointer, in: zoomed)
        precondition(route.dragging)
        scroll(CGPoint(x: 2400, y: -2000), at: pointer, in: zoomed)
        route.finish { events.append($0) }
        route.finish { events.append($0) }
        precondition(!route.dragging)
        precondition(events.compactMap { $0["type"] as? String } == ["point", "down", "point", "point", "up"])
        precondition(events[2]["x"] as? CGFloat == 0.5 && events[2]["y"] as? CGFloat == 0.25)
        precondition(events[3]["x"] as? CGFloat == 1 && events[3]["y"] as? CGFloat == 0)
        print("PASS one desktop switch per swipe, vertical fallback, bounded drag and cancellation")

        // Policy only. Don't invoke a system command during verification.
        for action in SystemActions.supported {
            var request:[String:Any] = ["action":action,"stream":"current"]
            precondition(SystemActions.allowed(request,currentStream:"current",canControl:false) == nil)
            precondition(SystemActions.allowed(request,currentStream:"stale",canControl:true) == nil)
            if action == "sleep" {
                precondition(SystemActions.allowed(request,currentStream:"current",canControl:true) == nil)
                request["confirmed"] = true
            }
            precondition(SystemActions.allowed(request,currentStream:"current",canControl:true) == action)
        }
        precondition(SystemActions.allowed(["action":"unsupported","stream":"current"],currentStream:"current",canControl:true) == nil)
        print("PASS action whitelist, live control, display binding and sleep confirmation")

        let first = Pairing(url: URL(string:"wss://desk.example.com/pocketdesk/v1")!, key: Wire.challenge())
        let second = Pairing(url: URL(string:"wss://desk.example.com/pocketdesk/v1/studio")!, key: Wire.challenge())
        var library = try MacLibrary.decode(JSONEncoder().encode(first), legacyName:"Laptop", legacyDisplay:"external")
        let laptopID = library.selectedID!
        precondition(library.selected?.title == "Laptop" && library.selected?.preferredDisplay == "external")
        let studioID = try library.upsert(second)
        precondition(laptopID != studioID && library.macs.count == 2)
        precondition(library.selected?.pair.key == second.key && library.selected?.preferredDisplay == nil)
        library.authenticated(studioID, name:"Mac mini")
        library.rename(studioID, to:"  Studio  ")
        library.rememberDisplay("main", for: studioID)
        library.authenticated(studioID, name:"Renamed on Mac")
        let duplicate = try library.upsert(second)
        precondition(duplicate == studioID && library.macs.count == 2 && library.selected?.title == "Studio")
        library.selectedID = laptopID
        library = try MacLibrary.decode(JSONEncoder().encode(library), legacyName:"Wrong", legacyDisplay:"wrong")
        precondition(library.selected?.title == "Laptop" && library.selected?.preferredDisplay == "external")
        precondition(library.selected?.pair.key == first.key && library.selected?.pair.url == first.url)
        let moved = Pairing(url: URL(string:"wss://other.example.com/pocketdesk/v1")!, key: second.key)
        let updated = try library.upsert(moved)
        precondition(updated == studioID && library.selected?.preferredDisplay == "main" && library.selected?.pair.url == moved.url)
        do {
            try library.upsert(Pairing(url:first.url, key:second.key))
            preconditionFailure("An address collision must leave both Macs intact")
        } catch MacLibrary.Conflict.addressInUse {}
        let rotated = Pairing(url:URL(string:"wss://DESK.example.com:443/pocketdesk/v1")!, key:Wire.challenge())
        do {
            try library.upsert(rotated, replacing:studioID)
            preconditionFailure("Changing a key requires approval for the matching address")
        } catch MacLibrary.Conflict.keyChanged(let id) { precondition(id == laptopID) }
        precondition(library.selectedID == studioID && library.macs.first?.pair.key == first.key)
        try library.upsert(rotated, replacing:laptopID)
        precondition(library.selectedID == laptopID && library.selected?.pair.key == rotated.key)
        precondition(library.macs.count == 2 && library.selected?.preferredDisplay == "external")
        library.forget(laptopID)
        precondition(library.selectedID == studioID && library.selected?.title == "Studio")
        library.rename(studioID, to:"")
        precondition(library.selected?.title == "Renamed on Mac")
        library.forget(studioID)
        precondition(library.selectedID == nil && library.macs.isEmpty)
        precondition((try? MacLibrary.decode(Data("{}".utf8), legacyName:nil, legacyDisplay:nil)) == nil)
        precondition((try? library.upsert(Pairing(url:URL(string:"ws://example.invalid")!,key:Wire.challenge()))) == nil)
        print("PASS existing Mac migration, separate keys and displays, rename, address changes, collisions and forgetting")

        let pair = Pairing(url:URL(string:"wss://example.invalid/v1")!,key:Wire.challenge())
        let server = Wire.challenge(), client = Wire.challenge()
        let host = try Wire(pair:pair,server:server,client:client,isHost:true)
        let phone = try Wire(pair:pair,server:server,client:client,isHost:false)
        let hello = try phone.event(["type":"hello"])
        let received = try host.readEvent(hello)
        precondition(received["type"] as? String == "hello")
        precondition((try? host.readEvent(hello)) == nil)
        for size in [1,1024,128*1024] {
            let original = Data(repeating:0xAF,count:size)
            let encoded = try host.seal(.video,original)
            let (channel,decoded) = try phone.open(encoded)
            precondition(channel == .video && decoded == original)
        }
        print("PASS ordered bidirectional messages, duplicate rejected")
    }
}
