import SwiftUI
import SwiftTerm

private final class ShellView: TerminalView {
    override func isProcessTrusted(source: SwiftTerm.Terminal) -> Bool { false }
}

/// The terminal belongs to one DeskLink connection. Keep its screen and
/// scrollback in memory while the user visits a display on the same Mac.
@MainActor
final class RemoteTerminal: NSObject, ObservableObject, @preconcurrency TerminalViewDelegate {
    let id = UUID().uuidString
    let view: TerminalView = ShellView(frame: CGRect(x: 0, y: 0, width: 680, height: 400))
    @Published private(set) var connected = false
    @Published private(set) var ended: String?
    private var visible = true
    private var started = false
    private var lastSize = CGSize.zero
    private var lastPacket = 0
    private var timeout: Task<Void, Never>?
    private var emit: ((RemoteEvent) -> Void)?

    init(emit: @escaping (RemoteEvent) -> Void) {
        self.emit = emit
        super.init()
        view.terminalDelegate = self
        view.linkReporting = .none
        view.changeScrollback(4000)
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "remoteTerminal"
    }

    func present() {
        guard visible, ended == nil, emit != nil else { return }
        let terminal = view.getTerminal()
        if !started {
            started = true
            updateSize(terminal.cols, terminal.rows, opening: true)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, !self.connected, self.ended == nil else { return }
                self.emit?(["type":"terminal.close", "id":self.id])
                self.finish("The Mac didn’t start a shell. Try again.")
            }
        }
        if connected { _ = view.becomeFirstResponder() }
    }

    func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        if !value { _ = view.resignFirstResponder() }
        if started && ended == nil { emit?(["type":"terminal.visibility", "id":id, "visible":value]) }
    }

    func receive(_ event: RemoteEvent) {
        guard event["id"] as? String == id, ended == nil, started, emit != nil else { return }
        switch event["type"] as? String {
        case "terminal.opened":
            timeout?.cancel()
            connected = true
            let terminal = view.getTerminal()
            updateSize(terminal.cols, terminal.rows)
            if visible && view.window != nil { _ = view.becomeFirstResponder() }
        case "terminal.output":
            guard let n = event["n"] as? Int, n == lastPacket + 1,
                  let bytes = TerminalProtocol.payload(event) else {
                emit?(["type":"terminal.close", "id":id])
                finish("Terminal output interrupted. Start a new shell.")
                return
            }
            lastPacket = n
            view.feed(byteArray: Array(bytes)[...])
            emit?(["type":"terminal.ack", "id":id, "n":n])
        case "terminal.ended":
            finish(event["message"] as? String ?? "Shell exited.")
        default: break
        }
    }

    private func finish(_ reason: String) {
        timeout?.cancel()
        connected = false
        ended = reason
        _ = view.resignFirstResponder()
    }

    func dispose() {
        timeout?.cancel()
        if started && ended == nil { emit?(["type":"terminal.close", "id":id]) }
        emit = nil
        view.terminalDelegate = nil
        _ = view.resignFirstResponder()
        view.updateUiClosed()
    }

    private func updateSize(_ columns: Int, _ rows: Int, opening: Bool = false) {
        let w = min(512, max(2, columns)), h = min(256, max(2, rows))
        let size = CGSize(width: w, height: h)
        guard opening || (connected && size != lastSize) else { return }
        lastSize = size
        emit?(["type":opening ? "terminal.open" : "terminal.resize", "id":id, "cols":w, "rows":h])
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        updateSize(newCols, newRows)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard connected, visible, !data.isEmpty else { return }
        var remaining = data
        while !remaining.isEmpty {
            let part = remaining.prefix(TerminalProtocol.maxBytes)
            emit?(["type":"terminal.input", "id":id, "data":Data(part).base64EncodedString()])
            remaining = remaining.dropFirst(part.count)
        }
    }

    // Shell output cannot change local navigation or access the clipboard.
    func requestOpenLink(source: TerminalView, link: String, params: [String:String]) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
