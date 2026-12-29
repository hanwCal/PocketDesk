import SwiftUI

private let computeTint = Color(red:0.48, green:0.89, blue:0.86)

private extension ComputeJob {
    var active: Bool { ["running", "queued", "waiting"].contains(status) }
    var tone: Color {
        switch status {
        case "running": return computeTint
        case "completed": return .green
        case "waiting", "interrupted": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }
    var state: some View {
        HStack(spacing:5) {
            Circle().fill(tone).frame(width:7, height:7)
            Text(status.capitalized).font(.caption.weight(.semibold)).foregroundStyle(tone)
        }
    }
    var byline: String { [machine, project, agent.capitalized, role.capitalized].joined(separator:" · ") }
}

@MainActor
private final class ComputeStore: ObservableObject {
    private let session: ComputeConnection
    @Published var overview: ComputeReply?
    @Published var detail: ComputeReply?
    @Published var lastRead: Date?
    @Published var error: String?
    @Published var sending = false

    init(_ mac: PairedMac) {
        session = ComputeConnection(pair:mac.pair)
    }
    func close() { session.close() }
    func refresh(_ job: ComputeJob?) async {
        guard !sending, !Task.isCancelled else { return }
        var fields = job?.target ?? [:]
        fields["op"] = job == nil ? "overview" : "detail"
        do {
            let reply = try await session.call(fields)
            try Task.checkCancellation()
            if let job {
                guard reply.job?.key == job.key else { throw ComputeError("The worker returned a different job.") }
                detail = reply
            } else {
                guard reply.jobs != nil, reply.machines != nil else { throw ComputeError("Incomplete worker list.") }
                overview = reply
            }
            lastRead = Date()
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
    // Only reads are automatically retried. A missed acknowledgement does
    // not cause another instruction or cancellation to be submitted.
    func submit(_ fields: [String:String]) async throws -> ComputeJob {
        guard !sending else { throw ComputeError("An update is already in progress.") }
        sending = true
        defer { sending = false }
        let reply = try await session.call(fields)
        guard let job = reply.job else { throw ComputeError("Check job status before trying again.") }
        return job
    }
}

struct ComputeWorkspace: View {
    let macs: [PairedMac]
    @State private var host: PairedMac
    @Environment(\.scenePhase) private var lifecycle
    @Environment(\.dismiss) private var dismiss
    init(mac: PairedMac, macs: [PairedMac]) {
        _host = State(initialValue:mac)
        self.macs = macs
    }
    var body: some View {
        ComputeDashboard(mac:host, macs:macs, change:{ host = $0 }, done:{ dismiss() })
            .id(host.id)
            .tint(computeTint)
            .preferredColorScheme(.dark)
            .overlay {
                if lifecycle != .active {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        Image(systemName:"lock.fill").font(.title).foregroundStyle(computeTint)
                    }
                }
            }
    }
}

private struct ComputeDashboard: View {
    let mac: PairedMac
    let macs: [PairedMac]
    let change: (PairedMac) -> Void
    let done: () -> Void
    @StateObject private var store: ComputeStore
    @State private var selected: ComputeJob?
    @State private var composing = false
    @State private var filter: Filter = .all
    private enum Filter: String, CaseIterable { case all = "All", active = "Active", finished = "Finished" }
    private var machines: [ComputeMachine] { store.overview?.machines ?? [] }
    private var available: [ComputeMachine] {
        machines.filter { $0.online && $0.projects?.isEmpty == false && $0.agents?.isEmpty == false }
    }
    init(mac: PairedMac, macs: [PairedMac], change: @escaping (PairedMac) -> Void, done: @escaping () -> Void) {
        self.mac = mac
        self.macs = macs
        self.change = change
        self.done = done
        _store = StateObject(wrappedValue:ComputeStore(mac))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading, spacing:18) {
                    HStack {
                        if macs.count > 1 {
                            Menu {
                                ForEach(macs) { item in
                                    Button {
                                        change(item)
                                    } label: {
                                        if item.id == mac.id { Label(item.title, systemImage:"checkmark") }
                                        else { Text(item.title) }
                                    }
                                }
                            } label: { Label("Via \(mac.title)", systemImage:"chevron.up.chevron.down") }
                        } else {
                            Label("Via \(mac.title)", systemImage:"lock.shield").foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let time = store.lastRead {
                            Text(time, style:.time).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }.font(.subheadline)
                    if let message = store.error {
                        ComputeNotice(message:message) { await store.refresh(nil) }
                    }
                    if let overview = store.overview {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:240), spacing:12)], spacing:12) {
                            ForEach(machines) { item in ComputeMachineCard(machine:item) }
                        }
                        if available.isEmpty {
                            Text("Bring a worker online with a registered project and agent to start a job.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        jobList(overview.jobs ?? [])
                    } else if store.error == nil {
                        ProgressView("Checking workers…").frame(maxWidth:.infinity).padding(.top,80)
                    }
                }
                .frame(maxWidth:830)
                .padding(18).frame(maxWidth:.infinity)
            }
            .background(Color(uiColor:.systemGroupedBackground))
            .refreshable { await store.refresh(nil) }
            .navigationTitle("Compute")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Done", action:done) }
                ToolbarItem(placement:.primaryAction) {
                    Button("New job", systemImage:"plus") { composing = true }
                        .disabled(available.isEmpty || store.error != nil)
                }
            }
            .sheet(isPresented:$composing) {
                ComputeComposer(store:store, machines:available) { job in
                    composing = false
                    selected = job
                }
            }
            .navigationDestination(item:$selected) { job in
                ComputeDetail(store:store, initial:job)
            }
        }
        .task(id:selected?.key) {
            let job = selected
            store.detail = nil
            store.error = nil
            while !Task.isCancelled {
                if !composing { await store.refresh(job) }
                try? await Task.sleep(for:.seconds(store.error == nil ? 5 : 15))
            }
        }
        .onDisappear { store.close() }
    }

    @ViewBuilder private func jobList(_ jobs: [ComputeJob]) -> some View {
        let filtered = jobs.filter { filter == .all || $0.active == (filter == .active) }
        HStack(alignment:.firstTextBaseline) {
            Text("Jobs").font(.title2.bold())
            Spacer()
            Text("\(jobs.filter(\.active).count) active")
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        }
        Picker("Filter jobs", selection:$filter) {
            ForEach(Filter.allCases, id:\.self) { Text($0.rawValue) }
        }.pickerStyle(.segmented)
        if filtered.isEmpty {
            ContentUnavailableView("No \(filter == .all ? "" : filter.rawValue.lowercased() + " ")jobs", systemImage:"tray")
        } else {
            LazyVStack(spacing:0) {
                ForEach(filtered, id:\.key) { job in
                    Button { selected = job } label: {
                        HStack(spacing:10) {
                            VStack(alignment:.leading, spacing:6) {
                                HStack {
                                    job.state
                                    Spacer()
                                    Text(Date(timeIntervalSince1970:job.updated), style:.relative)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(verbatim:job.title).font(.headline).lineLimit(2)
                                Text(verbatim:job.byline).font(.caption).foregroundStyle(.secondary)
                            }
                            Image(systemName:"chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                        }.multilineTextAlignment(.leading).padding(15).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if job.key != filtered.last?.key { Divider().padding(.leading,15) }
                }
            }.background(Color(uiColor:.secondarySystemGroupedBackground), in:RoundedRectangle(cornerRadius:18))
        }
    }
}

private struct ComputeMachineCard: View {
    let machine: ComputeMachine
    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Image(systemName:"cpu").foregroundStyle(machine.online ? computeTint : .secondary)
                Text(verbatim:machine.name).font(.system(.headline, design:.rounded))
                Spacer()
                Text(!machine.online ? "Offline" : machine.paused == true ? "Paused" : "Online")
                    .font(.caption.weight(.semibold)).foregroundStyle(machine.online && machine.paused != true ? computeTint : .orange)
            }
            if machine.online {
                metric("CPU", machine.cpu)
                metric("RAM", machine.memory)
                HStack {
                    Text("\(machine.running ?? 0)/\(machine.slots ?? 0) running · \(machine.queued ?? 0) queued")
                    Spacer(minLength:2)
                    if let cores = machine.cores, let gb = machine.gb {
                        Text("\(cores) cores · \(gb) GB")
                    }
                }.font(.caption).foregroundStyle(.secondary)
            } else {
                Text(verbatim:machine.error ?? "Worker unavailable.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.padding(16).frame(maxWidth:.infinity, alignment:.leading)
            .background(computeTint.opacity(machine.online ? 0.10 : 0.035), in:RoundedRectangle(cornerRadius:18))
            .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(computeTint.opacity(0.14)))
    }

    private func metric(_ name: String, _ percent: Double?) -> some View {
        let value = max(0, min(100, percent ?? 0))
        return HStack {
            Text(name).frame(minWidth:31, alignment:.leading)
            ProgressView(value:value, total:100).tint(value >= 90 ? Color.orange : computeTint)
            Text(percent == nil ? "—" : "\(Int(value.rounded()))%").monospacedDigit()
                .frame(minWidth:38, alignment:.trailing)
        }.font(.caption.weight(.semibold)).accessibilityElement(children:.combine)
    }
}

private struct ComputeNotice: View {
    let message: String
    let retry: () async -> Void
    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            Label("Refresh failed", systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            Text(verbatim:message).font(.subheadline).foregroundStyle(.secondary)
            Button("Try again") { Task { await retry() } }.buttonStyle(.bordered)
        }.padding().frame(maxWidth:.infinity, alignment:.leading)
            .background(Color.orange.opacity(0.10), in:RoundedRectangle(cornerRadius:16))
    }
}

private struct ComputeDetail: View {
    @ObservedObject var store: ComputeStore
    let initial: ComputeJob
    @State private var tab: Tab = .log
    @State private var cancel = false
    @State private var writing = false
    @State private var notice: String?
    @State private var issue: String?
    private enum Tab: String, CaseIterable { case log = "Activity", changes = "Diff", task = "Task" }
    private var detail: ComputeReply? {
        store.detail?.job?.key == initial.key ? store.detail : nil
    }
    private var job: ComputeJob { detail?.job ?? initial }
    private var output: String {
        switch tab {
        case .log: return detail?.log ?? ""
        case .changes: return detail?.diff ?? ""
        case .task: return detail?.task ?? ""
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:14) {
                job.state
                Text(verbatim:job.title).font(.title2.bold())
                Text(verbatim:job.byline).foregroundStyle(.secondary)
                VStack(alignment:.leading, spacing:5) {
                    Text("Job \(job.id)")
                    if let parent = job.parent, !parent.isEmpty { Text("Parent \(parent)") }
                    if let branch = detail?.branch, !branch.isEmpty { Text("Branch \(branch)") }
                    if let pr = detail?.pr, !pr.isEmpty { Text(verbatim:pr).foregroundStyle(computeTint) }
                }.font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if let message = store.error {
                    ComputeNotice(message:message) { await store.refresh(initial) }
                }
                if let notice { Text(verbatim:notice).font(.subheadline).foregroundStyle(computeTint) }
                if let issue { Text(verbatim:issue).font(.subheadline).foregroundStyle(.orange) }
                Picker("Job details", selection:$tab) {
                    ForEach(Tab.allCases, id:\.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                if detail == nil && store.error == nil {
                    ProgressView().frame(maxWidth:.infinity).padding()
                } else if output.isEmpty {
                    Text(tab == .changes ? "No changes to show." : "No output yet.").foregroundStyle(.secondary)
                } else {
                    Text(verbatim:output)
                        .font(tab == .task ? .body : .system(.footnote, design:.monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth:.infinity, alignment:.leading)
                        .padding(14)
                        .background(Color(uiColor:.secondarySystemGroupedBackground), in:RoundedRectangle(cornerRadius:14))
                }
            }
            .frame(maxWidth:850, alignment:.leading).padding(18).frame(maxWidth:.infinity)
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle("Job details").navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh(initial) }
        .safeAreaInset(edge:.bottom) {
            HStack {
                if job.status != "cancelled" {
                    Button("Send instruction", systemImage:"paperplane") { writing = true }
                        .buttonStyle(.borderedProminent).foregroundStyle(.black)
                }
                if job.active {
                    Button("Cancel job", role:.destructive) { cancel = true }.buttonStyle(.bordered)
                }
            }
            .disabled(store.sending || detail == nil || store.error != nil)
            .padding(.vertical,10).frame(maxWidth:.infinity).background(.bar)
        }
        .sheet(isPresented:$writing) {
            ComputeComposer(store:store, machines:[], target:job) { updated in
                writing = false
                issue = nil
                notice = "Instruction accepted."
                Task { await store.refresh(updated) }
            }
        }
        .alert("Cancel this job?", isPresented:$cancel) {
            Button("Keep running", role:.cancel) {}
            Button("Cancel job", role:.destructive) {
                let target = job
                Task {
                    do {
                        var fields = target.target
                        fields["op"] = "cancel"
                        let updated = try await store.submit(fields)
                        issue = nil
                        notice = "Cancellation requested."
                        await store.refresh(updated)
                    } catch { issue = error.localizedDescription }
                }
            }
        } message: { Text("Stop \(job.id) on \(job.machine)?") }
    }
}

private struct ComputeComposer: View {
    @ObservedObject var store: ComputeStore
    let machines: [ComputeMachine]
    var target: ComputeJob?
    let accepted: (ComputeJob) -> Void
    @State private var project = ""
    @State private var agent = ""
    @State private var machine = "auto"
    @State private var lead = false
    @State private var instruction = ""
    @State private var error: String?
    @State private var lastFields = [String:String]()
    @State private var requestID = UUID()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var lifecycle

    private var candidates: [ComputeMachine] { machines.filter { machine == "auto" || $0.name == machine } }
    private var projects: [String] { Set(candidates.flatMap { $0.projects ?? [] }).sorted() }
    private var agents: [String] {
        let choices = candidates.filter { $0.projects?.contains(project) == true }.flatMap { $0.agents ?? [] }
        return ["claude","codex"].filter { choices.contains($0) }
    }
    private var valid: Bool {
        (target != nil || (projects.contains(project) && agents.contains(agent))) &&
            !instruction.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
            instruction.utf8.count <= ComputeRequest.maxText
    }

    private func updateChoices() {
        if !projects.contains(project) { project = projects.first ?? "" }
        if !agents.contains(agent) { agent = agents.first ?? "" }
    }
    var body: some View {
        NavigationStack {
            Form {
                if let target {
                    Section("Job") {
                        Text(verbatim:target.title)
                        Text(verbatim:target.byline).font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Section("Run on") {
                        Picker("Machine", selection:$machine) {
                            Text("Automatic").tag("auto")
                            ForEach(machines) { Text(verbatim:$0.name).tag($0.name) }
                        }
                        Picker("Project", selection:$project) {
                            if project.isEmpty { Text("Choose").tag("") }
                            ForEach(projects, id:\.self) { Text(verbatim:$0) }
                        }
                        Picker("Agent", selection:$agent) {
                            if agent.isEmpty { Text("Choose").tag("") }
                            ForEach(agents, id:\.self) { Text($0.capitalized) }
                        }
                    }
                    Section {
                        Toggle("Run as lead", isOn:$lead)
                    } footer: {
                        Text(lead ? "The lead can delegate tasks to other workers. Pick a Mac that will stay online." :
                                "A worker handles one task. It keeps running when you close PocketDesk.")
                    }
                }
                Section {
                    TextEditor(text:$instruction).frame(minHeight:140)
                        .textInputAutocapitalization(.sentences)
                } header: {
                    Text(target == nil ? "What should the agent do?" : "Next instruction")
                } footer: {
                    if instruction.utf8.count > ComputeRequest.maxText {
                        Text("Shorten the instructions to 8 KB or less.").foregroundStyle(.orange)
                    } else {
                        Text("Include the goal and checks. Keep credentials out of instructions.")
                    }
                }
                if let error { Section { Text(verbatim:error).foregroundStyle(.orange) } }
            }
            .disabled(store.sending)
            .onAppear { updateChoices() }
            .onChange(of:machine) { updateChoices() }
            .onChange(of:project) { updateChoices() }
            .navigationTitle(target == nil ? "New job" : "Send instruction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(store.sending)
                }
                ToolbarItem(placement:.confirmationAction) {
                    if store.sending { ProgressView() }
                    else {
                        Button(target == nil ? "Start" : "Send", action:send).disabled(!valid)
                    }
                }
            }
        }
        .interactiveDismissDisabled(store.sending)
        .overlay { if lifecycle != .active { Color.black.ignoresSafeArea() } }
    }

    private func send() {
        guard !store.sending, valid else { return }
        var fields = target?.target ?? [:]
        if target == nil {
            fields = ["op":"dispatch", "agent":agent, "project":project, "machine":machine,
                      "role":lead ? "lead" : "worker", "task":instruction]
        } else {
            fields["op"] = "message"
            fields["message"] = instruction
        }
        if fields != lastFields {
            lastFields = fields
            requestID = UUID()
        }
        fields["request_id"] = requestID.uuidString
        error = nil
        Task {
            do { accepted(try await store.submit(fields)) }
            catch { self.error = error.localizedDescription }
        }
    }
}
