import SwiftUI

@main
struct PocketDesk: App {
    @StateObject private var link = DeskLink()
    @Environment(\.scenePhase) private var state
    @State private var resumeID: UUID?
    @State private var suspended = false
    @State private var started = false
    var body: some Scene {
        WindowGroup {
            DeskView(link: link).onAppear {
                guard !started else { return }
                started = true
                if UIDevice.current.userInterfaceIdiom == .pad && CommandLine.arguments.contains("--enable-mac-gestures") {
                    UserDefaults.standard.set(true, forKey: "macGestures")
                }
                link.prepare(autoConnect: CommandLine.arguments.contains("--connect"))
            }
        }
        .onChange(of: state) { _, value in
            if value == .background, !suspended {
                suspended = true
                resumeID = link.phase == "online" || link.phase == "connecting" ? link.library.selectedID : nil
                link.suspend()
            } else if value == .active, suspended {
                suspended = false
                link.prepare(resumeID: resumeID)
                resumeID = nil
            }
        }
    }
}

struct DeskMonitor: Identifiable, Decodable {
    let id: String, name: String
    let width: Int, height: Int
    let primary: Bool
}

struct DeskApp: Identifiable {
    let id: String
    let name: String
    let icon: UIImage?
    let active: Bool
}

@MainActor
final class DeskLink: ObservableObject {
    let video = DeskFrames()
    @Published var terminalEnabled = false
    @Published var terminalSupported = false
    @Published var showingTerminal = false
    @Published var terminal: RemoteTerminal?

    func openTerminal() {
        guard phase == "online", terminalEnabled, canControl, !practicing, !switching, !awaitingFrame else { return }
        if let terminal, terminal.ended == nil {
            showingTerminal = true
            terminal.setVisible(true)
            return
        }
        terminal?.dispose()
        let current = session
        let shell = RemoteTerminal { [weak self] event in
            guard let self, self.session == current, self.phase == "online" else { return }
            self.send(event)
        }
        terminal = shell
        showingTerminal = true
    }

    func leaveTerminal(close: Bool = false) {
        guard let terminal else { return }
        if close {
            terminal.dispose()
            self.terminal = nil
        } else {
            terminal.setVisible(false)
        }
        showingTerminal = false
        lastFrame = Date()
        if switching { switchBegan = lastFrame }
        send(["type":"keyframe"])
    }
    var frame: UIImage? {
        get { video.image }
        set { video.image = newValue }
    }
    var sessionID: UUID { session }
    @Published var systemActions = [String]()
    private var pendingEnd: String?
    @Published var phase = "idle"
    @Published var message = ""
    @Published private(set) var library = MacLibrary()
    @Published private(set) var replacementID: UUID?
    private var pendingPair: Pairing?
    var hostName: String { library.selected?.title ?? "Mac" }
    @Published var apps: [DeskApp] = []
    @Published var canControl = false
    var fps = 0
    @Published var monitors = [DeskMonitor]()
    @Published var monitorID = ""
    @Published var switching = false
    private var streamToken = ""
    private var targetID = ""
    private var awaitingFrame = true
    private var retry: Task<Void,Never>?
    private var attempt = 0
    // The pairing key authenticates the session. This random identifier only
    // distinguishes reconnecting clients and is never used as a credential.
    private let installation: String = {
        if let saved = UserDefaults.standard.string(forKey:"installation") { return saved }
        let value = UUID().uuidString
        UserDefaults.standard.set(value,forKey:"installation")
        return value
    }()
    private var switchBegan = Date()
    private var decodedStreams = 0
    private var connectedAt = Date()

    let exchange = PhoneExchange()
    @Published var needsPermission = false
    @Published var practicing = false
    @Published var desktopReady = false
    private var tryPractice = CommandLine.arguments.contains("--exercise")
    private var checkedInput = false
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void,Never>?
    private var watch: Task<Void,Never>?
    private var wire: Wire?
    private var playback: DeskPlayback?
    private var outgoing = [Data]()
    private var sending = false
    private var count = 0, frames = 0
    private var lastPacket = Date()
    private var lastFrame = Date()
    private var audio = false
    private var display = false
    private var session = UUID()
    private var permissionText = ""
    private var stats = ""
    private var sawPong = false
    private var verified = false

