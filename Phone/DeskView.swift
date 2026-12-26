import SwiftUI
import UIKit

private let glow = Color(red: 0.48, green: 0.89, blue: 0.86)
private let graphite = Color(red: 0.062, green: 0.071, blue: 0.09)

struct DeskView: View {
    @ObservedObject var link: DeskLink
    @State private var pad = false
    @State private var hideDeck: Bool?
    @State private var compose = false
    @State private var guide = false
    @State private var files = false
    @State private var curtain = false
    @State private var confirmSleep = false
    @State private var sound = false
    @State private var reset = 0
    @Environment(\.scenePhase) private var lifecycle

    var body: some View {
        ZStack {
            graphite.ignoresSafeArea()
            if link.phase == "online" {
                GeometryReader { geo in
                    workspace(geo)
                }
            } else {
                welcome
            }
            if lifecycle != .active {
                graphite.ignoresSafeArea()
                Image(systemName: "lock.fill").foregroundStyle(glow).font(.largeTitle)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(link.phase == "online")
        .tint(glow)
        .onChange(of: link.needsPermission) { _, needed in if needed { curtain = false; sound = false } }
        .onChange(of: link.monitorID) { _, _ in reset += 1 }
        .onChange(of: link.phase) { _, phase in
            if phase != "online" {
                confirmSleep = false
                compose = false
                guide = false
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
        .sheet(isPresented: $compose) {
            TextEntry { text in link.send(["type":"text","text":text]) }
        }
        .sheet(isPresented: $guide) { guideView }
        .sheet(isPresented: $files) { ExchangeView(exchange:link.exchange) }
    }

    private var welcome: some View {
        let waiting = link.phase == "connecting"
        let unpaired = link.phase == "unpaired"
        let retry = link.phase == "error"
        let title = unpaired ? "Pair your Mac" : link.hostName.isEmpty ? "MacBook" : link.hostName
        return ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.connected.to.line.below").foregroundStyle(glow)
                    Text("PocketDesk").font(.headline)
                }
                .padding(.bottom, 36)
                ZStack {
                    RoundedRectangle(cornerRadius: 31)
                        .fill(LinearGradient(colors: [glow.opacity(0.25),glow.opacity(0.05)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius: 31).strokeBorder(glow.opacity(0.2)))
                    Image(systemName: unpaired ? "link" : "laptopcomputer")
                        .font(.system(size: 58, weight: .light)).foregroundStyle(glow)
                }
                .frame(width: 118, height: 108)
                .padding(.bottom, 26)
                Text(title).font(.system(.title, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(link.message.isEmpty ? (waiting ? "Connecting to your desktop…" : "See your Mac and control its apps.") : link.message)
                    .foregroundStyle(retry ? Color.orange : Color.secondary)
                    .font(.body).multilineTextAlignment(.center).padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    if waiting { link.disconnect() } else { link.connect() }
                } label: {
                    HStack(spacing: 10) {
                        if waiting {
                            ProgressView().tint(.black)
                            Text("Cancel")
                        } else {
                            Text(unpaired ? "Check pairing" : retry ? "Try again" : "Connect")
                            Image(systemName: "arrow.right")
                        }
                    }
                    .font(.headline).foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 54).background(glow, in: Capsule())
                }.buttonStyle(.plain).padding(.top, 30)
                Button { guide = true } label: {
                    Label("Controls & gestures", systemImage: "questionmark.circle")
                        .font(.subheadline).padding(14)
                }.foregroundStyle(.secondary)
            }
            .frame(maxWidth: 380)
            .padding(.horizontal, 26).padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(RadialGradient(colors: [glow.opacity(0.10),.clear],
                                   center: .init(x: 0.5, y: 0.32), startRadius: 0, endRadius: 320))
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
        let hidden = hideDeck ?? (h < 475 && fold == nil)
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
        .onChange(of: w > h) { _, _ in hideDeck = nil }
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
                FrameSurface(frames:link.video,control:link.canControl,switching:link.switching,reset:reset,send:link.send)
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
            controls(hidden)
            if height >= 254 { dock.disabled(link.switching) }
            TouchDeck(pad: pad, send: link.send)
                .allowsHitTesting(!link.switching)
                .disabled(link.switching)
                .padding(.horizontal, 5).padding(.bottom, 4)
        }
    }

    private var dock: some View {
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
                if link.apps.isEmpty {
                    Text(link.practicing ? "Practice only • Slide to move, tap to type" : "Slide on keys to move the pointer").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 48).scrollIndicators(.hidden).clipped()
    }

    private func tool(_ icon: String, _ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:icon).frame(width:43,height:44)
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
            let item = action("\(index+1) · \(monitor.name)","display", selected:monitor.id == link.monitorID) {
                link.selectMonitor(monitor.id)
            }
            item.subtitle = monitorDetails(monitor)
            return item
        }
        if link.monitors.count > 2 {
            items.append(action("Next display","arrow.right") { nextDisplay() })
        }
        return items
    }

