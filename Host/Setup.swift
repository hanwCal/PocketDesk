import AppKit

@MainActor
final class SetupWindow: NSWindowController {
    private let screen = NSButton(title:"Screen Recording",target:nil,action:nil)
    private let control = NSButton(title:"Accessibility",target:nil,action:nil)
    init(host:HostDelegate) {
        let win = NSWindow(contentRect:NSRect(x:0,y:0,width:470,height:305),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        win.title = "PocketDesk Host"
        win.isReleasedWhenClosed = false
        super.init(window:win)
        screen.target = host; screen.action = #selector(HostDelegate.screen)
        control.target = host; control.action = #selector(HostDelegate.accessibility)
        let title = NSTextField(labelWithString:"Connect your iPhone or iPad")
        title.font = .systemFont(ofSize:23,weight:.bold)
        let copy = NSTextField(wrappingLabelWithString:"In both Mac privacy settings, turn on PocketDesk Host. Screen Recording shares the selected display. Accessibility lets the paired device use your keyboard and pointer.")
        copy.font = .systemFont(ofSize:14)
        let note = NSTextField(wrappingLabelWithString:"If asked, choose Quit & Reopen, then tap Connect on your device. You can pause access at any time from the menu bar.")
        note.textColor = .secondaryLabelColor
        let row = NSStackView(views:[screen,control])
        row.spacing = 10
        let stack = NSStackView(views:[title,copy,row,note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        win.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:win.contentView!.leadingAnchor,constant:30),
            stack.trailingAnchor.constraint(equalTo:win.contentView!.trailingAnchor,constant:-30),
            stack.centerYAnchor.constraint(equalTo:win.contentView!.centerYAnchor),
            copy.widthAnchor.constraint(equalTo:stack.widthAnchor),note.widthAnchor.constraint(equalTo:stack.widthAnchor)
        ])
        win.center()
        refresh()
    }
    required init?(coder:NSCoder) { nil }
    func refresh() {
        let video = CGPreflightScreenCaptureAccess(), input = AXIsProcessTrusted()
        screen.title = video ? "✓ Screen Recording" : "1. Screen Recording"
        control.title = input ? "✓ Accessibility" : "2. Accessibility"
        if video && input { window?.orderOut(nil) }
    }
}
