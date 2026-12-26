import SwiftUI
import UIKit

/// One UIKit button for the lifetime of each trigger. Updating the backing
/// provider only changes the *next* presentation, even while an app is opening.
struct SessionMenu: UIViewRepresentable {
    let title: String
    var value = ""
    var enabled = true
    let items: @MainActor () -> [UIMenuElement]

    @MainActor final class Provider {
        var build: (@MainActor () -> [UIMenuElement])?
    }
    func makeCoordinator() -> Provider { Provider() }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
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
        if button.accessibilityLabel != title { button.accessibilityLabel = title }
        if button.accessibilityValue != value { button.accessibilityValue = value }
        if button.isEnabled != enabled { button.isEnabled = enabled }
    }
    static func dismantleUIView(_ button: UIButton, coordinator: Provider) {
        coordinator.build = nil
        button.menu = nil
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
    let send: (RemoteEvent) -> Void
    var body: some View {
        if let image = frames.image {
            RemoteCanvas(image:image,control:control && !switching,reset:reset,send:send)
                .allowsHitTesting(!switching)
        } else if !switching {
            VStack(spacing:12) {
                ProgressView()
                Text("Waiting for the Mac display").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
