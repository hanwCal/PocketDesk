import Foundation
import Darwin

/// One file per authenticated session at a time. All filesystem operations
/// below the dedicated directory stay relative to its open descriptor.
@MainActor
final class HostExchange {
    private let reply: ([String:Any])->Void
    private let limit = 20_000_000
    private let chunk = 36 * 1024
    private var dir: Int32 = -1
    private var stream: FileHandle?
    private var id = "", name = "", partial = ""
    private var offset = 0, size = 0

    init(reply: @escaping ([String:Any])->Void) { self.reply = reply }

    func reset() {
        try? stream?.close()
        stream = nil
        if dir >= 0 {
            if !partial.isEmpty { unlinkat(dir, partial, 0) }
            close(dir)
        }
        dir = -1
        id = ""; partial = ""; name = ""
        offset = 0; size = 0
    }

    private func fail(_ message: String) {
        let token = id
        reset()
        reply(["type":"file.error", "id":token, "message":message])
    }

    private func openDirectory() -> Bool {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PocketDesk Transfers").path
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { return false }
        dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        return dir >= 0 && fstat(dir, &info) == 0 && info.st_uid == getuid() && info.st_mode & 0o022 == 0
    }

    private func safe(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && !value.hasPrefix(".") &&
        value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn:"/:\\"))) == nil
    }

    private func eligible(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 &&
        info.st_uid == getuid() && (0...Int64(limit)).contains(info.st_size)
    }

    private func list() {
        guard let iterator = fdopendir(dir) else { fail("Can’t read PocketDesk Transfers."); return }
        dir = -1 // closedir owns the descriptor now
        defer { closedir(iterator) }
        var files = [[String:Any]]()
        while let entry = readdir(iterator), files.count < 128 {
            let filename = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            var info = stat()
            if safe(filename), fstatat(dirfd(iterator),filename,&info,AT_SYMLINK_NOFOLLOW) == 0, eligible(info) {
                files.append(["name":filename,"size":Int(info.st_size)])
            }
        }
        reply(["type":"file.list","files":files])
    }

    func handle(_ event: [String:Any]) {
        guard let type = event["type"] as? String else { return }
        let token = event["id"] as? String ?? ""
        if type == "file.list" || type == "file.get" || type == "file.put" {
            reset()
            if type != "file.list" {
                guard UUID(uuidString:token) != nil else { fail("Invalid transfer ID."); return }
                id = token
            }
            guard openDirectory() else { fail("Check folder permissions for PocketDesk Transfers."); return }
            if type == "file.list" { list(); return }
            guard let filename = event["name"] as? String, safe(filename) else { fail("Choose a simple, visible filename."); return }
            name = filename
            if type == "file.get" {
                let fd = openat(dir,name,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { fail("File unavailable. Refresh and try again."); return }
                stream = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
                var info = stat()
                guard fstat(fd,&info) == 0, eligible(info) else { fail("Choose a regular file up to 20 MB."); return }
                size = Int(info.st_size)
                sendChunk()
            } else {
                guard let total = event["size"] as? Int, (0...limit).contains(total) else { fail("Choose a file up to 20 MB."); return }
                size = total
                var info = stat()
                guard fstatat(dir,name,&info,AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT else {
                    fail("This filename already exists. Rename your file first."); return
                }
                let temp = ".pocketdesk-\(UUID().uuidString).part"
                let fd = openat(dir,temp,O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW,0o600)
                guard fd >= 0 else { fail("Can’t save files to PocketDesk Transfers."); return }
                partial = temp
                stream = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                acknowledge()
            }
            return
        }
        guard !id.isEmpty, id == token, let stream else { return }
        if type == "file.cancel" { reset(); return }
        guard event["offset"] as? Int == offset else { fail("Transfer interrupted."); return }
        if type == "file.ack", partial.isEmpty {
            sendChunk()
        } else if type == "file.chunk", !partial.isEmpty,
                  let text = event["data"] as? String, text.utf8.count <= 48 * 1024,
                  let bytes = Data(base64Encoded:text), !bytes.isEmpty, bytes.count <= min(size-offset,chunk) {
            do { try stream.write(contentsOf: bytes) }
            catch { fail("Couldn’t write the file."); return }
            offset += bytes.count
            acknowledge()
        } else { fail("Invalid file data.") }
    }

    private func acknowledge() {
        if offset == size {
            do { try stream?.close() }
            catch { fail("Couldn’t finish saving."); return }
            stream = nil
            guard renameatx_np(dir,partial,dir,name,UInt32(RENAME_EXCL)) == 0 else {
                fail("Couldn’t save the file. Check for a duplicate filename."); return
            }
            partial = ""
            let done = ["type":"file.done","id":id,"name":name]
            reset()
            reply(done)
        } else {
            reply(["type":"file.ack","id":id,"offset":offset])
        }
    }

    private func sendChunk() {
        let n = min(chunk,size-offset)
        do {
            let bytes = n == 0 ? Data() : try stream?.read(upToCount:n)
            guard let bytes, bytes.count == n else { fail("File changed during download."); return }
            let response: [String:Any] = ["type":"file.chunk","id":id,"size":size,
                                         "offset":offset,"data":bytes.base64EncodedString()]
            offset += n
            if offset == size { reset() }
            reply(response)
        } catch { fail("Couldn’t read the file.") }
    }
}
