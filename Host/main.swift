import AppKit
import ApplicationServices

TerminalProcess.runChildIfNeeded()

@MainActor
final class HostDelegate: NSObject, NSApplicationDelegate {
    private let tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var server: DeskServer?
    private var info = ""
    private var paused = UserDefaults.standard.bool(forKey:"isPaused")
    private let power = Availability()
    private var setup: SetupWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            server = try DeskServer(power:power) { [weak self] in self?.update() }
            server?.paused = paused
            if CommandLine.arguments.contains("--enable-terminal") { server?.terminalEnabled = true }
            info = "Ready for a paired device"
        } catch { info = "Unable to start. Check pairing and port." }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self,selector:#selector(beforeSleep),name:NSWorkspace.willSleepNotification,object:nil)
        center.addObserver(self,selector:#selector(afterWake),name:NSWorkspace.didWakeNotification,object:nil)
        center.addObserver(self, selector:#selector(beforeSleep), name:NSWorkspace.sessionDidResignActiveNotification, object:nil)
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        if (!CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted()) && !paused {
            setup = SetupWindow(host:self)
            setup?.showWindow(nil)
            NSApp.activate(ignoringOtherApps:true)
        }
    }
    @objc private func beforeSleep() { server?.dropConnections() }
    @objc private func afterWake() {
        update()
        server?.refreshAfterWake()
    }
    func applicationWillTerminate(_ notification: Notification) { server?.paused = true }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if !flag { setup?.showWindow(nil) }
        return true
    }
    private var last = ""
    func update() {
        let capture = CGPreflightScreenCaptureAccess(), control = AXIsProcessTrusted()
        power.update(paused:paused)
        let active = server?.active ?? false
        let terminal = server?.terminalActive == true
        let status = paused ? "Access paused" : terminal ? "Terminal connected" : (active ? "Device connected" : info)
        let line = "\(status) • Display \(capture ? "on" : "off") • Control \(control ? "on" : "off")"
        let detail = line + (power.holding ? " • Awake on power" : "")
        guard detail != last else { return }
        last = detail
        setup?.refresh()
        try? detail.write(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PocketDesk/status.txt"), atomically:true,encoding:.utf8)
        tray.button?.image = NSImage(systemSymbolName: terminal ? "terminal" : active ? "record.circle.fill" : "display", accessibilityDescription: "PocketDesk")
        tray.button?.contentTintColor = active ? .systemRed : nil
        tray.button?.title = active ? " LIVE" : (capture && control ? "" : " !")
        tray.button?.toolTip = line
        let menu = NSMenu()
        func item(_ title:String, _ action:Selector? = nil) {
            let entry = menu.addItem(withTitle:title, action:action, keyEquivalent:"")
            entry.target = self
        }
        item("PocketDesk  ·  " + status)
        menu.addItem(.separator())
        item(paused ? "Resume access" : active ? "Disconnect and pause" : "Pause access", #selector(toggle))
        item("Allow Terminal", #selector(toggleTerminal))
        menu.items.last?.state = server?.terminalEnabled == true ? .on : .off
        item("Stay reachable on power", #selector(togglePower))
        menu.items.last?.state = power.enabled ? .on : .off
        item((capture ? "✓  " : "Allow ") + "Screen Recording", #selector(screen))
        item((control ? "✓  " : "Allow ") + "Accessibility", #selector(accessibility))
        menu.addItem(.separator())
        item("Quit PocketDesk Host", #selector(quit))
        tray.menu = menu
    }
    @objc private func toggleTerminal() {
        guard let server else { return }
        server.terminalEnabled.toggle()
        last = ""
        update()
    }
    @objc private func togglePower() {
        power.enabled.toggle()
        last = ""
        update()
    }
    @objc private func toggle() {
        paused.toggle()
        UserDefaults.standard.set(paused,forKey:"isPaused")
        server?.paused = paused
        update()
    }
    @objc func screen() {
        _ = CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    @objc func accessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
MainActor.assumeIsolated {
let app = NSApplication.shared
let delegate = HostDelegate()
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
}
