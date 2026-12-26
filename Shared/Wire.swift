import Foundation
import CryptoKit

struct Pairing: Codable {
    let url: URL
    let key: Data
    static func read(_ data: Data) throws -> Pairing {
        let config = try JSONDecoder().decode(Pairing.self, from: data)
        guard config.url.scheme == "wss", config.url.host != nil,
              config.key.count == 32 else { throw DeskError.badPairing }
        return config
    }
}
enum DeskError: Error { case badPairing, invalidMessage, disconnected }

enum Channel: UInt8 { case event = 1, video = 2, audio = 3 }

/// The proxy terminates TLS. It only sees nonces and encrypted frames.
/// A fresh challenge from each end binds both directions to this connection.
/// Sequence numbers are implicit because WebSockets deliver in order.
final class Wire {
    private let writeKey: SymmetricKey
    private let readKey: SymmetricKey
    private var nextOut: UInt64 = 0
    private var nextIn: UInt64 = 0
    static func challenge() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
    init(pair: Pairing, server: Data, client: Data, isHost: Bool) throws {
        guard server.count == 32 && client.count == 32 else { throw DeskError.invalidMessage }
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: pair.key), salt: server + client,
                                  info: Data(("PocketDesk/v1/" + label).utf8), outputByteCount: 32)
        }
        writeKey = derive(isHost ? "fromHost" : "fromPhone")
        readKey = derive(isHost ? "fromPhone" : "fromHost")
    }
    func seal(_ channel: Channel, _ body: Data) throws -> Data {
        var n = nextOut.bigEndian
        let aad = withUnsafeBytes(of: &n) { Data($0) }
        let data = try ChaChaPoly.seal(Data([channel.rawValue]) + body, using: writeKey, authenticating: aad)
        nextOut += 1
        return data.combined
    }
    func open(_ data: Data) throws -> (Channel,Data) {
        var n = nextIn.bigEndian
        let aad = withUnsafeBytes(of: &n) { Data($0) }
        let bytes = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined:data), using:readKey, authenticating:aad)
        guard let b = bytes.first, let c = Channel(rawValue: b) else { throw DeskError.invalidMessage }
        nextIn += 1
        return (c, Data(bytes.dropFirst()))
    }
    func event(_ dictionary: [String:Any]) throws -> Data {
        try seal(.event, JSONSerialization.data(withJSONObject: dictionary))
    }
    func readEvent(_ packet: Data) throws -> [String:Any] {
        let (kind, payload) = try open(packet)
        guard kind == .event, let obj = try JSONSerialization.jsonObject(with:payload) as? [String:Any],
              obj["type"] is String else { throw DeskError.invalidMessage }
        return obj
    }
}
