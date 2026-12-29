import Foundation

/// One process at a time per authenticated Compute-only connection. Dropping
/// the connection stops the RPC helper, never a worker's accepted job.
@MainActor
final class HostCompute {
    private var process: Process?
    private var timeout: Task<Void,Never>?

    func stop() {
        timeout?.cancel()
        timeout = nil
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process = nil
    }

    func request(_ fields: [String:Any], reply: @escaping ([String:Any]) -> Void) {
        guard process == nil, var input = ComputeRequest.encode(fields) else {
            reply(["ok":false, "error":"Invalid or overlapping Compute request."])
            return
        }
        input.append(10)
        let command = Process()
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PocketDesk/Compute")
        command.executableURL = root.appendingPathComponent("bin/pocketdesk")
        command.currentDirectoryURL = root
        command.arguments = ["mobile"]
        let stdin = Pipe(), stdout = Pipe()
        command.standardInput = stdin
        command.standardOutput = stdout
        command.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try command.run() } catch {
            reply(["ok":false,"error":"Install PocketDesk Compute on this Mac to manage jobs."])
            return
        }
        process = command
        timeout = Task { [weak self] in
            try? await Task.sleep(for:.seconds(21))
            guard !Task.isCancelled, let self, self.process === command else { return }
            self.stop()
            reply(["ok":false,"error":"Compute timed out. Check job status before sending again."])
        }
        let request = input
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let reader = stdout.fileHandleForReading
            var bytes = Data()
            do {
                try writer.write(contentsOf:request)
                try writer.close()
                while let chunk = try reader.read(upToCount:8192), !chunk.isEmpty {
                    bytes.append(chunk)
                    if bytes.count > ComputeRequest.maxResponse { throw DeskError.invalidMessage }
                }
                command.waitUntilExit()
            } catch {
                bytes = Data()
                try? writer.close()
            }
            try? reader.close()
            let result = (try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any]
            DispatchQueue.main.async {
                guard let self, self.process === command else { return }
                self.stop()
                if let result, result["ok"] is Bool {
                    reply(result)
                } else {
                    reply(["ok":false,"error":"Invalid Compute response. Check the worker on this Mac."])
                }
            }
        }
    }
}
