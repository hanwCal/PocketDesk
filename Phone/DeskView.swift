import SwiftUI
import UIKit

private let glow = Color(red: 0.48, green: 0.89, blue: 0.86)
private let graphite = Color(red: 0.062, green: 0.071, blue: 0.09)

struct DeskView: View {
    @ObservedObject var link: DeskLink
    @StateObject private var keyboard = PhysicalKeyboard()
    @AppStorage("quickBar") private var bar = QuickBarPreferences(pinApps: UIDevice.current.userInterfaceIdiom == .pad)
    @AppStorage("optionShortcuts") private var optionShortcuts = true
    @AppStorage("macGestures") private var macGestures = false
    @AppStorage("swapCommandOption") private var swapCommandOption = false
    @State private var keyboardSettings = false
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var customizing = false
    @State private var pad = false
    @State private var hideDeck: Bool?
    @State private var activeMenu: String?
    @State private var dismissingSheet = false
    @State private var compose = false
    @State private var guide = false
    @State private var computeMac: PairedMac?
    @State private var files = false
    @State private var curtain = false
    @State private var confirmSleep = false
    @State private var sound = false
    @State private var reset = 0
    @Environment(\.scenePhase) private var lifecycle

    var body: some View {
        ZStack {
            graphite.ignoresSafeArea()
            if link.phase == "online", link.showingTerminal, let terminal = link.terminal {
                TerminalWorkspace(link: link, terminal: terminal, picker: displaySwitcher)
                    .id(terminal.id)
            } else if link.phase == "online" {
                GeometryReader { geo in
                    workspace(geo)
                }
                .background(sessionKeyboard)
            } else {
                MacPicker(link:link, compute:{ computeMac = $0 }) { guide = true }
            }
            if lifecycle != .active {
                graphite.ignoresSafeArea()
                Image(systemName: "lock.fill").foregroundStyle(glow).font(.largeTitle)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(link.phase == "online")
        .tint(glow)
        .onChange(of: link.showingTerminal) { _, _ in activeMenu = nil }
        .onChange(of: lifecycle) { _, phase in
            if phase == .active { keyboard.refresh() }
            if phase == .background { computeMac = nil }
        }
        .onChange(of: keyboard.connected) { _, _ in
            pad = false
            hideDeck = nil
        }
        .onChange(of: link.needsPermission) { _, needed in if needed { curtain = false; sound = false } }
        .onChange(of: link.monitorID) { _, _ in reset += 1 }
        .onChange(of: link.phase) { _, phase in
            if phase == "online" {
                keyboard.refresh()
            } else {
                activeMenu = nil
                confirmSleep = false
                compose = false
                guide = false
                customizing = false
                keyboardSettings = false
                sound = false
                files = false
                curtain = false
                pad = false
                hideDeck = nil
            }
        }
        .alert("Sleep Mac?", isPresented: $confirmSleep) {
            Button("Cancel",role:.cancel) {}
            Button("Sleep Mac",role:.destructive) {
                guard link.phase == "online", !link.practicing else { return }
                link.send(["type":"system","action":"sleep","confirmed":true])
            }
        } message: {
            Text("This disconnects PocketDesk. You may need someone at the Mac to wake it before you can reconnect.")
        }
        // The editor can still own first responder after its binding goes
        // false. Wait for UIKit to finish dismissal before reclaiming focus.
        .onChange(of: compose || files || guide || customizing || keyboardSettings || computeMac != nil) { _, presented in
            if presented { dismissingSheet = true }
        }
        .sheet(item:$computeMac, onDismiss:{ dismissingSheet = false }) { mac in
            ComputeWorkspace(mac:mac, macs:link.library.macs)
        }
        .sheet(isPresented: $customizing, onDismiss: { dismissingSheet = false }) {
            QuickBarEditor(bar: $bar)
        }
        .sheet(isPresented: $keyboardSettings, onDismiss: { dismissingSheet = false }) {
            MagicKeyboardSettings(macGestures: $macGestures, swapCommandOption: $swapCommandOption,
                                  optionShortcuts: $optionShortcuts)
        }
        .sheet(isPresented: $compose, onDismiss: { dismissingSheet = false }) {
            TextEntry { text in link.send(["type":"text","text":text]) }
        }
        .sheet(isPresented: $guide, onDismiss: { dismissingSheet = false }) { guideView }
        .sheet(isPresented: $files, onDismiss: { dismissingSheet = false }) { ExchangeView(exchange:link.exchange) }
    }

    private var sessionKeyboard: some View {
        let session = link.sessionID
        let enabled = lifecycle == .active && link.canControl && !link.switching && !link.needsPermission
            && activeMenu == nil && computeMac == nil && !compose && !files && !guide && !customizing && !dismissingSheet && !confirmSleep
        return SessionKeyboard(enabled: enabled && !keyboardSettings, optionShortcuts: optionShortcuts,
                               macGestures: isPad && macGestures, swapCommandOption: isPad && swapCommandOption, send: { event in
            guard link.sessionID == session, link.phase == "online" else { return }
            link.send(event)
        }, focusChanged: { ready in
            link.keyboardFocus(ready, session: session)
        })
        .id(session)
    }

    private func divider(_ geo: GeometryProxy) -> CGRect? {
        if #available(iOS 27.1, *) {
            return geo.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
        }
        return nil
    }

    @ViewBuilder private func workspace(_ geo: GeometryProxy) -> some View {
        let w = geo.size.width
        let h = geo.size.height
        let fold = divider(geo)
        let hidden = hideDeck ?? (keyboard.connected || (h < 475 && fold == nil))
        let keysHidden = hidden || pad || !link.canControl
        let manual = Binding<Bool>(get: { hidden }, set: { hideDeck = $0 })
        Group {
            if hidden || !link.canControl {
                VStack(spacing: 0) {
                    display
                    controls(manual)
                }
            } else if let fold, fold.width < fold.height, fold.minX > 200, w - fold.maxX > 270 {
                HStack(spacing: 0) {
                    display.frame(width: fold.minX)
                    Color.clear.frame(width: fold.width)
                    deck(manual, height: h)
                }
            } else {
                let split = fold.flatMap { $0.width > $0.height ? $0 : nil }
                let height = split.map { h - $0.maxY } ?? min(355, h * 0.51)
                VStack(spacing: 0) {
                    display
                    Color.clear.frame(height: max(0, split?.height ?? 0))
                    deck(manual, height: height).frame(height: max(0,height))
                }
            }
        }
        .onChange(of: fold != nil) { _, _ in hideDeck = nil }
        .onChange(of: w > h) { _, _ in
            if !keyboard.connected { hideDeck = nil }
        }
        .onChange(of: [keyboard.connected, keysHidden, macGestures, swapCommandOption], initial: true) {
            link.keyboardLayout(attached: keyboard.connected, hidden: keysHidden,
                                gestures: isPad && macGestures, swapped: isPad && swapCommandOption)
        }
    }

    @ViewBuilder private var display: some View {
        ZStack {
            Color.black
            if link.needsPermission {
                ScrollView {
                    VStack(spacing:16) {
                        Image(systemName:"lock.display").font(.system(size:44)).foregroundStyle(glow)
                        Text("Allow screen sharing").font(.title2.bold())
                        Text("Your Mac is connected. In Mac System Settings → Privacy & Security, allow PocketDesk Host under Screen & System Audio Recording and Accessibility.")
                            .foregroundStyle(.secondary)
                        Button("Check again") { link.connect() }
                            .buttonStyle(.borderedProminent).tint(glow).foregroundStyle(.black)
                        Button("Practice typing and pointing") { link.send(["type":"practice"]) }
                    }
                    .multilineTextAlignment(.center).padding(20).frame(maxWidth:460).frame(maxWidth:.infinity)
                }.defaultScrollAnchor(.center,for:.alignment)
            } else {
                FrameSurface(frames:link.video,control:link.canControl,switching:link.switching,reset:reset,
                             macGestures:isPad && macGestures && !link.practicing,send:link.send)
            }
            if link.switching && !link.needsPermission {
                Color.black.opacity(0.46)
                HStack(spacing: 12) {
                    ProgressView().tint(glow)
                    Text("Switching displays…").font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .accessibilityElement(children: .combine)
            } else if !link.message.isEmpty {
                Text(link.message).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(8).frame(maxHeight:.infinity, alignment:.bottom)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
    }

    private func deck(_ hidden: Binding<Bool>, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            controls(hidden, separateRow: height >= 254)
            if height >= 254 && !bar.pinApps && !bar.collapsed && !link.apps.isEmpty && !link.practicing {
                HStack(spacing: 0) {
                    appHandle
                    appIcons
                }.padding(.horizontal, 6)
            }
            TouchDeck(pad: pad, send: link.send)
                .allowsHitTesting(!link.switching)
                .disabled(link.switching)
                .padding(.horizontal, 5).padding(.bottom, 4)
        }
    }

    private var appIcons: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(link.apps) { app in
                    Button { activate(app) } label: {
                        Group {
                            if let icon = app.icon { Image(uiImage: icon).resizable() }
                            else { Image(systemName:"app.dashed").resizable() }
                        }
                        .scaledToFit().frame(width: 34, height: 34)
                        .frame(width: 44, height: 44)
                        .background(app.active ? glow.opacity(0.19) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel(app.name)
                    .accessibilityAddTraits(app.active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 44).scrollIndicators(.hidden).clipped()
        .disabled(link.switching)
    }

    private func tool(_ icon: String, _ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:icon).frame(width:44,height:44)
                .foregroundStyle(selected ? glow : Color.white)
        }
        .accessibilityLabel(title)
    }

    private func activate(_ app: DeskApp) {
        guard !link.switching else { return }
        reset += 1
        link.send(["type":"activate", "id":app.id])
    }

    /// Make a snapshot of the current session. A stale menu can never send
    /// an action to a replacement connection.
    private func action(_ title: String, _ symbol: String, selected: Bool = false,
                        enabled: Bool = true, perform: @escaping @MainActor () -> Void) -> UIAction {
        let session = link.sessionID
        return UIAction(title:title, image:UIImage(systemName:symbol),
                        attributes:enabled ? [] : .disabled, state:selected ? .on : .off) { _ in
            guard link.phase == "online", link.sessionID == session else { return }
            perform()
        }
    }

    private func appItems() -> [UIMenuElement] {
        link.apps.map { app in
            let item = action(app.name, "app", selected:app.active) {
                guard link.apps.contains(where: { $0.id == app.id && $0.name == app.name }) else { return }
                activate(app)
            }
            if let icon = app.icon { item.image = icon.withRenderingMode(.alwaysOriginal) }
            return item
        }
    }

    private func displayItems() -> [UIMenuElement] {
        var items: [UIMenuElement] = link.monitors.enumerated().map { index, monitor in
            let item = action("\(index+1) · \(monitor.name)","display", selected:!link.showingTerminal && monitor.id == link.monitorID) {
                link.selectMonitor(monitor.id)
            }
            item.subtitle = monitorDetails(monitor)
            return item
        }
        if link.monitors.count > 2 {
            items.append(action("Next display","arrow.right") { nextDisplay() })
        }
        if !link.practicing, link.canControl {
            let shell = action("Terminal", "terminal", selected:link.showingTerminal,
                               enabled:link.terminalEnabled && !link.showingTerminal) {
                link.openTerminal()
            }
            if link.terminalEnabled {
                shell.subtitle = link.terminal?.connected == true ? "Resume shell" : "Open a shell on this Mac"
            } else {
                shell.subtitle = link.terminalSupported ? "Unlock the Mac and check Allow Terminal in PocketDesk Host" : "Update PocketDesk Host on this Mac"
            }
            items.append(UIMenu(options:.displayInline, children:[shell]))
        }
        return items
    }

    private func canShow(_ item: QuickAction) -> Bool {
        let desktop = !link.practicing && !link.needsPermission
        switch item {
        case .display: return desktop && !link.monitors.isEmpty && (link.canControl || link.monitors.count > 1)
        case .keyboard, .trackpad: return link.canControl
        case .files, .resetZoom: return true
        case .audio: return desktop
        default:
            guard desktop, link.canControl else { return false }
            return !QuickAction.system.contains(item) || link.systemActions.contains(item.rawValue)
        }
    }

    private func runSystem(_ item: QuickAction) {
        guard link.phase == "online", !link.switching, link.canControl, !link.practicing,
              link.systemActions.contains(item.rawValue) else { return }
        if item == .sleep { confirmSleep = true }
        else { link.send(["type":"system", "action":item.rawValue]) }
    }

    private func systemItems() -> [UIMenuElement] {
        QuickAction.system.filter(canShow).map { item in
            let command = action(item.label.title, item.label.symbol) { runSystem(item) }
            if item == .volumeUp || item == .volumeDown { command.attributes.insert(.keepsMenuPresented) }
            return command
        }
    }

    private func toggleAudio() {
        sound.toggle()
        link.send(["type":"audio","enabled":sound])
    }

    private func toggleCover() {
        guard !link.switching, link.canControl else { return }
        curtain.toggle()
        link.send(["type":"cover","enabled":curtain])
    }

    private func perform(_ item: QuickAction, hidden: Binding<Bool>) {
        guard link.phase == "online", canShow(item), !link.switching else { return }
        switch item {
        case .display: break // Presented by the numbered display picker.
        case .fit:
            reset += 1
            link.send(["type":"fit"])
        case .keyboard:
            hidden.wrappedValue = pad ? false : !hidden.wrappedValue
            pad = false
        case .trackpad:
            pad = !pad
            hidden.wrappedValue = !pad && keyboard.connected
        case .compose: compose = true
        case .files: files = true
        case .audio: toggleAudio()
        case .cover: toggleCover()
        case .resetZoom: reset += 1
        case .spotlight: link.send(["type":"key", "key":"space", "mods":["cmd"]])
        case .copy: link.send(["type":"key", "key":"c", "mods":["cmd"]])
        case .paste: link.send(["type":"key", "key":"v", "mods":["cmd"]])
        case .undo: link.send(["type":"key", "key":"z", "mods":["cmd"]])
        default: runSystem(item)
        }
    }

    private func details(_ item: QuickAction, hidden: Bool) -> (title: String, symbol: String) {
        switch item {
        case .fit: return ("Fit or restore active window", item.label.symbol)
        case .keyboard:
            return hidden || pad ? ("Show keyboard", "keyboard") : ("Hide keyboard", "keyboard.chevron.compact.down")
        case .audio where sound: return ("Mute Mac audio", "speaker.slash")
        case .cover where curtain: return ("Show Mac display", "eye")
        default: return item.label
        }
    }

    private func sessionItems(_ hidden: Binding<Bool>) -> [UIMenuElement] {
        let desktop = !link.practicing && !link.needsPermission
        var navigation: [UIMenuElement] = []
        var editing: [UIMenuElement] = []
        var settings: [UIMenuElement] = []
        if let mac = link.library.selected {
            navigation.append(action("Compute", "cpu") { computeMac = mac })
        }
        if link.library.macs.count > 1 {
            let choices = link.library.macs.map { mac in
                let current = mac.id == link.library.selectedID
                let id = mac.id
                let item = action(mac.title, "desktopcomputer", selected: current, enabled: !current) {
                    link.connect(to: id)
                }
                if link.library.macs.contains(where: { $0.id != id && $0.title == mac.title }) {
                    item.subtitle = mac.address
                }
                return item
            }
            navigation.append(UIMenu(title:"Switch Mac", image: UIImage(systemName:"desktopcomputer"), children:choices))
        }
        if desktop && !link.switching {
            if link.canControl && !link.apps.isEmpty {
                navigation.append(UIMenu(title:"Switch app",image:UIImage(systemName:"square.grid.2x2"),children:appItems()))
            }
            if !link.monitors.isEmpty {
                navigation.append(UIMenu(title:"Switch display",image:UIImage(systemName:"display"),children:displayItems()))
            }
            if link.canControl && !link.systemActions.isEmpty {
                navigation.append(UIMenu(title:"System Action",image:UIImage(systemName:"power.circle"),children:systemItems()))
            }
        }
        if link.canControl && desktop && !link.switching {
            editing.append(action("Type or dictate","mic") { compose = true })
            editing.append(action("Type iPhone clipboard","doc.on.clipboard") {
                if let text = UIPasteboard.general.string { link.send(["type":"text","text":text]) }
            })
            editing.append(action("Copy Mac clipboard","doc.on.doc") { link.send(["type":"clipboard"]) })
            let commands = [
                ("Spotlight","space"),("Copy","c"),("Paste","v"),("Undo","z"),("Select all","a"),
                ("New tab","t"),("Close tab","w"),("Switch app","tab"),("Force quit dialog","escape")
            ]
            let shortcuts = commands.map { label,key in
                let item = action(label,"command") {
                    link.send(["type":"key","key":key,"mods":key == "escape" ? ["cmd","alt"] : ["cmd"]])
                }
                if isPad && swapCommandOption {
                    if key == "space" { item.subtitle = "⌘ Space" }
                    if key == "tab" { item.subtitle = "⌘ Tab" }
                } else if optionShortcuts {
                    if key == "space" { item.subtitle = "⌥ Space" }
                    if key == "tab" { item.subtitle = "⌥ Tab" }
                }
                return item
            }
            let swapped = isPad && swapCommandOption
            let option = action("Use Option shortcuts", "keyboard", selected: optionShortcuts && !swapped, enabled: !swapped) {
                optionShortcuts.toggle()
            }
            option.subtitle = swapped ? "Using swapped keys in Magic Keyboard" : "Send ⌥ Space and ⌥ Tab as Mac Command shortcuts"
            editing.append(UIMenu(title:"Shortcuts", image:UIImage(systemName:"command"), children:
                [UIMenu(options: .displayInline, children: shortcuts), UIMenu(options: .displayInline, children: [option])]))
            settings.append(action(curtain ? "Show Mac display" : "Cover Mac display",curtain ? "eye" : "eye.slash") { toggleCover() })
        }
        editing.append(action("Transfer files","folder") { files = true })
        if desktop {
            settings.append(action(sound ? "Mute Mac audio" : "Listen to Mac",sound ? "speaker.slash" : "speaker.wave.2") { toggleAudio() })
        }
        let hiddenTools = [QuickAction.fit, .trackpad, .keyboard].filter { !bar.actions.contains($0) && canShow($0) }
        for item in hiddenTools {
            let label = details(item, hidden: hidden.wrappedValue)
            settings.append(action(label.title, label.symbol, enabled: !link.switching) {
                perform(item, hidden: hidden)
            })
        }
        navigation.append(action("Customize Quick Bar", "slider.horizontal.3") { customizing = true })
        if isPad && link.canControl {
            let input = action("Magic Keyboard", "keyboard") { keyboardSettings = true }
            input.subtitle = macGestures ? "Mac gestures on" : "Gestures and shortcuts"
            navigation.append(input)
        }
        settings.append(action("Reset zoom","arrow.down.right.and.arrow.up.left") { reset += 1 })
        settings.append(action("Controls & gestures","questionmark.circle") { guide = true })
        let exit = action("Disconnect","power") { link.disconnect() }
        exit.attributes.insert(.destructive)
        var groups = [[UIMenuElement]]()
        if !navigation.isEmpty { groups.append(navigation) }
        groups += [editing,settings,[exit]]
        return groups.enumerated().map { index, items in
            UIMenu(title:index == 0 ? "\(link.hostName) • \(link.fps) fps" : "",options:.displayInline,children:items)
        }
    }

    @ViewBuilder private func appSwitcher(compact: Bool) -> some View {
        let available = link.canControl && !link.practicing && !link.apps.isEmpty
        let name = link.practicing ? "Practice" : link.needsPermission ? "Connected" :
            link.canControl ? (link.apps.first(where: { $0.active })?.name ?? link.hostName) : "View only"
        let status = HStack(spacing: 5) {
            Circle().fill(link.canControl ? glow : .orange).frame(width: 7, height: 7)
            if compact {
                Image(systemName:"square.grid.2x2").font(.body)
            } else {
                Text(name).font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                if available {
                    Image(systemName:"chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth:.infinity, minHeight:44, alignment:.leading)
        .contentShape(Rectangle())
        .foregroundStyle(.white)
        if available {
            status.accessibilityHidden(true).overlay {
                SessionMenu(activeMenu: $activeMenu, title:"Switch app",value:name,enabled:!link.switching,items:appItems)
            }
        } else {
            status
        }
    }

    private var activeMonitorIndex: Int? {
        link.monitors.firstIndex { $0.id == link.monitorID }
    }

    private func monitorDetails(_ monitor: DeskMonitor) -> String {
        let size = "\(monitor.width) × \(monitor.height) pt"
        return monitor.primary ? "Main · " + size : size
    }

    private func nextDisplay() {
        guard !link.switching, link.monitors.count > 1 else { return }
        let next = ((activeMonitorIndex ?? -1) + 1) % link.monitors.count
        link.selectMonitor(link.monitors[next].id)
    }

    private var displaySwitcher: some View {
        let index = link.showingTerminal ? nil : activeMonitorIndex
        let details = index.map { link.monitors[$0] }.map { $0.name + ", " + monitorDetails($0) } ?? "Terminal"
        return HStack(spacing: 3) {
            Image(systemName:"display").font(.system(size:15,weight:.medium))
            if let index { Text("\(index+1)").font(.caption.bold().monospacedDigit()) }
        }
        .foregroundStyle(glow)
        .frame(width:44,height:44)
        .accessibilityHidden(true)
        .overlay {
            SessionMenu(activeMenu: $activeMenu, title:"Switch display",value:details,
                        enabled:link.showingTerminal || !link.switching,items:displayItems)
        }
    }

    private func controls(_ hidden: Binding<Bool>, separateRow: Bool = false) -> some View {
        let items = bar.actions.filter(canShow)
        let icons = link.canControl && !link.practicing && !link.apps.isEmpty
        let inline = bar.pinApps && icons && !bar.collapsed
        let handle = icons && (bar.pinApps || (separateRow && bar.collapsed))
        return GeometryReader { geometry in
            let sizes = QuickBarWidths(width: geometry.size.width, preferences: bar,
                                       count: items.count + (link.practicing ? 1 : 0),
                                       inline: inline, handle: handle)
            HStack(spacing: 0) {
                if bar.showDisconnect {
                    Button { link.disconnect() } label: {
                        Image(systemName:"power").fontWeight(.bold)
                            .foregroundStyle(Color(red:1, green:0.49, blue:0.47))
                            .frame(width:44, height:44)
                    }.accessibilityLabel("Disconnect")
                }
                if sizes.title > 0 {
                    appSwitcher(compact: sizes.title < 80)
                        .frame(width: sizes.title)
                }
                if handle { appHandle }
                if inline {
                    appIcons
                        .frame(maxWidth: .infinity)
                        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
                } else {
                    Spacer(minLength: 0)
                }
                if sizes.actions > 0 {
                    if sizes.scrollActions {
                        ScrollView(.horizontal) { pinnedButtons(items, hidden: hidden) }
                            .scrollIndicators(.hidden)
                            .frame(width: sizes.actions)
                    } else {
                        pinnedButtons(items, hidden: hidden)
                    }
                }
                Image(systemName:"ellipsis.circle").frame(width:44,height:44).foregroundStyle(.white)
                    .accessibilityHidden(true)
                    .overlay {
                        SessionMenu(activeMenu: $activeMenu, title:"Session options") { sessionItems(hidden) }
                    }
            }
            .font(.system(size:18,weight:.medium))
            .padding(.horizontal, 6)
            .frame(height: 48)
        }
        .frame(height: 48)
    }

    private var appHandle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                bar.collapsed.toggle()
            }
        } label: {
            Image(systemName: bar.collapsed ? "chevron.right" : "chevron.left")
                .font(.system(size: 13, weight: .bold))
                .frame(width: 26, height: 30)
                .background(glow.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(bar.collapsed ? "Expand app icons" : "Collapse app icons")
    }

    private func pinnedButtons(_ items: [QuickAction], hidden: Binding<Bool>) -> some View {
        HStack(spacing: 0) {
            if link.practicing {
                Button { link.connect() } label: {
                    Image(systemName: "desktopcomputer").frame(width: 44, height: 44)
                }
                .accessibilityLabel(link.desktopReady ? "Open Mac" : "Setup")
            }
            ForEach(items) { item in
                if item == .display {
                    displaySwitcher
                } else {
                    let label = details(item, hidden: hidden.wrappedValue)
                    let selected = item == .trackpad && pad || item == .audio && sound || item == .cover && curtain
                    tool(label.symbol, label.title, selected: selected) { perform(item, hidden: hidden) }
                        .disabled(link.switching)
                }
            }
        }
    }

    private var guideView: some View {
        NavigationStack {
            List {
                Section("Display") {
                    Label("Tap the numbered display button to choose a monitor. You can also open Switch display in the session menu.", systemImage:"display")
                    Label("Choose Terminal in the display list to open a shell on the Mac. Switch back to a display without losing your shell. Closing Terminal or disconnecting ends it.", systemImage:"terminal")
                    Label("Tap the current app name or a Dock icon to bring its window to the selected display. PocketDesk fits it without entering full screen and restores moved windows when you disconnect.", systemImage:"macwindow")
                    Label("Tap to click. Double-tap to open. Hold and move to drag.", systemImage:"hand.tap")
                    Label("Tap with two fingers to right-click. Slide both fingers to scroll.", systemImage:"hand.draw")
                    Label("Pinch to zoom. Pan with one finger while zoomed.",systemImage:"plus.magnifyingglass")
                }
                Section("Keyboard & trackpad") {
                    if isPad {
                        Label("In the session menu, open Magic Keyboard to use sideways two-finger swipes for Mac desktops and double-tap Command for Mac Spotlight.", systemImage:"keyboard")
                    }
                    Label("Point at a Mac window and scroll with two fingers in either direction. A secondary click on the trackpad sends a right-click.", systemImage:"hand.draw")
                    Label("On iPad, connecting a keyboard hides the touch keys. Tap Keyboard to show them again. You can keep typing on the physical keyboard either way.", systemImage:"keyboard.fill")
                    Label("Click and drag with the trackpad, or hold Option and slide two fingers over the Mac desktop to drag without clicking. Lift both fingers to drop.", systemImage:"hand.draw")
                    Label("Hold Control and swipe horizontally with two fingers to change Mac desktops. This uses the Mac’s Control–arrow shortcuts. iPadOS handles its own multitasking gestures.", systemImage:"rectangle.on.rectangle")
                    Label("iPadOS uses ⌘ Space and ⌘ Tab for itself. With Use Option shortcuts enabled, press ⌥ Space for Mac Spotlight and ⌥ Tab to switch Mac apps. Add Shift to switch backward.", systemImage:"command")
                    Label("Slide over the keys to move the pointer. Tap the Mac display or the trackpad to click. Tap a modifier before the next key.", systemImage:"keyboard")
                    Label("Delete is at the top right. Hold it to keep deleting. Tap 123 for numbers and punctuation, then #+= for more symbols.", systemImage:"delete.left")
                    Label("Use the trackpad button for a larger touch surface. The keyboard button hides or returns the keys.", systemImage:"rectangle.and.hand.point.up.left")
                    Label("On iPhone Duo, fold halfway with the hinge horizontal to position the controls below the screen.",systemImage:"laptopcomputer")
                }
                Section("Session") {
                    Label("Open Compute from My Macs or the session menu. Turn on Allow Compute in PocketDesk Host to manage jobs without taking over the display.", systemImage:"cpu")
                    Label("Open Customize Quick Bar from the session menu to choose buttons and pin app icons. Tap the chevron to collapse or expand the icons.", systemImage:"slider.horizontal.3")
                    Label("Use the arrows to fit or restore the active Mac window. Open the menu for audio, shortcuts and text entry.", systemImage:"ellipsis.circle")
                    Label("System Action lets you lock your Mac or put it to sleep. Both actions end the session.",systemImage:"lock")
                    Label("Use Disconnect in the session menu or the red power button to end the connection.", systemImage:"power")
                }
                Section("If your Mac goes to sleep") {
                    Label("Keep your Mac online and plugged in with the lid open. The screen can turn off while your Mac stays awake.", systemImage:"powerplug")
                    Label("PocketDesk retries when the connection drops. If your Mac is asleep, wake it. After a restart, sign in on the Mac and check that PocketDesk Host is running.", systemImage:"arrow.clockwise")
                }
            }
            .navigationTitle("Controls & gestures").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { guide = false } }
        }
    }
}

private struct TextEntry: View {
    let send: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(alignment:.leading, spacing:12) {
                Text("Select a text field on your Mac first. Use the iPhone keyboard or its microphone to compose.")
                    .font(.footnote).foregroundStyle(.secondary)
                TextEditor(text:$text).font(.body.monospaced())
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($focused)
                if text.utf8.count > 65536 {
                    Text("Shorten the text to 64 KB or less.").foregroundStyle(.orange)
                }
            }
            .padding()
            .navigationTitle("Type on Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Type") { send(text); dismiss() }.disabled(text.isEmpty || text.utf8.count > 65536)
                }
            }
            .onAppear { focused = true }
        }
    }
}
