import SwiftUI

struct MacPicker: View {
    @ObservedObject var link: DeskLink
    let compute: (PairedMac) -> Void
    let help: () -> Void
    @State private var adding = false
    @State private var renaming: UUID?
    @State private var forgetting: UUID?
    @State private var draft = ""
    @Environment(\.scenePhase) private var lifecycle
    @Environment(\.dynamicTypeSize) private var typeSize
    private let accent = Color(red: 0.48, green: 0.89, blue: 0.86)

    private var waiting: Bool { link.phase == "connecting" }
    private var lastUsed: UUID? {
        link.library.macs.filter { $0.lastConnected != nil }
            .max { ($0.lastConnected ?? .distantPast) < ($1.lastConnected ?? .distantPast) }?.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.connected.to.line.below").foregroundStyle(accent)
                    Text("PocketDesk").font(.headline)
                    Spacer()
                    if let mac = link.library.selected {
                        Button { compute(mac) } label: {
                            Label("Compute", systemImage:"cpu")
                                .font(.subheadline.weight(.semibold)).padding(.horizontal,12).padding(.vertical,8)
                                .background(accent.opacity(0.12), in:Capsule())
                                .frame(minHeight:44)
                        }
                        .disabled(waiting)
                    }
                    Button(action: help) {
                        Image(systemName: "questionmark.circle").font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Controls & gestures")
                }
                .padding(.bottom, 26)
                Text("My Macs").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text(subtitle)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                VStack(spacing: 12) {
                    ForEach(link.library.macs) { mac in
                        row(mac)
                    }
                }
                .padding(.vertical, 22)
                if !link.message.isEmpty {
                    Text(link.message).font(.subheadline)
                        .foregroundStyle(link.phase == "error" ? Color.orange : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 18)
                }
                Button { adding = true } label: {
                    Label("Add Mac", systemImage: "plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain).foregroundStyle(accent)
                .disabled(waiting)
                if link.library.macs.isEmpty {
                    Button("Check pairing") { link.prepare(autoConnect: true) }
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 22).padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(RadialGradient(colors: [accent.opacity(0.10), .clear], center: .topLeading,
                                   startRadius: 0, endRadius: 550))
        .sheet(isPresented: $adding) { pairingGuide }
        .alert("Rename Mac", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Mac name", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let id = renaming { link.rename(id, to: draft) } }
        } message: {
            Text("This name is only used on this device. Clear it to use the Mac’s own name.")
        }
        .alert("Forget \(title(for: forgetting))?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Forget Mac", role: .destructive) { if let id = forgetting { link.forget(id) } }
        } message: {
            Text("This removes the pairing from this device. You’ll need to pair again to reconnect.")
        }
        .alert("Replace the pairing for \(title(for: link.replacementID))?",
               isPresented: Binding(get: { link.replacementID != nil }, set: { _ in })) {
            Button("Keep existing", role: .cancel) { link.resolveReplacement(accept: false) }
            Button("Replace pairing", role: .destructive) { link.resolveReplacement(accept: true) }
        } message: {
            Text("This address already belongs to a saved Mac. Replace its key only if you reset that Mac’s pairing. Give a different Mac its own address.")
        }
        .onChange(of: lifecycle) { _, phase in
            if phase == .background { adding = false; renaming = nil; forgetting = nil; draft = "" }
        }
    }

    private func title(for id: UUID?) -> String {
        link.library.macs.first { $0.id == id }?.title ?? "Mac"
    }

    private var subtitle: String {
        if link.library.macs.isEmpty { return "Pair a Mac to see and control its desktop." }
        return waiting ? "Connecting to \(link.hostName)…" : "Choose a Mac to connect."
    }

    private func detail(_ mac: PairedMac) -> String {
        if link.library.macs.contains(where: { $0.id != mac.id && $0.title == mac.title }) || mac.lastConnected == nil {
            return mac.address
        }
        if mac.id == lastUsed { return "Last used" }
        if mac.nickname != nil { return mac.name }
        return "Paired"
    }

    private func row(_ mac: PairedMac) -> some View {
        let active = mac.id == link.library.selectedID
        let connecting = waiting && active
        let laptop = mac.name.localizedCaseInsensitiveContains("book")
        return HStack(spacing: 0) {
            Button {
                if connecting { link.disconnect() } else { link.connect(to: mac.id) }
            } label: {
                HStack(spacing: 14) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: laptop ? "laptopcomputer" : "desktopcomputer")
                            .font(.system(size: 23, weight: .medium)).foregroundStyle(accent)
                            .frame(width: 50, height: 50)
                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(mac.title).font(.system(.headline, design: .rounded))
                            .foregroundStyle(.white).multilineTextAlignment(.leading)
                        Text(connecting ? "Tap to cancel" : detail(mac))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            .truncationMode(.middle).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    if connecting {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.right.circle.fill").font(.title2).foregroundStyle(accent)
                    }
                }
                .padding(.leading, 15).padding(.vertical, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(connecting ? "Cancel connection to \(mac.title)" : "Connect to \(mac.title)")
            .accessibilityValue(detail(mac))
            Menu {
                Button("Compute", systemImage:"cpu") { compute(mac) }
                Button {
                    draft = mac.nickname ?? mac.name
                    renaming = mac.id
                } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) {
                    forgetting = mac.id
                } label: { Label("Forget Mac", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary)
                    .frame(width: 48, height: 54).contentShape(Rectangle())
            }
            .accessibilityLabel("Manage \(mac.title)")
            .disabled(waiting)
        }
        .background(active ? accent.opacity(0.10) : Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20)
            .strokeBorder(active ? accent.opacity(0.52) : Color.white.opacity(0.08))
            .allowsHitTesting(false))
    }

    private var pairingGuide: some View {
        NavigationStack {
            List {
                Section {
                    Label("Set up PocketDesk Host with its own relay address and pairing key.", systemImage: "desktopcomputer")
                    Label("Connect this device by USB, unlock it and trust the Mac.", systemImage: "cable.connector")
                    Label("From the PocketDesk folder, run this command with the device’s UDID.", systemImage: "terminal")
                    Text("bin/pair-device DEVICE_UDID \(Bundle.main.bundleIdentifier ?? "")")
                        .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                } header: { Text("On the new Mac") } footer: {
                    Text("Find the UDID with xcrun devicectl list devices. Use a different relay route for each Mac. Pairing adds it to this list without reinstalling the app.")
                }
                Section {
                    Button("Check pairing") {
                        adding = false
                        link.prepare()
                    }
                }
            }
            .navigationTitle("Add Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("Done") { adding = false }
            } }
        }
    }
}
