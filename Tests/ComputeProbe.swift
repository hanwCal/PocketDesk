import Foundation

/// Compile with Shared/*.swift. The default probe sends one read-only overview
/// request via the paired relay and never opens or takes over a desktop session.
@main @MainActor
struct ComputeProbe {
    static func main() async {
        let overview = ["op":"overview"]
        precondition(ComputeRequest.encode(overview) != nil)
        var dispatch = ["op":"dispatch","machine":"auto","project":"sample","agent":"claude",
                        "role":"worker","task":"Audit the tests","request_id":UUID().uuidString]
        precondition(ComputeRequest.encode(dispatch) != nil)
        dispatch["role"] = "lead"
        precondition(ComputeRequest.encode(dispatch) != nil)
        dispatch["task"] = String(repeating:"x", count:8193)
        precondition(ComputeRequest.encode(dispatch) == nil)
        precondition(ComputeRequest.encode(["op":"run","command":"pwd"]) == nil)
        precondition(ComputeRequest.encode(["op":"overview","extra":"x"]) == nil)
        precondition(ComputeRequest.encode(["op":"cancel","machine":"worker","id":"../path"]) == nil)
        precondition(ComputeRequest.encode(["op":"detail","machine":"worker","id":"job-123"]) != nil)
        precondition(ComputeRequest.encode(["op":"message","machine":"worker","id":"job-123","message":"Recheck","request_id":UUID().uuidString]) != nil)
        if CommandLine.arguments.contains("--offline") {
            print("PASS Compute request validation")
            return
        }
        let disabled = CommandLine.arguments.contains("--disabled")
        do {
            let file = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/PocketDesk/pair.json")
            var pair = try Pairing.read(Data(contentsOf:file))
            if CommandLine.arguments.contains("--second-route") {
                // Temporary loopback test against a second route to this same test host.
                pair = Pairing(url:pair.url.appendingPathComponent("studio"), key:pair.key)
            }
            let peer = ComputeConnection(pair:pair)
            defer { peer.close() }
            let result = try await peer.call(overview)
            guard !disabled, let machines = result.machines, let jobs = result.jobs else {
                print("FAIL unexpected overview")
                exit(1)
            }
            print("PASS encrypted Compute overview, \(machines.filter(\.online).count)/\(machines.count) machines online, \(jobs.count) jobs")
        } catch let error as ComputeError {
            if disabled, error.localizedDescription.hasPrefix("Enable Allow Compute") {
                print("PASS Compute is disabled")
                return
            }
            print("FAIL", error.localizedDescription)
            exit(1)
        } catch {
            print("FAIL check this Mac’s PocketDesk pairing and connection")
            exit(1)
        }
    }
}
