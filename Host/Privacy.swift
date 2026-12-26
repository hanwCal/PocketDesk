import AppKit

/// Covers the desktop below the menu bar. The host remains visible and
/// accessible from the red LIVE item. No changes to brightness or lock state.
@MainActor
final class DisplayCover {
    private var windows: [NSPanel] = []
    func show(_ enabled: Bool) {
        for panel in windows { panel.orderOut(nil) }
        windows.removeAll()
        guard enabled else { return }
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect:screen.frame, styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.level = NSWindow.Level(rawValue:NSWindow.Level.mainMenu.rawValue-1)
            panel.isOpaque = true
            panel.hidesOnDeactivate = false
            panel.backgroundColor = NSColor(srgbRed:0.023,green:0.042,blue:0.06,alpha:1)
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
            let label = NSTextField(labelWithString:"PocketDesk  •  Device connected\nUse the red LIVE menu to stop sharing")
            label.font = .systemFont(ofSize:18,weight:.medium)
            label.textColor = .white
            label.alignment = .center
            label.frame = NSRect(x:0,y:screen.frame.height/2-40,width:screen.frame.width,height:80)
            panel.contentView?.addSubview(label)
            panel.setFrame(screen.frame,display:true)
            panel.orderFrontRegardless()
            windows.append(panel)
        }
    }
}
