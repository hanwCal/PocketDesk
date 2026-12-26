import Foundation

// Uses only a random, disposable filename to exercise the exchange in both directions.
@main struct FileTest {
    enum Failure: Error { case wrongReply, wrongBytes }
    static func main() async throws {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
        let pair = try Pairing.read(Data(contentsOf:file))
        let socket = URLSession.shared.webSocketTask(with: pair.url)
        socket.maximumMessageSize = 8*1024*1024
        socket.resume()
        defer { socket.cancel(with:.normalClosure,reason:nil) }
        DispatchQueue.global().asyncAfter(deadline:.now()+20) { socket.cancel() }
        func receive() async throws -> Data {
            guard case let .data(data) = try await socket.receive() else { throw Failure.wrongReply }
            return data
        }
        let nonce = Wire.challenge()
        let wire = try Wire(pair:pair,server:try await receive(),client:nonce,isHost:false)
        try await socket.send(.data(nonce + wire.event(["type":"hello","version":2])))
        var frames = 0
        func call(_ event:[String:Any]) async throws -> [String:Any] {
            try await socket.send(.data(wire.event(event)))
            while true {
                let (kind, bytes) = try wire.open(try await receive())
                if kind == .video {
                    frames += 1
                    try await socket.send(.data(wire.event(["type":"ack","n":frames])))
                }
                guard kind == .event,let obj = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                      let type = obj["type"] as? String, type.hasPrefix("file.") else { continue }
                return obj
            }
        }
        let block = 36*1024
        let payload = Data((0..<(block*2+333)).map { UInt8($0%251) })
        let token = UUID().uuidString
        let name = "PocketDesk-probe-\(token).bin"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PocketDesk Transfers").appendingPathComponent(name)
        let upload: [String: Any] = ["type":"file.put","id":token,"name":name,"size":payload.count]
        guard !FileManager.default.fileExists(atPath:url.path) else { throw Failure.wrongReply }
        defer {
            if (try? Data(contentsOf:url)) == payload { try? FileManager.default.removeItem(at:url) }
        }
        var result = try await call(upload)
        for offset in stride(from:0,to:payload.count,by:block) {
            guard result["type"] as? String == "file.ack", result["offset"] as? Int == offset else { throw Failure.wrongReply }
            let data = payload[offset..<min(payload.count,offset+block)]
            result = try await call(["type":"file.chunk","id":token,"offset":offset,"data":data.base64EncodedString()])
        }
        guard result["type"] as? String == "file.done", try Data(contentsOf:url) == payload else { throw Failure.wrongBytes }
        guard try await call(upload)["type"] as? String == "file.error" else { throw Failure.wrongReply }
        var restored = Data()
        result = try await call(["type":"file.get","id":token,"name":name])
        while restored.count < payload.count {
            guard result["offset"] as? Int == restored.count, let raw = result["data"] as? String, let data = Data(base64Encoded:raw),
                  !data.isEmpty else { throw Failure.wrongReply }
            restored.append(data)
            if restored.count < payload.count {
                result = try await call(["type":"file.ack","id":token,"offset":restored.count])
            }
        }
        guard restored == payload else { throw Failure.wrongBytes }
        try await socket.send(.data(wire.event(["type":"bye"])))
        print("PASS round trip with three chunks over the public endpoint and duplicate filename protection")
    }
}