    private func systemItems() -> [UIMenuElement] {
        let choices = [
            ("lock","Lock Screen","lock"),
            ("sleep","Sleep Mac","moon"),
            ("missionControl","Mission Control","rectangle.3.group"),
            ("showDesktop","Show Desktop","macwindow"),
            ("mute","Toggle Mute","speaker.slash"),
            ("volumeDown","Volume Down","speaker.minus"),
            ("volumeUp","Volume Up","speaker.plus")
        ]
        return choices.compactMap { id, label, symbol -> UIMenuElement? in
            guard link.systemActions.contains(id) else { return nil }
            let item = action(label,symbol) {
                guard link.canControl, !link.practicing, !link.switching else { return }
                if id == "sleep" { confirmSleep = true }
                else { link.send(["type":"system","action":id]) }
            }
            if id == "volumeUp" || id == "volumeDown" { item.attributes.insert(.keepsMenuPresented) }
            return item
        }
    }

    private func sessionItems() -> [UIMenuElement] {
        let desktop = !link.practicing && !link.needsPermission
        var navigation: [UIMenuElement] = []
        var editing: [UIMenuElement] = []
        var settings: [UIMenuElement] = []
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
            editing.append(UIMenu(title:"Shortcuts",image:UIImage(systemName:"command"),children: commands.map { label,key in
                action(label,"command") {
                    link.send(["type":"key","key":key,"mods":key == "escape" ? ["cmd","alt"] : ["cmd"]])
                }
            }))
            settings.append(action(curtain ? "Show Mac display" : "Cover Mac display",curtain ? "eye" : "eye.slash") {
                guard !link.switching else { return }
                curtain.toggle()
                link.send(["type":"cover","enabled":curtain])
            })
        }
        editing.append(action("Transfer files","folder") { files = true })
        if desktop {
            settings.append(action(sound ? "Mute Mac audio" : "Listen to Mac",sound ? "speaker.slash" : "speaker.wave.2") {
                sound.toggle()
                link.send(["type":"audio","enabled":sound])
            })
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

    @ViewBuilder private var appSwitcher: some View {
        let available = link.canControl && !link.practicing && !link.apps.isEmpty
        let name = link.practicing ? "Practice" : link.needsPermission ? "Connected" :
            link.canControl ? (link.apps.first(where: { $0.active })?.name ?? link.hostName) : "View only"
        let status = HStack(spacing: 5) {
            Circle().fill(link.canControl ? glow : .orange).frame(width: 7, height: 7)
            Text(name).font(.footnote.weight(.semibold)).lineLimit(1)
            if available {
                Image(systemName:"chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth:.infinity, minHeight:44, alignment:.leading)
        .contentShape(Rectangle())
        .foregroundStyle(.white)
        if available {
            status.accessibilityHidden(true).overlay {
                SessionMenu(title:"Switch app",value:name,enabled:!link.switching,items:appItems)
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
        let index = activeMonitorIndex
        let details = index.map { link.monitors[$0] }.map { $0.name + ", " + monitorDetails($0) } ?? ""
        return HStack(spacing: 3) {
            Image(systemName:"display").font(.system(size:15,weight:.medium))
            if let index { Text("\(index+1)").font(.caption.bold().monospacedDigit()) }
        }
        .foregroundStyle(glow)
        .frame(width:44,height:44)
        .accessibilityHidden(true)
        .overlay {
            SessionMenu(title:"Switch display",value:details,enabled:!link.switching,items:displayItems)
        }
    }

    private func controls(_ hidden: Binding<Bool>) -> some View {
        HStack(spacing: 0) {
            Button { link.disconnect() } label: {
                Image(systemName:"power").fontWeight(.bold)
                    .foregroundStyle(Color(red:1, green:0.49, blue:0.47))
                    .frame(width:44, height:44)
            }.accessibilityLabel("Disconnect")
            appSwitcher
            if !link.practicing && !link.needsPermission && link.monitors.count > 1 {
                displaySwitcher
            }
            if link.canControl {
                if link.practicing {
                    Button(link.desktopReady ? "Open Mac" : "Setup") { link.connect() }
                        .font(.footnote.bold()).padding(.horizontal,4)
                } else {
                    tool("arrow.up.left.and.arrow.down.right", "Fit or restore active window") {
                        reset += 1
                        link.send(["type":"fit"])
                    }.disabled(link.switching)
                }
                if !hidden.wrappedValue {
                    tool("rectangle.and.hand.point.up.left", "Trackpad", selected: pad) { pad.toggle() }
                }
                tool(hidden.wrappedValue || pad ? "keyboard" : "keyboard.chevron.compact.down",
                     hidden.wrappedValue || pad ? "Show keyboard" : "Hide keyboard") {
                    if pad {
                        pad = false
                        hidden.wrappedValue = false
                    } else { hidden.wrappedValue.toggle() }
                }
            }
            Image(systemName:"ellipsis.circle").frame(width:44,height:44).foregroundStyle(.white)
                .accessibilityHidden(true)
                .overlay { SessionMenu(title:"Session options",items:sessionItems) }
        }
        .font(.system(size:18,weight:.medium)).padding(.horizontal, 6)
        .frame(height: 46)
    }

    private var guideView: some View {
        NavigationStack {
            List {
                Section("Display") {
                    Label("Tap the numbered display button to choose a monitor. You can also open Switch display in the session menu.", systemImage:"display")
                    Label("Tap the current app name or a Dock icon to bring its window to the selected display. PocketDesk fits it without entering full screen and restores moved windows when you disconnect.", systemImage:"macwindow")
                    Label("Tap to click. Double-tap to open. Hold and move to drag.", systemImage:"hand.tap")
                    Label("Tap with two fingers to right-click. Slide both fingers to scroll.", systemImage:"hand.draw")
                    Label("Pinch to zoom. Pan with one finger while zoomed.",systemImage:"plus.magnifyingglass")
                }
                Section("Keyboard & trackpad") {
                    Label("Slide over keys to move the pointer, then tap Click. Tap modifiers before the next key.", systemImage:"keyboard")
                    Label("Use the trackpad button for a larger touch surface. The keyboard button hides or returns the keys.", systemImage:"rectangle.and.hand.point.up.left")
                    Label("On iPhone Duo, fold halfway with the hinge horizontal to position the controls below the screen.",systemImage:"laptopcomputer")
                }
                Section("Session") {
                    Label("Use the arrows to fit or restore the active Mac window. Open the menu for audio, shortcuts and text entry.", systemImage:"ellipsis.circle")
                    Label("System Action lets you lock your Mac or put it to sleep. Both actions end the session.",systemImage:"lock")
                    Label("Use the red power button to end the connection.", systemImage:"power")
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
