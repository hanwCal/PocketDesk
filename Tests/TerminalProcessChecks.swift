// Build this test only with -D TERMINAL_PROCESS_CHECKS so that the local
// disposable shell skips user startup files and persistent history.
#if TERMINAL_PROCESS_CHECKS
import Foundation
import Darwin

@main @MainActor
struct TerminalProcessChecks {
    enum Problem: Error { case timedOut, invalidOutput }
    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Problem.timedOut
    }

    static func main() async throws {
        TerminalProcess.runChildIfNeeded()
        let terminal = TerminalProcess()
        defer { terminal.stop() }
        var bytes = Data()
        var exits = 0
        var maxChunk = 0
        func saw(_ token: String) -> Bool { bytes.range(of: Data(token.utf8)) != nil }
        func start() throws {
            try terminal.start(columns: 91, rows: 27, output: { part in
                maxChunk = max(maxChunk, part.count)
                bytes.append(part)
            }, exited: { exits += 1 })
        }
        func send(_ line: String) { terminal.input(Data((line + "\r").utf8)) }
        try start()
        send("[[ -t 0 && -t 1 && -t 2 && -o monitor ]] && printf '\\nPTY_%s\\n' READY")
        try await wait { saw("PTY_READY") || exits > 0 }
        guard exits == 0 else { throw Problem.invalidOutput }
        send("/bin/stty size")
        try await wait { saw("27 91") }
        terminal.resize(columns: 138, rows: 46)
        send("/bin/stty size")
        try await wait { saw("46 138") }
        print("PASS interactive PTY, foreground job control and window resize")
        terminal.setPaused(true)
        let before = bytes.count
        send("printf '%80000sTEST_%s\\n' '' FLOW")
        try await Task.sleep(for: .milliseconds(100))
        guard bytes.count == before else { throw Problem.invalidOutput }
        terminal.setPaused(false)
        try await wait { saw("TEST_FLOW") }
        guard maxChunk <= 16 * 1024, bytes.count >= before + 80_000 else { throw Problem.invalidOutput }
        send("printf 'TEST_%s\\n' FINAL; exit")
        try await wait { exits == 1 }
        guard saw("TEST_FINAL") else { throw Problem.invalidOutput }
        print("PASS backpressure, bounded output and final drain")
        try start()
        terminal.setPaused(true)
        terminal.stop()
        terminal.stop()
        try start()
        send("printf 'TEST_%s\\n' NEW; exit")
        try await wait { exits == 2 }
        guard saw("TEST_NEW") else { throw Problem.invalidOutput }
        print("PASS paused disconnect, immediate restart and exit callback isolation")

        try await channelChecks()
    }

    private static func channelChecks() async throws {
        let pair = Pairing(url: URL(string:"wss://localhost/")!, key: Wire.challenge())
        let server = Wire.challenge(), client = Wire.challenge()
        let desk = try Wire(pair:pair, server:server, client:client, isHost:true)
        let phone = try Wire(pair:pair, server:server, client:client, isHost:false)
        let live = UUID().uuidString
        let stale = UUID().uuidString
        let stream = UUID().uuidString
        var transitions: [Bool] = []
        var opened = 0, ended = 0, sequence = 0
        var received = Data()
        var malformed = false
        let host = HostTerminal(emit: { outgoing in
            guard let message = try? phone.readEvent(desk.event(outgoing)) else { malformed = true; return }
            switch message["type"] as? String {
            case "terminal.opened":
                opened += 1
                if message["id"] as? String != live { malformed = true }
            case "terminal.ended": ended += 1
            case "terminal.output":
                guard message["id"] as? String == live, message["n"] as? Int == sequence + 1,
                      let data = TerminalProtocol.payload(message), data.count <= 16 * 1024 else {
                    malformed = true
                    return
                }
                sequence += 1
                received.append(data)
            default: malformed = true
            }
        }, visibilityChanged: { transitions.append($0) })
        defer { host.stop() }

        func saw(_ token: String) -> Bool { received.range(of: Data(token.utf8)) != nil }
        func event(_ type: String, _ fields: [String: Any], id: String? = nil,
                   allowed: Bool = true, ready: Bool = true) {
            var message = fields
            message["id"] = id ?? live
            message["type"] = "terminal." + type
            guard let decoded = try? desk.readEvent(phone.event(message)) else { malformed = true; return }
            host.handle(decoded, stream: stream, allowed: allowed, ready: ready)
        }
        func input(_ command: String, id: String? = nil) {
            event("input", ["data": Data((command + "\r").utf8).base64EncodedString()], id: id)
        }
        func drain(until complete: () -> Bool) async throws {
            try await wait {
                if sequence > 0 { event("ack", ["n":sequence]) }
                return complete()
            }
        }

        let request: [String: Any] = ["stream":stream, "cols":85, "rows":22]
        event("open", request, id: stale, allowed: false)
        event("open", request, id: stale, ready: false)
        event("open", ["stream":stale, "cols":85, "rows":22], id: stale)
        guard !host.running, transitions.isEmpty, opened == 0, ended == 3 else { throw Problem.invalidOutput }
        event("open", request)
        guard host.running, host.visible, opened == 1 else { throw Problem.invalidOutput }
        input("printf 'TEST_%s\\n' CONNECTED")
        try await drain { saw("TEST_CONNECTED") }

        input("printf 'TEST_%s\\n' STALE", id: stale)
        event("close", [:], id: stale)
        event("visibility", ["visible":false])
        guard host.running, !host.visible else { throw Problem.invalidOutput }
        input("printf 'TEST_%s\\n' HIDDEN")
        event("visibility", ["visible":true])
        event("resize", ["cols":109, "rows":33])
        event("resize", ["cols":88, "rows":24], id: stale)
        input("/bin/stty size; printf 'TEST_%s\\n' VISIBLE")
        try await drain { saw("TEST_VISIBLE") }
        guard saw("33 109"), !saw("TEST_STALE"), !saw("TEST_HIDDEN"),
              transitions == [true, false, true] else { throw Problem.invalidOutput }
        print("PASS channel authorization, stream binding, stale input rejection and visibility")

        // More output than one complete acknowledgement window, even if every
        // read returns a full 16 KiB. A stale ACK cannot restart this shell.
        let base = sequence
        let length = (TerminalProtocol.window + 2) * 16 * 1024
        input("printf '%\(length)sTEST_%s\\n' '' RESUMED")
        try await wait { sequence - base >= TerminalProtocol.window }
        let pausedAt = sequence
        event("ack", ["n":pausedAt], id: stale)
        try await Task.sleep(for: .milliseconds(120))
        guard pausedAt - base == TerminalProtocol.window, sequence == pausedAt,
              !saw("TEST_RESUMED") else { throw Problem.invalidOutput }
        try await drain { saw("TEST_RESUMED") }
        guard sequence > pausedAt, received.count >= length else { throw Problem.invalidOutput }
        input("printf 'TEST_%s\\n' GOODBYE; exit")
        try await drain { !host.running }
        guard !malformed, ended == 4, !host.visible, saw("TEST_GOODBYE"),
              transitions == [true, false, true, false] else { throw Problem.invalidOutput }
        print("PASS eight unacknowledged chunks pause output, valid ACK resumes and exit drains")
    }
}
#else
#error("Build the test with -D TERMINAL_PROCESS_CHECKS to isolate shell history.")
#endif
