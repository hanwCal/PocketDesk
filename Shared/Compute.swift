import Foundation

/// The mobile bridge speaks a small, fixed vocabulary. All instructions are
/// JSON on stdin. A device cannot choose an executable, working tree or flag.
enum ComputeRequest {
    static let maxText = 8000
    static let maxResponse = 192 * 1024

    static func encode(_ fields: [String:Any]) -> Data? {
        guard let request = fields as? [String:String], let op = request["op"] else { return nil }
        func text(_ key: String) -> Bool {
            guard let value = request[key], value.utf8.count <= maxText, !value.contains("\0") else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        func identifier(_ key: String) -> Bool {
            guard let value = request[key], (1...64).contains(value.utf8.count),
                  value.first?.isLetter == true || value.first?.isNumber == true else { return false }
            return value.utf8.allSatisfy { c in
                (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 45 || c == 95 || (key != "id" && c == 46)
            }
        }
        switch op {
        case "overview": guard request.count == 1 else { return nil }
        case "detail", "cancel", "message":
            guard identifier("machine"), identifier("id") else { return nil }
            if op == "message" {
                guard request.count == 5, text("message"), UUID(uuidString:request["request_id"] ?? "") != nil else { return nil }
            } else if request.count != 3 { return nil }
        case "dispatch":
            guard request.count == 7, identifier("machine"), identifier("project"),
                  ["claude","codex"].contains(request["agent"]),
                  ["worker","lead"].contains(request["role"]),
                  UUID(uuidString:request["request_id"] ?? "") != nil, text("task") else { return nil }
        default: return nil
        }
        return try? JSONEncoder().encode(request)
    }
}

struct ComputeMachine: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let online: Bool
    let cpu, memory: Double?
    let running, slots, queued, cores, gb: Int?
    let paused: Bool?
    let agents, projects: [String]?
    let error: String?
}

struct ComputeJob: Decodable, Identifiable, Hashable {
    let machine, id, status, title, role, agent, project: String
    let updated: Double
    let parent: String?
    var key: String { machine + "/" + id }
    var target: [String:String] { ["machine":machine, "id":id] }
}

struct ComputeReply: Decodable {
    let ok: Bool
    let error: String?
    let machines: [ComputeMachine]?
    let jobs: [ComputeJob]?
    let job: ComputeJob?
    let task, log, diff, branch, pr: String?
}

struct ComputeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Kept separate from the desktop socket so polling never takes over a live
/// viewer, wakes a display or claims control on an older version of the host.
@MainActor
final class ComputeConnection {
    private let pair: Pairing
    private var socket: URLSessionWebSocketTask?
    private var wire: Wire?
    private var pending = false

    init(pair: Pairing) { self.pair = pair }
    func close() {
        socket?.cancel(with:.normalClosure, reason:nil)
        socket = nil
        wire = nil
        pending = false
    }

    func call(_ fields: [String:String]) async throws -> ComputeReply {
        guard ComputeRequest.encode(fields) != nil else {
            throw ComputeError("Check the job and keep instructions under 8 KB.")
        }
        if pending { close() }
        let channel = socket ?? URLSession.shared.webSocketTask(with:pair.url)
        if socket == nil {
            socket = channel
            channel.maximumMessageSize = 256 * 1024
            channel.resume()
        }
        pending = true
        let timer = Task {
            try await Task.sleep(for:.seconds(30))
            channel.cancel(with:.goingAway, reason:nil)
        }
        defer {
            timer.cancel()
            if socket === channel { pending = false }
        }
        func read() async throws -> Data {
            guard case .data(let data) = try await channel.receive(), socket === channel else {
                throw DeskError.disconnected
            }
            try Task.checkCancellation()
            return data
        }
        do {
            if wire == nil {
                let client = Wire.challenge()
                let session = try Wire(pair:pair, server:try await read(), client:client, isHost:false)
                let hello = try session.event(["type":"compute.hello", "version":1])
                try await channel.send(.data(client + hello))
                let result = try session.readEvent(try await read())
                guard result["type"] as? String == "compute.ready" else {
                    throw ComputeError("Enable Allow Compute in PocketDesk Host on this Mac.")
                }
                wire = session
            }
            guard let wire else { throw DeskError.disconnected }
            try Task.checkCancellation()
            try await channel.send(.data(wire.event(["type":"compute.request","request":fields])))
            let response = try wire.readEvent(try await read())
            guard response["type"] as? String == "compute.result", let body = response["result"] as? [String:Any] else {
                throw DeskError.invalidMessage
            }
            let reply = try JSONDecoder().decode(ComputeReply.self, from: JSONSerialization.data(withJSONObject:body))
            guard reply.ok else { throw ComputeError(reply.error ?? "Compute could not complete this request.") }
            return reply
        } catch {
            guard socket === channel else { throw CancellationError() }
            close()
            if error is CancellationError || error is ComputeError { throw error }
            throw ComputeError("Lost contact with Compute. Check that the Mac is awake and running PocketDesk Host 9 or later.")
        }
    }
}
