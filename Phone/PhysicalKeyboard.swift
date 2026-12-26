import Combine
import GameController
import UIKit

/// Track presence only. Actual key presses stay scoped to SessionKeyboard.
@MainActor
final class PhysicalKeyboard: ObservableObject {
    @Published private(set) var connected = false
    private var observation: AnyCancellable?

    init() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let center = NotificationCenter.default
        observation = center.publisher(for: .GCKeyboardDidConnect)
            .merge(with: center.publisher(for: .GCKeyboardDidDisconnect))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        let attached = UIDevice.current.userInterfaceIdiom == .pad && GCKeyboard.coalesced != nil
        if connected != attached { connected = attached }
    }
}
