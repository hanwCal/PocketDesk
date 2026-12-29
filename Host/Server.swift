import AppKit
import Network

@MainActor
final class DeskServer {
    let listener: NWListener
    private let pair: Pairing
    private var peers = [ObjectIdentifier: DesktopPeer]()
    private var viewer: DesktopPeer?
    fileprivate let power: Availability
    private let changed: () -> Void
    var active: Bool { viewer != nil }
    var computing: Bool { peers.values.contains { $0.computeOnly } }
    var computeEnabled = UserDefaults.standard.bool(forKey: "computeEnabled") {
        didSet {
            UserDefaults.standard.set(computeEnabled, forKey:"computeEnabled")
            if !computeEnabled {
                for peer in Array(peers.values) where peer.computeOnly { peer.close() }
            }
            changed()
        }
    }
    fileprivate func admitCompute() { changed() }
    var terminalActive: Bool { viewer?.terminal.running == true }
    var terminalEnabled = UserDefaults.standard.bool(forKey: "terminalEnabled") {
        didSet {
            UserDefaults.standard.set(terminalEnabled, forKey: "terminalEnabled")
            viewer?.updateTerminalAccess()
        }
    }
    var paused = false {
        didSet { if paused { for peer in Array(peers.values) { peer.close() } } }
    }
    func dropConnections() { for peer in Array(peers.values) { peer.close() } }
    func refreshAfterWake() { viewer?.refreshMonitors(force:true) }
    init(power: Availability, changed: @escaping () -> Void) throws {
        self.power = power
        self.changed = changed
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
        pair = try Pairing.read(Data(contentsOf: file))
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1", port:8894)
        params.allowLocalEndpointReuse = true
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 256 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, !self.paused, self.peers.count < 8 else { connection.cancel(); return }
                let peer = DesktopPeer(connection, owner:self, pair:self.pair)
                self.peers[ObjectIdentifier(peer)] = peer
                peer.begin()
            }
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("Listener failed: %@", error.localizedDescription) }
        }
        listener.start(queue: .main)
    }
    fileprivate func admit(_ peer: DesktopPeer, takeOver:Bool) -> Bool {
        if let current = viewer {
            guard takeOver || (peer.clientID != nil && peer.clientID == current.clientID) else { return false }
            current.yieldToDevice()
        }
        viewer = peer
        changed()
        return true
    }
    fileprivate func remove(_ peer: DesktopPeer) {
        peers.removeValue(forKey:ObjectIdentifier(peer))
        if viewer === peer { viewer = nil; changed() }
        if peer.computeOnly { changed() }
    }
}

@MainActor
private final class DesktopPeer {
    private let connection: NWConnection
    private weak var owner: DeskServer?
    private let pair: Pairing
    private let challenge = Wire.challenge()
    private(set) var clientID: UUID?
    private var wire: Wire?
    private var open = true
    fileprivate private(set) var computeOnly = false
    private let compute = HostCompute()
    private var input: DeskInput?
    private var capture: DeskCapture?
    private var timeout: Timer?
    private let cover = DisplayCover()
    private var practice: PracticeDesk?
    private lazy var exchange = HostExchange { [weak self] in self?.event($0) }
    fileprivate lazy var terminal = HostTerminal(emit: { [weak self] in self?.event($0) },
        visibilityChanged: { [weak self] visible in
            guard let self else { return }
            self.input?.cancelInteraction()
            self.capture?.pauseEncoding(visible)
            if !visible && self.open && !self.ending {
                self.lastVideo = Date()
                self.capture?.requestKeyframe()
            }
        })
    private var terminalAvailable = false