    func prepare(autoConnect: Bool = false, resumeID: UUID? = nil) {
        disconnect()
        do {
            library = try PhonePairing.load()
            if let pair = try PhonePairing.stagedPair() {
                try importPair(pair)
            } else if let resumeID, library.selectedID == resumeID {
                connect(to: resumeID, takeOver: false)
                return
            }
            if library.macs.isEmpty { phase = "unpaired" }
            else if autoConnect { connect() }
        } catch MacLibrary.Conflict.addressInUse {
            message = "Two saved Macs would use the same address. Give each Mac a separate relay route."
        } catch PhonePairing.Failure.locked {
            message = "Unlock this device, then tap Check pairing."
        } catch {
            message = "Couldn’t load the pairing. Check the device is unlocked and try pairing again."
        }
        record()
    }

    func suspend() {
        disconnect()
        library = MacLibrary()
        pendingPair = nil
        replacementID = nil
    }

    private func importPair(_ pair: Pairing, replacing: UUID? = nil) throws {
        var next = library
        do {
            try next.upsert(pair, replacing: replacing)
        } catch MacLibrary.Conflict.keyChanged(let id) {
            pendingPair = pair
            replacementID = id
            return
        }
        try PhonePairing.save(next)
        library = next
        try FileManager.default.removeItem(at: PhonePairing.bootstrap)
    }

    func resolveReplacement(accept: Bool) {
        guard let id = replacementID, let pending = pendingPair else { return }
        replacementID = nil
        pendingPair = nil
        do {
            guard let staged = try PhonePairing.stagedPair(),
                  pending.key == staged.key, pending.url == staged.url else {
                message = "The incoming pairing changed. Check pairing again."
                return
            }
            if accept {
                try importPair(staged, replacing: id)
                connect(to: id)
            } else {
                try FileManager.default.removeItem(at: PhonePairing.bootstrap)
                message = "Kept your saved Mac. Use a different relay address to add another Mac."
            }
        } catch { message = "Couldn’t finish pairing. Please try again." }
    }

    @discardableResult
    private func updateLibrary(_ change: (inout MacLibrary) -> Void) -> Bool {
        var next = library
        change(&next)
        do {
            try PhonePairing.save(next)
            library = next
            return true
        } catch {
            message = "Couldn’t save changes. Unlock this device and try again."
            return false
        }
    }

    func rename(_ id: UUID, to name: String) {
        guard phase != "online", phase != "connecting" else { return }
        _ = updateLibrary { $0.rename(id, to: name) }
    }

    func forget(_ id: UUID) {
        guard phase != "online", phase != "connecting" else { return }
        if updateLibrary({ $0.forget(id) }) {
            message = ""
            phase = library.macs.isEmpty ? "unpaired" : "idle"
            record()
        }
    }

    private var keyboardReady = false
    private var physicalKeyboard = false
    private var touchKeysHidden = false
    private var macGestures = false
    private var swappedKeys = false

    func keyboardLayout(attached: Bool, hidden: Bool, gestures: Bool, swapped: Bool) {
        physicalKeyboard = attached
        touchKeysHidden = hidden
        macGestures = gestures
        swappedKeys = swapped
        record()
    }

    func keyboardFocus(_ ready: Bool, session: UUID) {
        guard self.session == session, keyboardReady != ready else { return }
        keyboardReady = ready
        record()
    }

    private func record() {
        // No private desktop contents, names, events or tokens in diagnostics.
        let state = "phase=\(phase) authenticated=\(verified) screen=\(display) control=\(canControl) decoded=\(frame != nil) pong=\(sawPong) practice=\(practicing) practiceInput=\(checkedInput) monitors=\(monitors.count) decodedStreams=\(decodedStreams) switching=\(switching) hosts=\(library.macs.count) keyboardReady=\(keyboardReady) physicalKeyboard=\(physicalKeyboard) touchKeysHidden=\(touchKeysHidden) macGestures=\(macGestures) swappedKeys=\(swappedKeys)"
        if state != stats {
            stats = state
            try? state.write(to:URL.documentsDirectory.appendingPathComponent("status.txt"),atomically:true,encoding:.utf8)
        }
    }

    func connect(to requestedID: UUID? = nil, takeOver: Bool = true) {
        guard pendingEnd == nil, replacementID == nil,
              let id = requestedID ?? library.selectedID,
              library.macs.contains(where: { $0.id == id }) else { return }
        if library.selectedID != id {
            guard updateLibrary({ $0.selectedID = id }) else { return }
        }
        attempt = 0
        begin(takeOver: takeOver)
    }

