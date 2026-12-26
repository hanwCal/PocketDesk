import SwiftUI
import UniformTypeIdentifiers

private let fileLimit = 20_000_000
private let block = 36 * 1024

fileprivate struct TransferItem: Identifiable {
    let name: String, size: Int
    var id: String { name }
}

fileprivate struct Download: FileDocument {
    let data: Data
    static var readableContentTypes: [UTType] { [.data] }
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
final class PhoneExchange: ObservableObject {
    var send: (([String:Any])->Void)?
    @Published fileprivate var files = [TransferItem]()
    @Published fileprivate var message = ""
    @Published fileprivate var current: TransferItem?
    @Published fileprivate var progress = 0.0
    @Published fileprivate var exporting = false
    @Published fileprivate var reading = false
    fileprivate var document: Download?
    fileprivate var exportName = ""
    private var token = ""
    private var upload = false
    private var buffer = Data()
    private var offset = 0
    private var timeout: Task<Void,Never>?

    func reset() {
        clear()
        files = []
        message = ""
        exporting = false
        document = nil
        exportName = ""
    }

    private func clear() {
        timeout?.cancel()
        current = nil
        token = ""
        offset = 0
        progress = 0
        reading = false
        buffer = Data()
    }

    fileprivate func cancel() {
        if !token.isEmpty { send?(["type":"file.cancel","id":token]) }
        reset()
    }

    private func sendNext(_ value: [String:Any]) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(20)) } catch { return }
            self?.cancel()
            self?.message = "Transfer timed out. Refresh and try again."
        }
        send?(value)
    }

    fileprivate func refresh() {
        message = ""
        sendNext(["type":"file.list"])
    }

    fileprivate func receive(_ item: TransferItem) {
        clear()
        token = UUID().uuidString
        current = item
        upload = false
        message = "Receiving from Mac"
        sendNext(["type":"file.get","id":token,"name":item.name])
    }

    fileprivate func choose(_ result: Result<URL,Error>) {
        guard case let .success(url) = result else { return }
        clear()
        let request = UUID().uuidString
        token = request
        message = "Reading file…"
        reading = true
        Task {
            let bytes = await Task.detached(priority:.userInitiated) { () -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var answer: Data?
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { local in
                    guard let info = try? local.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
                          info.isRegularFile == true, let size = info.fileSize, size <= fileLimit,
                          let file = try? FileHandle(forReadingFrom:local) else { return }
                    defer { try? file.close() }
                    let data = (try? file.read(upToCount:fileLimit+1)) ?? Data()
                    if data.count == size { answer = data }
                }
                return answer
            }.value
            guard request == token else { return }
            reading = false
            guard let bytes else { clear(); message = "Choose a readable file up to 20 MB."; return }
            buffer = bytes
            upload = true
            let name = url.lastPathComponent
            current = TransferItem(name:name, size:bytes.count)
            message = "Sending to Mac"
            sendNext(["type":"file.put","id":request,"name":name,"size":bytes.count])
        }
    }

    func handle(_ event: [String:Any]) {
        guard let type = event["type"] as? String else { return }
        if type == "file.list", current == nil {
            timeout?.cancel()
            files = (event["files"] as? [[String:Any]] ?? []).compactMap {
                guard let name = $0["name"] as? String, !name.isEmpty, !name.hasPrefix("."),
                      name.utf8.count <= 255, !name.contains("/"), !name.contains("\\"), !name.contains(":"),
                      let size = $0["size"] as? Int, (0...fileLimit).contains(size) else { return nil }
                return TransferItem(name:name,size:size)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return
        }
        guard event["id"] as? String == token else { return }
        if type == "file.error" {
            clear()
            message = event["message"] as? String ?? "Transfer failed."
            return
        }
        guard let item = current else { return }
        if type == "file.done", upload, offset == item.size {
            clear()
            refresh()
            message = "Saved \(item.name) to PocketDesk Transfers on your Mac."
            return
        }
        guard event["offset"] as? Int == offset else { invalid(); return }
        if type == "file.ack", upload, offset < item.size {
            progress = Double(offset)/Double(item.size)
            let start = offset
            offset = min(start+block,item.size)
            sendNext(["type":"file.chunk","id":token,"offset":start,"data":buffer[start..<offset].base64EncodedString()])
        } else if type == "file.chunk", !upload, event["size"] as? Int == item.size,
                  let text = event["data"] as? String, text.utf8.count <= 48 * 1024,
                  let data = Data(base64Encoded:text), data.count == min(block,item.size-offset) {
            buffer.append(data)
            offset += data.count
            if offset == item.size {
                document = Download(data:buffer)
                exportName = item.name
                clear()
                message = ""
                exporting = true
            } else {
                progress = Double(offset) / Double(item.size)
                sendNext(["type":"file.ack","id":token,"offset":offset])
            }
        } else { invalid() }
    }

    private func invalid() {
        cancel()
        message = "File changed or transfer interrupted. Refresh and retry."
    }
}

