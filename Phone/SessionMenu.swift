import SwiftUI
import UIKit

/// One UIKit button for the lifetime of each trigger. Updating the backing
/// provider only changes the *next* presentation, even while an app is opening.
struct SessionMenu: UIViewRepresentable {
    @Binding var activeMenu: String?
    let title: String
    var value = ""
    var enabled = true
    let items: @MainActor () -> [UIMenuElement]

    @MainActor final class Provider {
        var build: (@MainActor () -> [UIMenuElement])?
    }
    func makeCoordinator() -> Provider { Provider() }
    func makeUIView(context: Context) -> UIButton {
        let button = SessionMenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        let provider = context.coordinator
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak provider] complete in
                complete(provider?.build?() ?? [])
            }
        ])
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.build = items
        (button as? SessionMenuButton)?.visibility = { [title, menu = $activeMenu] shown in
            if shown { menu.wrappedValue = title }
            else if menu.wrappedValue == title { menu.wrappedValue = nil }
        }
        if button.accessibilityLabel != title { button.accessibilityLabel = title }
        if button.accessibilityValue != value { button.accessibilityValue = value }
        if button.isEnabled != enabled { button.isEnabled = enabled }
    }
    static func dismantleUIView(_ button: UIButton, coordinator: Provider) {
        coordinator.build = nil
        button.menu = nil
    }
}

/// While a local menu is open, arrow keys and Return belong to that menu.
private final class SessionMenuButton: UIButton {
    var visibility: ((Bool) -> Void)?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        visibility?(true)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        if let animator { animator.addCompletion { [visibility] in visibility?(false) } }
        else { visibility?(false) }
    }
}

/// Only the desktop observes the image stream. Video and throughput updates
/// must never invalidate the keyboard, toolbar or an open submenu.
@MainActor
final class DeskFrames: ObservableObject {
    @Published var image: UIImage?
}

struct FrameSurface: View {
    @ObservedObject var frames: DeskFrames
    let control: Bool
    let switching: Bool
    let reset: Int
    var macGestures = false
    let send: (RemoteEvent) -> Void
    var body: some View {
        if let image = frames.image {
            RemoteCanvas(image:image,control:control && !switching,reset:reset,macGestures:macGestures,send:send)
                .allowsHitTesting(!switching)
        } else if !switching {
            VStack(spacing:12) {
                ProgressView()
                Text("Waiting for the Mac display").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
