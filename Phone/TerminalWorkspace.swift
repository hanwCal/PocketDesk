import SwiftUI
import SwiftTerm

private struct TerminalStyle: RawRepresentable, Equatable {
    enum Family: String, CaseIterable { case system = "SF Mono", menlo = "Menlo", courier = "Courier New" }
    enum Theme: String, CaseIterable {
        case midnight = "Midnight", graphite = "Graphite", amber = "Amber", paper = "Paper"
        var background: UIColor {
            switch self {
            case .midnight: return UIColor(red:0.044, green:0.064, blue:0.101, alpha:1)
            case .graphite: return UIColor(white:0.105, alpha:1)
            case .amber: return UIColor(red:0.091, green:0.068, blue:0.047, alpha:1)
            case .paper: return UIColor(red:0.97, green:0.965, blue:0.936, alpha:1)
            }
        }
        var foreground: UIColor {
            switch self {
            case .paper: return UIColor(white:0.12, alpha:1)
            case .amber: return UIColor(red:1, green:0.79, blue:0.45, alpha:1)
            default: return UIColor(white:0.93, alpha:1)
            }
        }
        var accent: UIColor {
            switch self {
            case .paper: return UIColor(red:0.02, green:0.4, blue:0.38, alpha:1)
            case .amber: return foreground
            default: return UIColor(red:0.48, green:0.89, blue:0.86, alpha:1)
            }
        }
    }
    enum Cursor: String, CaseIterable { case block = "Block", bar = "Bar", underline = "Underline" }
    var theme = Theme.midnight
    var family = Family.system
    var size = 14
    var cursor = Cursor.block
    init() {}
    init?(rawValue: String) {
        let parts = rawValue.components(separatedBy: "|")
        guard parts.count == 4, let theme = Theme(rawValue: parts[0]), let family = Family(rawValue: parts[1]),
              let size = Int(parts[2]), (9...28).contains(size), let cursor = Cursor(rawValue: parts[3]) else { return nil }
        self.theme = theme
        self.family = family
        self.size = size
        self.cursor = cursor
    }
    var rawValue: String { [theme.rawValue, family.rawValue, String(size), cursor.rawValue].joined(separator: "|") }
    var font: UIFont {
        let points = CGFloat(size)
        let system = UIFont.monospacedSystemFont(ofSize: points, weight: .regular)
        switch family {
        case .system: return system
        case .menlo: return UIFont(name:"Menlo-Regular", size:points) ?? system
        case .courier: return UIFont(name:"CourierNewPSMT", size:points) ?? system
        }
    }
}

