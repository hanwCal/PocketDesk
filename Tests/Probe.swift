import Foundation

// swiftc -swift-version 5 Shared/Wire.swift Tests/Probe.swift -o /private/tmp/pocketdesk-probe
// The default test takes over the session. --check-busy tests a background
// reconnect while another client is connected, without requesting control.
// --handoff connects, then waits for another device to take control.
// No capture payload, application metadata, pairing material or URL is logged.
@main
struct PocketDeskProbe {
    private enum Failure: Error {
        case binaryExpected, unexpectedReplyToInvalidPair, invalidWelcome
        case badRights, badFrame, hostStreamFailed, timedOut, expectedBusy
    }

    static func main() async {
        let handoff = CommandLine.arguments.contains("--handoff")
        let deadline: TimeInterval = handoff ? 45 : 8
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = deadline
        let session = URLSession(configuration: config)
        let timeout = DispatchWorkItem { session.invalidateAndCancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: timeout)
        defer { timeout.cancel(); session.invalidateAndCancel() }

        do {
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
            let pair = try Pairing.read(Data(contentsOf: file))
            if CommandLine.arguments.contains("--check-busy") {
                try await checkBusy(session, pair: pair)
                return
            }
            if handoff {
                try await checkHandoff(session, pair: pair)
                return
            }
            try await checkRefusal(session, pair: pair)
            try await checkSession(session, pair: pair)
        } catch {
            // Foundation network errors can include the complete endpoint.
            let code = error as NSError
            let reason = (error as? Failure).map { String(describing: $0) } ?? "\(code.domain) \(code.code)"
            print("FAIL \(reason)")
            timeout.cancel()
            session.invalidateAndCancel()
            exit(1)
        }
    }

    private static func receive(_ socket: URLSessionWebSocketTask) async throws -> Data {
        guard case let .data(message) = try await socket.receive() else { throw Failure.binaryExpected }
        return message
    }

    private static func hello(_ socket: URLSessionWebSocketTask, pair: Pairing, takeOver: Bool = true) async throws -> Wire {
        socket.maximumMessageSize = 8 * 1024 * 1024
        socket.resume()
        let server = try await receive(socket)
        let client = Wire.challenge()
        let wire = try Wire(pair: pair, server: server, client: client, isHost: false)
        let request = try wire.event(["type": "hello", "client": UUID().uuidString, "takeOver": takeOver])
        try await socket.send(.data(client + request))
        return wire
    }

    private static func checkBusy(_ session: URLSession, pair: Pairing) async throws {
        let socket = session.webSocketTask(with: pair.url)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let wire = try await hello(socket, pair: pair, takeOver: false)
        let reply = try wire.readEvent(try await receive(socket))
        guard reply["type"] as? String == "busy" else { throw Failure.expectedBusy }
        print("PASS another device's automatic reconnect yielded to the current session")
    }

    private static func checkHandoff(_ session: URLSession, pair: Pairing) async throws {
        let socket = session.webSocketTask(with: pair.url)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let wire = try await hello(socket, pair: pair)
        let welcome = try wire.readEvent(try await receive(socket))
        guard welcome["type"] as? String == "welcome" else { throw Failure.invalidWelcome }
        print("PASS test client took control")
        fflush(stdout)
        try await checkBusy(session, pair: pair)
        try await socket.send(.data(wire.event(["type": "ping"])))
        while true {
            let (channel, data) = try wire.open(try await receive(socket))
            guard channel == .event,
                  let event = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "handedOff":
                print("PASS test client received handoff when a device took control")
                return
            case "pong":
                try await Task.sleep(for: .seconds(1))
                try await socket.send(.data(wire.event(["type": "ping"])))
            default: break
            }
        }
    }

    private static func checkRefusal(_ session: URLSession, pair: Pairing) async throws {
        let socket = session.webSocketTask(with: pair.url)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let invalid = Pairing(url: pair.url, key: Wire.challenge())
        _ = try await hello(socket, pair: invalid)
        let began = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await socket.receive()
        } catch {
            // Connection cancellation/reset is expected after the malformed hello.
            // A timeout is inconclusive, even if a later connection would work.
            guard ProcessInfo.processInfo.systemUptime - began < 4,
                  (error as? URLError)?.code != .timedOut else { throw Failure.timedOut }
            print("PASS unpaired client disconnected before welcome")
            return
        }
        throw Failure.unexpectedReplyToInvalidPair
    }

    private static func checkSession(_ session: URLSession, pair: Pairing) async throws {
        let socket = session.webSocketTask(with: pair.url)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let wire = try await hello(socket, pair: pair)
        let welcome = try wire.readEvent(try await receive(socket))
        guard welcome["type"] as? String == "welcome" else { throw Failure.invalidWelcome }
        print("PASS public WSS and authenticated welcome")
        try await socket.send(.data(wire.event(["type": "ping"])))
        var videoAllowed: Bool?
        var pong = false, frame = false
        while !pong || videoAllowed == nil || (videoAllowed == true && !frame) {
            let (channel, data) = try wire.open(try await receive(socket))
            switch channel {
            case .event:
                guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw DeskError.invalidMessage
                }
                switch event["type"] as? String {
                case "rights":
                    guard let video = event["video"] as? Bool, let control = event["control"] as? Bool else {
                        throw Failure.badRights
                    }
                    videoAllowed = video
                    print("PASS rights received (screen=\(video), control=\(control))")
                case "pong":
                    pong = true
                    print("PASS encrypted ping/pong")
                case "streamError", "notice": throw Failure.hostStreamFailed
                default: break
                }
            case .video:
                if !frame {
                    guard isKeyframe(data) else { throw Failure.badFrame }
                    frame = true
                    print("PASS received H.264 keyframe with SPS and PPS")
                }
            case .audio: throw DeskError.invalidMessage
            }
        }
        if !frame { print("SKIP capture requires Mac Screen Recording permission") }
        try await socket.send(.data(wire.event(["type": "bye"])))
    }

    private static func isKeyframe(_ data: Data) -> Bool {
        var offset = data.startIndex
        var types = Set<UInt8>()
        while offset < data.endIndex {
            guard data.endIndex - offset >= 5 else { return false }
            let size = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            offset += 4
            guard size > 0, size <= data.endIndex - offset else { return false }
            types.insert(data[offset] & 31)
            offset += size
        }
        return types.isSuperset(of: [7, 8, 5])
    }
}