struct ExchangeView: View {
    @ObservedObject var exchange: PhoneExchange
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let current = exchange.current {
                        VStack(alignment:.leading,spacing:10) {
                            Text(current.name).font(.headline).lineLimit(2)
                            ProgressView(value:exchange.progress)
                            HStack {
                                Text(exchange.message).font(.subheadline).foregroundStyle(.secondary)
                                Spacer()
                                Button("Cancel",role:.destructive) { exchange.cancel(); exchange.refresh() }
                            }
                        }
                    } else if exchange.reading {
                        ProgressView("Reading file…")
                    } else {
                        Button { importing = true } label: {
                            Label("Send a file to Mac",systemImage:"square.and.arrow.up")
                        }
                        if !exchange.message.isEmpty { Text(exchange.message).font(.subheadline) }
                    }
                } footer: {
                    Text("Files go to PocketDesk Transfers in your Mac’s home folder. Existing files stay untouched.")
                }
                Section {
                    if exchange.files.isEmpty {
                        Text("Place a file in PocketDesk Transfers on your Mac, then refresh.").foregroundStyle(.secondary)
                    }
                    ForEach(exchange.files) { file in
                        Button { exchange.receive(file) } label: {
                            HStack {
                                Image(systemName:"doc")
                                VStack(alignment:.leading,spacing:3) {
                                    Text(file.name).foregroundStyle(.primary).lineLimit(2)
                                    Text(ByteCountFormatter.string(fromByteCount:Int64(file.size),countStyle:.file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName:"arrow.down.circle")
                            }
                        }
                    }
                } header: { Text("Save from Mac") }
                  footer: { Text("Up to 20 MB per file. Shows up to 128 files. Folders and links are excluded.") }
                  .disabled(exchange.current != nil || exchange.reading)
            }
            .navigationTitle("Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement:.primaryAction) {
                    Button("Refresh",systemImage:"arrow.clockwise") { exchange.refresh() }
                        .disabled(exchange.current != nil || exchange.reading)
                }
            }
        }
        .tint(Color(red:0.48,green:0.89,blue:0.86))
        .preferredColorScheme(.dark)
        .onAppear {
            if exchange.current == nil && !exchange.reading && !exchange.exporting { exchange.refresh() }
        }
        .onDisappear {
            if !importing && !exchange.exporting { exchange.cancel() }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data],onCompletion:exchange.choose)
        .fileExporter(isPresented:$exchange.exporting,document:exchange.document,
                      contentTypes:[UTType(filenameExtension:(exchange.exportName as NSString).pathExtension) ?? .data],
                      defaultFilename:exchange.exportName) { result in
            exchange.document = nil
            switch result {
            case .success: exchange.message = "Saved to Files."
            case .failure: exchange.message = "Couldn’t save the file."
            }
        } onCancellation: { exchange.document = nil }
    }
}
