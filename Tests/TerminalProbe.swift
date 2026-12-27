import Foundation

/// Optional live smoke test. Requires an idle paired host with Terminal enabled.
/// Send printable input with no Return, discard it, and never log shell output.
@main
struct TerminalProbe {
    enum Failure: Error { case reply, busy, disabled, unavailable, output }
    static func main() async {
        let session = URLSession(configuration: .ephemeral)
        let timer = DispatchWorkItem { session.invalidateAndCancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timer)
        do {
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
            try await check(session, pair: Pairing.read(Data(contentsOf: file)))
        } catch {
            print("FAIL", (error as? Failure).map { String(describing:$0) } ?? "connection or timeout")
            exit(1)
        }
        timer.cancel()
        session.invalidateAndCancel()
    }

    private static func check(_ session: URLSession, pair: Pairing) async throws {
        let socket = session.webSocketTask(with: pair.url)
        socket.maximumMessageSize = 8 * 1024 * 1024
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason:nil) }
        func read() async throws -> Data {
            guard case .data(let data) = try await socket.receive() else { throw Failure.reply }
            return data
        }
        let nonce = Wire.challenge()
        let wire = try Wire(pair:pair, server:try await read(), client:nonce, isHost:false)
        let hello = try wire.event(["type":"hello", "client":UUID().uuidString, "version":2, "takeOver":false])
        try await socket.send(.data(nonce + hello))
        let welcome = try wire.readEvent(try await read())
        if welcome["type"] as? String == "busy" { throw Failure.busy }
        guard welcome["type"] as? String == "welcome", welcome["terminal"] is Bool else { throw Failure.unavailable }
        let id = UUID().uuidString
        var stream = "", count = 0, output = Data()
        var allowed = welcome["terminal"] as? Bool == true
        func send(_ type: String, _ fields: [String:Any] = [:]) async throws {
            var event = fields
            event["type"] = type
            event["stream"] = stream
            event["id"] = id
            try await socket.send(.data(wire.event(event)))
        }
        func input(_ value: String) async throws {
            try await send("terminal.input", ["data": Data(value.utf8).base64EncodedString()])
        }
        func wait(_ expected: String, marker: String? = nil) async throws {
            while true {
                let (channel, bytes) = try wire.open(try await read())
                if channel == .video {
                    count += 1
                    try await send("ack", ["n":count])
                    if expected == "video", !stream.isEmpty { return }
                    continue
                }
                guard channel == .event, let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                      let type = event["type"] as? String else { continue }
                if type == "terminal.access" { allowed = event["enabled"] as? Bool == true }
                if type == "monitors" { stream = event["stream"] as? String ?? "" }
                if type == "terminal.ended", expected != type { throw Failure.unavailable }
                if type == "terminal.output" {
                    guard event["id"] as? String == id, let n = event["n"] as? Int,
                          let data = TerminalProtocol.payload(event) else { throw Failure.output }
                    try await send("terminal.ack", ["n":n])
                    output.append(data)
                    if output.count > 131072 { throw Failure.output }
                }
                if type == expected, marker.map({ output.range(of:Data($0.utf8)) != nil }) ?? true { return }
            }
        }
        try await wait("video")
        guard allowed else { throw Failure.disabled }
        try await send("displayed")
        try await send("terminal.open", ["cols":90,"rows":30])
        try await wait("terminal.opened")
        try await wait("terminal.output")
        try await Task.sleep(for:.milliseconds(500))
        try await input("deskprobe")
        try await wait("terminal.output", marker:"deskprobe")
        try await input("\u{15}")
        try await send("terminal.visibility", ["visible":false])
        try await wait("video")
        try await send("terminal.visibility", ["visible":true])
        try await send("terminal.resize", ["cols":108,"rows":33])
        try await input("resumeprobe")
        try await wait("terminal.output", marker:"resumeprobe")
        try await input("\u{15}")
        try await send("terminal.close")
        try await wait("terminal.ended")
        try await wait("video")
        try await send("bye")
        print("PASS encrypted terminal, input echo, desktop return, shell resume, resize request and clean close")
    }
}