    private var unlocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String:Any],
              session[kCGSessionOnConsoleKey] as? Bool == true else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
    }
    fileprivate func updateTerminalAccess() {
        let allowed = owner?.terminalEnabled == true && strictStream && practice == nil &&
            desktopAuthorized && unlocked
        guard terminalAvailable != allowed else { return }
        terminalAvailable = allowed
        if !allowed { terminal.stop("Terminal access ended on this Mac.") }
        event(["type":"terminal.access", "enabled":allowed])
    }
    private var readyForInput = false
    private var ending = false
    private let actions = SystemActions()
    private var monitors: [Monitor] = []
    private var target: Monitor?
    private var streamToken = ""
    private var strictStream = false
    private var displayCovered = false
    private var restarts = 0
    private var suspended = false
    private var lastSeen = Date()
    private var lastApps = ""
    private var lastRights = ""
    private var desktopAuthorized = false
    private var lastVideo = Date()
    private var pending = 0
    private var needIDR = false
    private var requestedAudio = false
    private var activity: NSObjectProtocol?
    private var bitrate = 3_000_000
    private var lastChange = Date()
    private var sequence = 0
    private var acked = 0

    init(_ connection:NWConnection, owner:DeskServer, pair:Pairing) {
        self.connection = connection
        self.owner = owner
        self.pair = pair
    }
    func begin() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.open else { return }
                switch state {
                case .ready: self.write(self.challenge); self.receive()
                case .cancelled, .failed: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        timeout = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }
    private func tick() {
        guard Date().timeIntervalSince(lastSeen) < (wire == nil ? 5 : computeOnly ? 60 : 12) else { close(); return }
        guard wire != nil, !computeOnly, !ending else { return }
        checkRights()
        updateTerminalAccess()
        refreshMonitors()
        if terminal.visible { return }
        refreshApps()
        if suspended, let target, CGDisplayIsAsleep(target.number) == 0, Date().timeIntervalSince(lastVideo) > 3 {
            recoverStream(streamToken)
        } else if Date().timeIntervalSince(lastVideo) > 2 { capture?.requestKeyframe() }
        if Date().timeIntervalSince(lastChange) > 3 {
            if sequence - acked > 7 { bitrate = max(550_000, bitrate * 2 / 3) }
            else if sequence - acked <= 4 { bitrate = min(4_000_000, bitrate + 250_000) }
            capture?.setBitrate(bitrate)
            lastChange = Date()
        }
    }
    private func receive() {
        guard open else { return }
        connection.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, self.open else { return }
                guard error == nil, let data, data.count <= 262144,
                      (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode == .binary else { self.close(); return }
                do {
                    if let wire = self.wire {
                        let event = try wire.readEvent(data)
                        self.lastSeen = Date()
                        self.handle(event)
                    } else {
                        guard data.count > 32, data.count < 1024 else { throw DeskError.invalidMessage }
                        let wire = try Wire(pair:self.pair, server:self.challenge, client:Data(data.prefix(32)), isHost:true)
                        let hello = try wire.readEvent(Data(data.dropFirst(32)))
                        guard self.owner?.paused == false else { throw DeskError.invalidMessage }
                        self.wire = wire
                        if hello["type"] as? String == "compute.hello" {
                            guard hello["version"] as? Int == 1, self.owner?.computeEnabled == true else {
                                self.event(["type":"compute.disabled"])
                                self.finish()
                                return
                            }
                            self.computeOnly = true
                            self.owner?.admitCompute()
                            self.event(["type":"compute.ready"])
                            self.receive()
                            return
                        }
                        guard hello["type"] as? String == "hello" else { throw DeskError.invalidMessage }
                        self.clientID = (hello["client"] as? String).flatMap(UUID.init(uuidString:))
                        let userInitiated = hello["takeOver"] as? Bool ?? true
                        guard self.owner?.admit(self,takeOver:userInitiated) == true else {
                            self.event(["type":"busy"])
                            self.finish()
                            return
                        }
                        self.input = DeskInput()
                        self.input?.notice = { [weak self] message in self?.event(["type":"notice","message":message]) }
                        self.strictStream = hello["version"] as? Int == 2
                        self.owner?.power.signalRemoteUser()
                        self.activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated, .idleSystemSleepDisabled], reason:"Paired remote desktop session")
                        self.event(["type":"welcome","name":Host.current().localizedName ?? "MacBook","actions":SystemActions.supported,"terminal":false])
                        self.checkRights(preferred:hello["monitor"] as? String)
                        self.updateTerminalAccess()
                        self.refreshApps()
                    }
                } catch { self.close(); return }
                self.receive()
            }
        }
    }
    private func refreshApps() {
        guard practice == nil, let input, CGPreflightScreenCaptureAccess() else { return }
        var apps = input.apps()
        // Phone builds preceding the picker can switch using their existing app dock.
        if !strictStream && monitors.count > 1 {
            let shortcuts: [[String:Any]] = monitors.enumerated().map { index, item in
                let symbol = NSImage(systemSymbolName:"\(index+1).square.fill",accessibilityDescription:nil)
                let png = symbol?.tiffRepresentation.flatMap { NSBitmapImageRep(data:$0) }?.representation(using:.png,properties:[:])
                return ["id":"display/"+item.id, "name":"Display \(index+1) · "+item.name, "icon":png?.base64EncodedString() ?? "", "active":false]
            }
            apps = shortcuts + apps
        }
        // A change in NSWorkspace enumeration order is not an app change.
        let signature = apps.map { app in
            [app["id"] as? String ?? "", app["name"] as? String ?? "", app["active"] as? Bool == true ? "1" : "0"].joined(separator:"/")
        }.sorted().joined(separator:",")
        if signature != lastApps { lastApps = signature; event(["type":"apps","apps":apps]) }
    }
    func refreshMonitors(preferred: String? = nil, force: Bool = false) {
        guard open, wire != nil, practice == nil, CGPreflightScreenCaptureAccess() else { return }
        let available = Monitor.connected()
        if !force, preferred == nil, monitors == available, capture != nil { return }
        let requested = preferred ?? target?.id
        let previous = target
        let changed = monitors != available
        monitors = available
        target = available.first { $0.id == requested } ?? available.first { $0.primary } ?? available.first
        if changed && displayCovered { cover.show(true) }
        guard let target else {
            if capture != nil { endStream(); event(["type":"notice","message":"Waiting for a connected display…"]) }
            return
        }
        let restart = force || previous != target || capture == nil
        if restart {
            endStream()
            input?.selectDisplay(target.number)
            streamToken = UUID().uuidString
            if !force { restarts = 0 }
        }
        event(["type":"monitors","items":monitors.map(\.descriptor),"selected":target.id,"stream":streamToken])
        if previous != nil && requested != target.id {
            event(["type":"notice","message":"Display disconnected. Showing " + target.name + "."])
        }
        if restart { startCapture() }
    }
    private func endStream() {
        input?.cancelInteraction()
        streamToken = ""
        readyForInput = false
        suspended = false
        needIDR = false
        acked = sequence
        if let old = capture { capture = nil; Task { await old.stop() } }
    }
    private func checkRights(preferred:String? = nil) {
        let video = CGPreflightScreenCaptureAccess(), control = AXIsProcessTrusted()
        desktopAuthorized = video && control
        let key = "\(video)-\(control)"
        if lastRights != key {
            lastRights = key
            event(["type":"rights","video":video,"control":control,"practice":practice != nil])
            if practice != nil { return }
            if !video || !control { input?.reset(); cover.show(false); displayCovered = false; readyForInput = false }
            if video && capture == nil { refreshMonitors(preferred:preferred) }
            if !video { endStream(); lastApps = ""; monitors = []; target = nil }
        }
    }
    func yieldToDevice() {
        event(["type":"handedOff"])
        finish()
    }

    private func finish() {
        guard !ending else { return }
        ending = true
        terminal.stop()
        timeout?.invalidate()
        cover.show(false)
        exchange.reset()
        practice?.stop()
        practice = nil
        endStream()
        input?.reset()
        input = nil
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { [weak self] in self?.close() }
    }
    private func performAction(_ obj:[String:Any]) {
        let canControl = strictStream && readyForInput && capture != nil && practice == nil
            && !suspended && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
        guard let name = SystemActions.allowed(obj,currentStream:streamToken,canControl:canControl) else {
            event(["type":"actionResult","action":obj["action"] as? String ?? "","ok":false,
                   "message":"This action needs a live desktop and permission to control the Mac."])
            return
        }
        input?.cancelInteraction()
        actions.run(name) { [weak self] ok, message in
            guard let self, self.open else { return }
            let stop = ok && (name == "lock" || name == "sleep")
            self.event(["type":"actionResult","action":name,"ok":ok,"message":message])
            if stop { self.finish() }
        }
    }
    private func handle(_ obj: [String:Any]) {
        guard !ending else { return }
        if computeOnly {
            guard owner?.computeEnabled == true, obj["type"] as? String == "compute.request",
                  let request = obj["request"] as? [String:Any] else { close(); return }
            compute.request(request) { [weak self] result in
                guard let self, self.open, self.owner?.computeEnabled == true else { return }
                self.event(["type":"compute.result", "result":result])
            }
            return
        }
        if let type = obj["type"] as? String, type.hasPrefix("terminal.") {
            if type == "terminal.open" || type == "terminal.input" || type == "terminal.visibility" {
                checkRights()
                updateTerminalAccess()
            }
            terminal.handle(obj, stream:streamToken, allowed:terminalAvailable,
                            ready:readyForInput && !suspended && capture != nil)
            return
        }
        if terminal.visible, !["ping", "bye", "ack"].contains(obj["type"] as? String ?? "") { return }
        if let type = obj["type"] as? String, type.hasPrefix("file.") {
            exchange.handle(obj)
            return
        }
        if !strictStream, obj["type"] as? String == "activate", let id = obj["id"] as? String, id.hasPrefix("display/") {
            refreshMonitors(preferred:String(id.dropFirst(8)))
            if let target { event(["type":"notice","message":target.name]) }
            return
        }
        switch obj["type"] as? String {
        case "system": performAction(obj)
        case "selectMonitor":
            guard let id = obj["id"] as? String, practice == nil else { return }
            refreshMonitors(preferred:id)
        case "wake":
            owner?.power.signalRemoteUser()
            capture?.requestKeyframe()
        case "practiceTest":
            guard let practice else { return }
            practice.handle(["type":"move","dx":24.0,"dy":0.0])
            practice.handle(["type":"text","text":"✓"])
            practice.handle(["type":"key","key":"backspace"])
            event(["type":"practiceOK"])
        case "practice":
            guard capture == nil && !CGPreflightScreenCaptureAccess() else { return }
            startCapture(practiceOnly:true)
        case "cover":
            guard practice == nil && readyForInput && AXIsProcessTrusted() else { return }
            displayCovered = obj["enabled"] as? Bool == true
            cover.show(displayCovered)
        case "displayed":
            guard practice != nil || !strictStream || obj["stream"] as? String == streamToken else { return }
            readyForInput = true
        case "ping": event(["type":"pong"])
        case "bye": close()
        case "keyframe": capture?.requestKeyframe()
        case "ack":
            if let n = obj["n"] as? Int, n > acked, n <= sequence {
                acked = n
                if !strictStream { readyForInput = true }
                if needIDR && sequence - acked < 5 && pending < 4 {
                    needIDR = false
                    capture?.requestKeyframe()
                }
            }
        case "audio": requestedAudio = obj["enabled"] as? Bool ?? false; capture?.setAudio(requestedAudio)
        case "clipboard":
            guard practice == nil, CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else { return }
            guard let value = NSPasteboard.general.string(forType:.string), value.utf8.count <= 65536 else {
                event(["type":"notice","message":"Copy up to 64 KB of text on the Mac first."]); return
            }
            event(["type":"clipboard","text":value])
        default:
            if let practice { practice.handle(obj) }
            else if readyForInput, !suspended, capture != nil,
                    !strictStream || obj["stream"] as? String == streamToken {
                input?.handle(obj)
            }
        }
    }
    private func startCapture(practiceOnly: Bool = false) {
        let token = streamToken
        let displayID = target?.number ?? CGMainDisplayID()
        lastVideo = Date()
        let stream = DeskCapture(video: { [weak self] data in
            DispatchQueue.main.async { if self?.streamToken == token { self?.video(data) } }
        }, audio: { [weak self] data in
            DispatchQueue.main.async {
                guard let self, self.streamToken == token, !self.terminal.visible, self.requestedAudio, self.pending < 7 else { return }
                self.packet(.audio, data)
            }
        }, failure: { [weak self] _ in
            DispatchQueue.main.async { self?.recoverStream(token) }
        })
        stream.onSuspended = { [weak self] isSuspended in
            DispatchQueue.main.async {
                guard let self, self.open, self.streamToken == token else { return }
                self.suspended = isSuspended
                if isSuspended {
                    self.input?.cancelInteraction()
                    self.owner?.power.signalRemoteUser()
                    self.event(["type":"notice","message":"Waking the display…"])
                } else { self.capture?.requestKeyframe() }
            }
        }
        capture = stream
        stream.pauseEncoding(terminal.visible)
        stream.setBitrate(bitrate)
        if practiceOnly {
            do {
                let board = PracticeDesk(stream:stream)
                try board.start()
                practice = board
                lastRights = ""
                checkRights()
            } catch { event(["type":"streamError","message":"Could not open the practice session."]) }
            return
        }
        stream.setAudio(requestedAudio)
        Task { [weak self] in
            do { try await stream.start(displayID:displayID) }
            catch {
                guard self?.capture === stream else { return }
                self?.recoverStream(token)
            }
        }
    }
    private func recoverStream(_ token:String) {
        guard open, token == streamToken, capture != nil else { return }
        guard practice == nil, restarts < 2 else {
            suspended = false
            event(["type":"streamError","message":"The Mac couldn’t share this display. Check that it’s awake and available."])
            return
        }
        restarts += 1
        owner?.power.signalRemoteUser()
        event(["type":"notice","message":"Restoring the display…"])
        refreshMonitors(force:true)
    }
    private func video(_ data:Data) {
        guard open, capture != nil, !terminal.visible, data.count > 4 else { return }
        if pending > 8 || sequence - acked >= 12 {
            needIDR = true
            return
        }
        if needIDR {
            needIDR = false
            capture?.requestKeyframe()
            return
        }
        lastVideo = Date()
        restarts = 0
        sequence += 1
        packet(.video,data)
    }
    private func packet(_ type:Channel, _ data:Data) {
        guard open, let wire else { return }
        do { write(try wire.seal(type,data)) } catch { close() }
    }
    private func event(_ value:[String:Any]) {
        guard open, let wire else { return }
        do { write(try wire.event(value)) } catch { close() }
    }
    private func write(_ data:Data) {
        guard open, pending < 32 else { close(); return }
        pending += 1
        let meta = NWProtocolWebSocket.Metadata(opcode:.binary)
        let context = NWConnection.ContentContext(identifier:"packet",metadata:[meta])
        connection.send(content:data, contentContext:context, isComplete:true, completion:.contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending -= 1
                if error != nil { self.close() }
            }
        })
    }
    func close() {
        guard open else { return }
        open = false
        compute.stop()
        terminal.stop()
        timeout?.invalidate()
        cover.show(false)
        exchange.reset()
        practice?.stop()
        practice = nil
        if let stream = capture { Task { await stream.stop() } }
        capture = nil
        input?.reset()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        connection.cancel()
        owner?.remove(self)
    }
}