private struct ShellSurface: UIViewRepresentable {
    let terminal: RemoteTerminal
    let style: TerminalStyle
    final class Coordinator { var applied: TerminalStyle? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> TerminalView { terminal.view }
    func updateUIView(_ view: TerminalView, context: Context) {
        let previous = context.coordinator.applied
        guard previous != style else { return }
        context.coordinator.applied = style
        if view.font != style.font { view.font = style.font }
        view.backgroundColor = style.theme.background
        view.nativeForegroundColor = style.theme.foreground
        view.nativeBackgroundColor = style.theme.background
        view.caretColor = style.theme.accent
        view.caretTextColor = style.theme.background
        view.keyboardAppearance = style.theme == .paper ? .light : .dark
        view.getTerminal().setCursorStyle(style.cursor == .bar ? .steadyBar : style.cursor == .underline ? .steadyUnderline : .steadyBlock)
        view.setNeedsDisplay()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TerminalView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct TerminalWorkspace<Picker: View>: View {
    @ObservedObject var link: DeskLink
    @ObservedObject var terminal: RemoteTerminal
    let picker: Picker
    @AppStorage("terminalStyle") private var style = TerminalStyle()
    @State private var appearance = false
    @State private var confirmClose = false
    @State private var restoreKeyboard = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                picker
                VStack(alignment:.leading, spacing:1) {
                    HStack(spacing:6) {
                        Circle().fill(terminal.connected ? Color.mint : .secondary).frame(width:7,height:7)
                        Text("Terminal").font(.subheadline.bold())
                    }
                    Text(link.hostName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .padding(.leading,4)
                Spacer(minLength:4)
                Button {
                    restoreKeyboard = terminal.view.isFirstResponder
                    _ = terminal.view.resignFirstResponder()
                    appearance = true
                } label: { Image(systemName:"textformat.size").frame(width:44,height:44) }
                .accessibilityLabel("Terminal appearance")
                Button {
                    if terminal.view.isFirstResponder { _ = terminal.view.resignFirstResponder() }
                    else { _ = terminal.view.becomeFirstResponder() }
                } label: { Image(systemName:"keyboard").frame(width:44,height:44) }
                .accessibilityLabel("Toggle terminal keyboard").disabled(!terminal.connected)
                Menu {
                    Button("Back to display", systemImage:"display") { link.leaveTerminal() }
                    Button("Close terminal", systemImage:"xmark.circle", role:.destructive) {
                        if terminal.ended != nil { link.leaveTerminal(close:true) }
                        else { confirmClose = true }
                    }
                    Button("Disconnect", systemImage:"power", role:.destructive) { link.disconnect() }
                } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }
                .accessibilityLabel("Terminal options")
            }
            .padding(.horizontal,6)
            .frame(height:50)
            .background(Color(white:0.085))
            Divider()
            ShellSurface(terminal:terminal, style:style)
                .padding(.horizontal,8).padding(.vertical,6)
                .background(Color(uiColor:style.theme.background))
                .allowsHitTesting(terminal.connected)
                .overlay {
                    if !terminal.connected && terminal.ended == nil {
                        ProgressView("Starting shell…").padding().background(.regularMaterial, in:RoundedRectangle(cornerRadius:16))
                    }
                }
            if let message = terminal.ended {
                HStack {
                    Text(message).font(.subheadline)
                    Spacer()
                    Button("New shell") { link.openTerminal() }.buttonStyle(.bordered)
                }.padding(.horizontal,12).padding(.vertical,8)
            }
        }
        .task {
            await Task.yield()
            if !Task.isCancelled, phase == .active { terminal.present() }
        }
        .onChange(of: phase) { _, value in
            if value == .active && !appearance && !confirmClose { terminal.present() }
        }
        .sheet(isPresented:$appearance, onDismiss:{
            if restoreKeyboard && terminal.connected { _ = terminal.view.becomeFirstResponder() }
        }) { TerminalStyleEditor(style:$style) }
        .alert("Close terminal?", isPresented:$confirmClose) {
            Button("Cancel", role:.cancel) {}
            Button("Close terminal", role:.destructive) { link.leaveTerminal(close:true) }
        } message: {
            Text("This ends the shell and can stop running commands. Switch to a display to keep the shell open.")
        }
    }
}

private struct TerminalStyleEditor: View {
    @Binding var style: TerminalStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment:.leading, spacing:6) {
                        HStack(spacing:0) {
                            Text("~ % ").foregroundStyle(Color(uiColor:style.theme.accent))
                            Text("ls")
                        }
                        Text("Documents   Projects")
                    }
                    .font(Font(style.font)).lineLimit(1)
                    .foregroundStyle(Color(uiColor:style.theme.foreground))
                    .frame(maxWidth:.infinity, alignment:.leading).padding()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color(uiColor:style.theme.background))
                }
                Section("Text") {
                    Picker("Font", selection:$style.family) {
                        ForEach(TerminalStyle.Family.allCases, id:\.self) { Text($0.rawValue) }
                    }
                    Stepper("Font size · \(style.size) pt", value:$style.size, in:9...28)
                    Picker("Cursor", selection:$style.cursor) {
                        ForEach(TerminalStyle.Cursor.allCases, id:\.self) { Text($0.rawValue) }
                    }
                }
                Section("Theme") {
                    ForEach(TerminalStyle.Theme.allCases, id:\.self) { theme in
                        Button { style.theme = theme } label: {
                            HStack(spacing:12) {
                                Text("Aa").font(.system(.callout, design:.monospaced))
                                    .foregroundStyle(Color(uiColor:theme.foreground))
                                    .frame(width:44,height:32)
                                    .background(Color(uiColor:theme.background), in:RoundedRectangle(cornerRadius:7))
                                Text(theme.rawValue).foregroundStyle(.white)
                                Spacer()
                                if style.theme == theme { Image(systemName:"checkmark") }
                            }
                        }.accessibilityAddTraits(style.theme == theme ? .isSelected : [])
                    }
                }
                Button("Restore defaults") { style = TerminalStyle() }
            }
            .navigationTitle("Terminal appearance").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
