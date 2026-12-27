import Foundation

/// These are ordinary encrypted session events. A new, unpredictable ID per
/// shell keeps delayed input, resize and acknowledgement events isolated.
enum TerminalProtocol {
    static let maxBytes = 32 * 1024
    static let window = 8

    static func validSize(_ columns: Int, _ rows: Int) -> Bool {
        (2...512).contains(columns) && (2...256).contains(rows)
    }

    static func payload(_ event: [String: Any]) -> Data? {
        guard let encoded = event["data"] as? String, encoded.utf8.count <= (maxBytes + 2) / 3 * 4,
              let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }

    static func canOpen(_ event: [String: Any], stream: String, allowed: Bool) -> Bool {
        guard allowed, !stream.isEmpty, event["stream"] as? String == stream,
              let id = event["id"] as? String, UUID(uuidString: id) != nil,
              let cols = event["cols"] as? Int, let rows = event["rows"] as? Int else { return false }
        return validSize(cols, rows)
    }
}