    private func begin(takeOver: Bool = false) {
        disconnect()
        guard let target = library.selected else { return }
        let pair = target.pair
        let preferred = target.preferredDisplay ?? ""
        phase = "connecting"
        if attempt > 0 { message = "Reconnecting to your Mac…  \(attempt) of 5" }
        record()
        let id = session
        let clientID = installation
        let socket = URLSession.shared.webSocketTask(with:pair.url)
        self.socket = socket
        socket.maximumMessageSize = 8 * 1024 * 1024
        socket.resume()
        lastPacket = Date()
        lastFrame = Date()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(1))
                guard !Task.isCancelled, let self, id == self.session else { return }
                if Date().timeIntervalSince(self.lastPacket) > 12 {
                    self.fail("Mac unreachable. Make sure it’s awake and PocketDesk Host is running.")
                    return
                }
                if self.phase == "online" {
                    self.fps = self.frames
                    self.frames = 0
                    self.send(["type":"ping"])
                    if self.showingTerminal { continue }
                    if self.switching && Date().timeIntervalSince(self.switchBegan) > 9 {
                        self.fail("Display change timed out. Reconnecting…")
                        return
                    }
                    if !self.needsPermission && Date().timeIntervalSince(self.lastFrame) > 10 {
                        self.fail("Your Mac connected but didn’t send a picture. Check Screen Recording, then reopen PocketDesk Host.")
                        return
                    }
                    if (self.display || self.practicing) && Date().timeIntervalSince(self.lastFrame) > 4 {
                        self.send(["type":"wake"])
                        self.send(["type":"keyframe"])
                    }
                }
            }
        }
        receiveTask = Task { [weak self] in
            do {
                guard case let .data(challenge) = try await socket.receive(), challenge.count == 32 else { throw DeskError.invalidMessage }
                guard self?.session == id, !Task.isCancelled else { return }
                let client = Wire.challenge()
                let wire = try Wire(pair:pair,server:challenge,client:client,isHost:false)
                let hello = try wire.event(["type":"hello","version":2,"client":clientID,"takeOver":takeOver,
                        "monitor":preferred])
                try await socket.send(.data(client + hello))
                guard case let .data(response) = try await socket.receive() else { throw DeskError.invalidMessage }
                let welcome = try wire.readEvent(response)
                guard self?.session == id else { return }
                if welcome["type"] as? String == "busy" { self?.handedOff(); return }
                guard welcome["type"] as? String == "welcome" else { throw DeskError.invalidMessage }
                self?.systemActions = welcome["actions"] as? [String] ?? []
                self?.terminalSupported = welcome["terminal"] is Bool
                self?.terminalEnabled = welcome["terminal"] as? Bool == true
                self?.online(wire, name: welcome["name"] as? String ?? "MacBook")
                while !Task.isCancelled {
                    guard case let .data(bytes) = try await socket.receive() else { throw DeskError.invalidMessage }
                    guard self?.session == id else { return }
                    let (channel, data) = try wire.open(bytes)
                    try self?.process(channel,data)
                }
            } catch {
                guard self?.session == id else { return }
                self?.fail("Can’t reach the paired Mac. Check your connection and the PocketDesk menu on your Mac.")
            }
        }
    }

    private func online(_ wire:Wire, name:String) {
        self.wire = wire
        exchange.send = { [weak self] in self?.send($0) }
        if let macID = library.selectedID {
            updateLibrary { $0.authenticated(macID, name: name) }
        }
        lastPacket = Date()
        verified = true
        phase = "online"
        message = ""
        connectedAt = Date()
        lastFrame = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        resetPlayback()
        record()
        send(["type":"ping"])
    }

    func selectMonitor(_ id: String) {
        if showingTerminal { leaveTerminal() }
        guard phase == "online", !switching, id != monitorID, monitors.contains(where: { $0.id == id }) else { return }
        targetID = id
        switching = true
        switchBegan = Date()
        send(["type":"selectMonitor","id":id])
        record()
    }

    private func resetPlayback() {
        playback?.stop()
        awaitingFrame = true
        playback = DeskPlayback(image:{ [weak self] image in
            guard let self else { return }
            guard self.targetID.isEmpty, self.display || self.practicing else { return }
            let first = self.awaitingFrame
            self.frame = image
            self.frames += 1
            self.lastFrame = Date()
            if first {
                self.awaitingFrame = false
                self.switching = false
                self.decodedStreams += 1
                if !self.monitorID.isEmpty, !self.practicing, let mac = self.library.selected,
                   mac.preferredDisplay != self.monitorID {
                    self.updateLibrary { $0.rememberDisplay(self.monitorID, for: mac.id) }
                }
                self.send(["type":"displayed","stream":self.streamToken])
                if self.practicing, self.tryPractice {
                    self.tryPractice = false
                    self.send(["type":"practiceTest"])
                }
                self.record()
            }
        },needKeyframe:{ [weak self] in self?.send(["type":"keyframe"]) })
    }

    private func process(_ channel:Channel, _ bytes:Data) throws {
        lastPacket = Date()
        switch channel {
        case .video:
            count += 1
            if display || practicing { playback?.video(bytes) }
            if count == 1 || count % 2 == 0 { send(["type":"ack","n":count]) }
        case .audio:
            if audio { playback?.audio(bytes) }
        case .event:
            guard let obj = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { throw DeskError.invalidMessage }
            if let type = obj["type"] as? String, type.hasPrefix("file.") { exchange.handle(obj); return }
            if let type = obj["type"] as? String, type.hasPrefix("terminal.") {
                if type == "terminal.access" {
                    terminalEnabled = obj["enabled"] as? Bool == true
                    if !terminalEnabled, let terminal {
                        if showingTerminal { leaveTerminal(close: true) }
                        else { terminal.dispose(); self.terminal = nil }
                        show("Terminal access ended on the Mac.")
                    }
                } else { terminal?.receive(obj) }
                return
            }
            switch obj["type"] as? String {
            case "monitors":
                guard let selected = obj["selected"] as? String, let items = obj["items"] as? [[String:Any]],
                      let token = obj["stream"] as? String else { throw DeskError.invalidMessage }
                let list = try JSONDecoder().decode([DeskMonitor].self,from:JSONSerialization.data(withJSONObject:items))
                guard list.contains(where: { $0.id == selected }) else { throw DeskError.invalidMessage }
                monitors = list
                monitorID = selected
                targetID = ""
                if streamToken != token {
                    if !switching { switchBegan = Date() }
                    switching = frame != nil
                    streamToken = token
                    resetPlayback()
                } else { switching = false }
                record()
            case "handedOff": handedOff()
            case "actionResult":
                guard let name = obj["action"] as? String, let ok = obj["ok"] as? Bool else { break }
                let result = obj["message"] as? String ?? "Mac action unavailable."
                if name == pendingEnd {
                    pendingEnd = nil
                    if ok { disconnect(); message = result } else { show(result) }
                } else if !ok { show(result) }
            case "practiceOK": checkedInput = true; record()
            case "pong":
                if !sawPong { sawPong = true; record() }
            case "apps":
                apps = (obj["apps"] as? [[String:Any]] ?? []).compactMap {
                    guard let id = $0["id"] as? String, let name = $0["name"] as? String else { return nil }
                    let icon = Data(base64Encoded: $0["icon"] as? String ?? "").flatMap { UIImage(data:$0) }
                    return DeskApp(id:id,name:name,icon:icon,active:$0["active"] as? Bool ?? false)
                }
            case "rights":
                let wasBlocked = needsPermission
                display = obj["video"] as? Bool == true
                practicing = obj["practice"] as? Bool == true
                desktopReady = display
                needsPermission = !display && !practicing
                canControl = practicing || (display && obj["control"] as? Bool == true)
                if needsPermission {
                    playback?.stop()
                    playback = nil
                    targetID = ""; streamToken = ""; monitorID = ""
                    frame = nil; apps = []; monitors = []
                    switching = false; awaitingFrame = true
                    audio = false
                } else if wasBlocked {
                    lastFrame = Date()
                    resetPlayback()
                }
                if obj["control"] as? Bool == true, !awaitingFrame { send(["type":"displayed"]) }
                permissionText = display && !canControl ? "For control, allow PocketDesk Host in Mac Settings → Privacy & Security → Accessibility." : ""
                message = permissionText
                if needsPermission && tryPractice { send(["type":"practice"]) }
                record()
            case "notice": show(obj["message"] as? String ?? "")
            case "streamError": fail(obj["message"] as? String ?? "Stream unavailable.")
            case "clipboard":
                if let text = obj["text"] as? String {
                    UIPasteboard.general.setItems([["public.utf8-plain-text":text]],options:[.localOnly:true])
                    show("Copied from Mac")
                }
            default: break
            }
        }
    }
    private func show(_ text:String) {
        message = text
        let id = session
        Task { [weak self] in
            try? await Task.sleep(for:.seconds(3))
            if let self, id == self.session, self.message == text { self.message = self.permissionText }
        }
    }
    func send(_ original:[String:Any]) {
        var event = original
        let command = event["type"] as? String ?? ""
        if ["move","point","down","up","scroll","click","key","activate","text","fit","cover","system"].contains(command) {
            guard canControl && !switching && !awaitingFrame && !showingTerminal else { return }
        }
        if command == "system" {
            guard !practicing, !needsPermission, pendingEnd == nil, let action = event["action"] as? String,
                  phase == "online", wire != nil, socket != nil else { return }
            guard systemActions.contains(action) else {
                if action == "spaceLeft" || action == "spaceRight" { show("Update PocketDesk Host to switch desktops.") }
                return
            }
            if action == "lock" || action == "sleep" {
                pendingEnd = action
                let id = session
                Task { [weak self] in
                    try? await Task.sleep(for:.seconds(5))
                    guard let self, self.session == id && self.pendingEnd == action else { return }
                    self.disconnect()
                    self.message = "Disconnected. The Mac didn’t confirm the action."
                }
            }
        }
        if !streamToken.isEmpty { event["stream"] = streamToken }
        guard let wire, let socket, phase == "online" else { return }
        if event["type"] as? String == "audio" {
            audio = event["enabled"] as? Bool ?? false
            if !audio { playback?.stopAudio() }
        }
        if let text = event["text"] as? String, text.utf8.count > 65536 {
            show("Send up to 64 KB of text at once.")
            return
        }
        guard outgoing.count < 256, let bytes = try? wire.event(event) else { fail("Connection stalled. Reconnect to your Mac."); return }
        outgoing.append(bytes)
        guard !sending else { return }
        sending = true
        let id = session
        Task {
            do {
                while session == id && !outgoing.isEmpty {
                    let packet = outgoing.removeFirst()
                    try await socket.send(.data(packet))
                }
                if session == id { sending = false }
            } catch {
                if session == id { fail("Connection closed. Reconnect to your Mac.") }
            }
        }
    }
    func disconnect() {
        session = UUID()
        terminal?.dispose()
        terminal = nil
        terminalEnabled = false
        terminalSupported = false
        showingTerminal = false
        keyboardReady = false
        physicalKeyboard = false
        touchKeysHidden = false
        macGestures = false
        swappedKeys = false
        pendingEnd = nil
        systemActions = []
        retry?.cancel()
        retry = nil
        switchBegan = Date()
        switching = false
        awaitingFrame = true
        targetID = ""
        streamToken = ""
        monitors = []
        monitorID = ""
        watch?.cancel()
        receiveTask?.cancel()
        socket?.cancel(with:.normalClosure,reason:nil)
        socket = nil
        exchange.reset()
        needsPermission = false; practicing = false; desktopReady = false
        checkedInput = false
        playback?.stop()
        playback = nil
        wire = nil
        sending = false
        outgoing.removeAll()
        frame = nil
        fps = 0; frames = 0; count = 0
        audio = false; canControl = false; display = false
        sawPong = false; verified = false
        apps = []
        phase = "idle"
        permissionText = ""; message = ""
        UIApplication.shared.isIdleTimerDisabled = false
        record()
    }
    private func handedOff() {
        disconnect()
        message = "Another device is controlling this Mac. Select it again to take over."
    }

    private func fail(_ text:String) {
        // A sleep or lock can end the connection before the reply arrives.
        // Retrying here could wake the Mac the user just put to sleep.
        if pendingEnd != nil {
            disconnect()
            message = "Disconnected. The Mac didn’t confirm the action."
            return
        }
        if verified, !awaitingFrame, Date().timeIntervalSince(connectedAt) > 12 { attempt = 0 }
        disconnect()
        if attempt < 5 && UIApplication.shared.applicationState != .background {
            attempt += 1
            let seconds = min(8,1 << (attempt - 1))
            phase = "connecting"
            message = "Waiting for your Mac. Retrying in \(seconds)s…  \(attempt) of 5"
            let id = session
            retry = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
                guard let self, self.session == id else { return }
                self.retry = nil
                self.begin()
            }
        } else {
            message = text + " If the Mac is asleep, wake it and try again. Leave it plugged in with Stay reachable on power enabled."
            phase = "error"
        }
        record()
    }
}
