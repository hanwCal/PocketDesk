import Foundation

/// One record per paired Mac. The local ID survives renames and relay changes.
/// Nothing here is sent to a relay or used to discover other computers.
struct PairedMac: Codable, Identifiable {
    let id: UUID
    var pair: Pairing
    var name: String
    var nickname: String?
    var preferredDisplay: String?
    var lastConnected: Date?

    var title: String { nickname ?? name }
    var address: String {
        let port = pair.url.port.map { ":\($0)" } ?? ""
        let path = pair.url.path
        return (pair.url.host ?? "Mac") + port + (path == "/pocketdesk/v1" ? "" : path)
    }
}

struct MacLibrary: Codable {
    enum Conflict: Error {
        case keyChanged(UUID)
        case addressInUse
    }

    private(set) var macs = [PairedMac]()
    var selectedID: UUID?
    var selected: PairedMac? { macs.first { $0.id == selectedID } }

    /// The first release stored a single Pairing in the same Keychain item.
    static func decode(_ data: Data, legacyName: String?, legacyDisplay: String?) throws -> MacLibrary {
        if let library = try? JSONDecoder().decode(Self.self, from: data) {
            guard library.macs.allSatisfy({ valid($0.pair) }),
                  Set(library.macs.map(\.id)).count == library.macs.count,
                  library.macs.isEmpty ? library.selectedID == nil : library.selected != nil else {
                throw DeskError.badPairing
            }
            return library
        }
        var library = Self()
        let id = try library.upsert(Pairing.read(data))
        if let name = legacyName, !name.isEmpty { library.macs[0].name = String(name.prefix(80)) }
        if let display = legacyDisplay { library.rememberDisplay(display, for: id) }
        return library
    }

    private static func valid(_ pair: Pairing) -> Bool {
        let url = pair.url
        return pair.key.count == 32 && url.scheme == "wss" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil && url.fragment == nil
    }

    private static func sameEndpoint(_ a: URL, _ b: URL) -> Bool {
        a.host?.lowercased() == b.host?.lowercased() && (a.port ?? 443) == (b.port ?? 443)
            && a.path(percentEncoded: true) == b.path(percentEncoded: true) && a.query == b.query
    }

    /// Re-pairing the same key is idempotent. An address change follows the key.
    /// A different key at an existing address needs a specific user decision.
    @discardableResult
    mutating func upsert(_ pair: Pairing, replacing: UUID? = nil) throws -> UUID {
        guard Self.valid(pair) else { throw DeskError.badPairing }
        let byAddress = macs.firstIndex { Self.sameEndpoint($0.pair.url, pair.url) }
        if let index = macs.firstIndex(where: { $0.pair.key == pair.key }) {
            if let other = byAddress, other != index { throw Conflict.addressInUse }
            macs[index].pair = pair
            selectedID = macs[index].id
            return macs[index].id
        }
        if let index = byAddress {
            let current = macs[index]
            guard replacing == current.id else { throw Conflict.keyChanged(current.id) }
            macs[index].pair = pair
            selectedID = current.id
            return current.id
        }
        let id = UUID()
        let fallback = pair.url.lastPathComponent
        let name = fallback.isEmpty || fallback == "v1" || fallback == "/" ? "Mac" : String(fallback.prefix(80))
        macs.append(PairedMac(id: id, pair: pair, name: name))
        selectedID = id
        return id
    }

    mutating func authenticated(_ id: UUID, name: String) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { macs[index].name = String(clean.prefix(80)) }
        macs[index].lastConnected = Date()
    }

    mutating func rememberDisplay(_ display: String, for id: UUID) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        macs[index].preferredDisplay = display
    }

    mutating func rename(_ id: UUID, to name: String) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        macs[index].nickname = clean.isEmpty ? nil : String(clean.prefix(60))
    }

    mutating func forget(_ id: UUID) {
        macs.removeAll { $0.id == id }
        if selectedID == id { selectedID = macs.first?.id }
    }
}
