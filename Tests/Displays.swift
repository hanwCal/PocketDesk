import AppKit
import VideoToolbox

/// Uses only its own temporary AppKit window. No desktop image leaves memory.
@main @MainActor
struct DisplayProbe {
    enum Failure: Error { case wrongPacket, noDisplays, wrongStream, notIDR, badWindow, notRestored, timeout }
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect:NSRect(x:90,y:115,width:540,height:330),
             styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title = "PocketDesk • Checking window fit"
        window.isReleasedWhenClosed = false
        let notice = NSTextField(labelWithString:"PocketDesk is checking display switching.\nThis temporary test window closes automatically.")
        notice.font = .systemFont(ofSize:18)
        notice.frame = NSRect(x:24,y:36,width:490,height:72)
        window.contentView?.addSubview(notice)
        window.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+30) { print("FAIL timeout"); exit(1) }
        Task {
            do {
                try await Task.sleep(for:.milliseconds(400))
                try await test(window)
                window.orderOut(nil)
                print("PASS all live display tests")
                exit(0)
            } catch {
                window.orderOut(nil)
                print("FAIL", (error as? Failure).map {String(describing:$0)} ?? String((error as NSError).code))
                exit(1)
            }
        }
        app.run()
    }
    static func test(_ window:NSWindow) async throws {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
        let pair = try Pairing.read(Data(contentsOf:file))
        let client = URLSession.shared.webSocketTask(with:pair.url)
        client.maximumMessageSize = 8*1024*1024
        client.resume()
        defer { client.cancel(with:.normalClosure,reason:nil) }
        func receive() async throws -> Data {
            guard case let .data(data) = try await client.receive() else { throw Failure.wrongPacket }
            return data
        }
        let server = try await receive()
        let nonce = Wire.challenge()
        let wire = try Wire(pair:pair,server:server,client:nonce,isHost:false)
        let modern = !CommandLine.arguments.contains("--classic")
        let hello:[String:Any] = ["type":"hello","version":modern ? 2 : 1]
        try await client.send(.data(nonce + wire.event(hello)))
        func send(_ event: [String:Any]) async throws { try await client.send(.data(wire.event(event))) }
        var selection = "", stream = "", frames = 0, items = [[String:Any]]()
        var shortcuts = 0
        func waitForStream(_ expected:String?) async throws {
            var gotInfo = false
            while true {
                let (kind, bytes) = try wire.open(try await receive())
                if kind == .video {
                    frames += 1
                    try await send(["type":"ack","n":frames])
                    if gotInfo {
                        guard bytes.count > 5 && (bytes[4] & 31 == 7) else { throw Failure.notIDR }
                        try await send(["type":"displayed","stream":stream])
                        return
                    }
                } else if kind == .event {
                    guard let obj = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { throw Failure.wrongPacket }
                    if obj["type"] as? String == "apps", let list = obj["apps"] as? [[String:Any]] {
                        shortcuts = list.filter { ($0["id"] as? String)?.hasPrefix("display/") == true }.count
                    }
                    if obj["type"] as? String == "monitors" {
                        items = obj["items"] as? [[String:Any]] ?? []
                        selection = obj["selected"] as? String ?? ""
                        stream = obj["stream"] as? String ?? ""
                        guard !stream.isEmpty, expected == nil || selection == expected else { throw Failure.wrongStream }
                        gotInfo = true
                    }
                    if obj["type"] as? String == "notice" { print("Host notice:",obj["message"] as? String ?? "") }
                    if obj["type"] as? String == "streamError" { throw Failure.wrongStream }
                }
            }
        }
        try await waitForStream(nil)
        let displays = Monitor.connected()
        guard displays.count == items.count, !items.isEmpty, Set(displays.map(\.id)).count == displays.count else { throw Failure.noDisplays }
        print("PASS monitor list:",displays.count,"classic picker shortcuts:",shortcuts)
        let before = window.frame
        func matches(_ rect:NSRect) -> Bool {
            let f = window.frame
            return !window.styleMask.contains(.fullScreen) && abs(rect.minX-f.minX)<2 && abs(rect.minY-f.minY)<2 && abs(rect.width-f.width)<2 && abs(rect.height-f.height)<2
        }
        for (index,display) in displays.enumerated() {
            if display.id != selection {
                if modern { try await send(["type":"selectMonitor","id":display.id]) }
                else { try await send(["type":"activate","id":"display/"+display.id]) }
                try await waitForStream(display.id)
            }
            print("PASS H.264 stream",index+1)
            guard let screen = NSScreen.screens.first(where:{
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.number
            }) else { throw Failure.noDisplays }
            try await send(["type":"activate","id":String(getpid()),"stream":stream])
            for _ in 0..<22 {
                try await Task.sleep(for:.milliseconds(100))
                if matches(screen.visibleFrame) { break }
            }
            guard matches(screen.visibleFrame) else {
                print("target",screen.visibleFrame,"got",window.frame,"activated",NSApp.isActive)
                throw Failure.badWindow
            }
            print("PASS window moved and fitted with no full screen",index+1)
        }
        if !modern && displays.count > 1 && shortcuts != displays.count { throw Failure.noDisplays }
        try await send(["type":"bye"])
        for _ in 0..<16 {
            try await Task.sleep(for:.milliseconds(100))
            if matches(before) { break }
        }
        guard matches(before) else { throw Failure.notRestored }
        print("PASS original window geometry restored")
    }
}
