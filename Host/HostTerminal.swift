import Foundation

/// At most one shell belongs to a paired viewer. The PTY remains live during a
/// display switch, but only receives keystrokes while Terminal is in front.
@MainActor
final class HostTerminal {
    private var process: TerminalProcess?
    private var id = ""
    private var sent = 0
    private var acknowledged = 0
    private let emit: ([String: Any]) -> Void
    private let visibilityChanged: (Bool) -> Void
    private(set) var visible = false
    var running: Bool { process != nil }

    init(emit: @escaping ([String: Any]) -> Void, visibilityChanged: @escaping (Bool) -> Void) {
        self.emit = emit
        self.visibilityChanged = visibilityChanged
    }

    private func show(_ active: Bool) {
        guard visible != active else { return }
        visible = active
        visibilityChanged(active)
    }

    func handle(_ message: [String: Any], stream: String, allowed: Bool, ready: Bool) {
        guard let type = message["type"] as? String, let request = message["id"] as? String,
              UUID(uuidString: request) != nil else { return }
        if type == "terminal.open" {
            guard !running, TerminalProtocol.canOpen(message, stream: stream, allowed: allowed && ready),
                  let cols = message["cols"] as? Int, let rows = message["rows"] as? Int else {
                emit(["type":"terminal.ended", "id":request, "message":"Check Terminal access on the Mac and try again."])
                return
            }
            let shell = TerminalProcess()
            process = shell
            id = request
            sent = 0
            acknowledged = 0
            do {
                try shell.start(columns: cols, rows: rows, output: { [weak self, weak shell] bytes in
                    guard let self, let shell, self.process === shell else { return }
                    self.sent += 1
                    if self.sent - self.acknowledged >= TerminalProtocol.window { shell.setPaused(true) }
                    self.emit(["type":"terminal.output", "id":request, "n":self.sent, "data":bytes.base64EncodedString()])
                }, exited: { [weak self, weak shell] in
                    guard let self, let shell, self.process === shell else { return }
                    self.stop("Shell exited.")
                })
                show(true)
                emit(["type":"terminal.opened", "id":request])
            } catch {
                stop("Couldn’t start the shell on the Mac.")
            }
            return
        }
        guard request == id, let process else { return }
        guard allowed else { stop("Terminal access ended."); return }
        switch type {
        case "terminal.input":
            if visible, let data = TerminalProtocol.payload(message) { process.input(data) }
        case "terminal.resize":
            if let cols = message["cols"] as? Int, let rows = message["rows"] as? Int,
               TerminalProtocol.validSize(cols, rows) { process.resize(columns: cols, rows: rows) }
        case "terminal.visibility":
            if let active = message["visible"] as? Bool { show(active) }
        case "terminal.ack":
            if let n = message["n"] as? Int, n > acknowledged, n <= sent {
                acknowledged = n
                if sent - n < TerminalProtocol.window { process.setPaused(false) }
            }
        case "terminal.close": stop("Terminal closed.")
        default: break
        }
    }

    func stop(_ notice: String? = nil) {
        guard let shell = process else { return }
        process = nil
        shell.stop()
        show(false)
        if let notice { emit(["type":"terminal.ended", "id":id, "message":notice]) }
        id = ""
    }
}
