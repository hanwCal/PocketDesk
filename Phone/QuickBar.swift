import Foundation

/// Only action identifiers are saved. A host still decides which actions
/// are available, and a saved preference can never supply a command payload.
enum QuickAction: String, CaseIterable, Identifiable {
    case display, fit, trackpad, keyboard
    case lock, sleep, missionControl, showDesktop, spaceLeft, spaceRight, mute, volumeDown, volumeUp
    case compose, files, audio, cover, resetZoom, spotlight, copy, paste, undo

    var id: String { rawValue }
    static let system: [Self] = [.lock, .sleep, .missionControl, .showDesktop, .spaceLeft, .spaceRight, .mute, .volumeDown, .volumeUp]
    static let standard: [Self] = [.display, .fit, .trackpad, .keyboard]

    var label: (title: String, symbol: String) {
        switch self {
        case .display: return ("Switch display", "display")
        case .fit: return ("Fit window", "arrow.up.left.and.arrow.down.right")
        case .trackpad: return ("Trackpad", "rectangle.and.hand.point.up.left")
        case .keyboard: return ("Keyboard", "keyboard")
        case .lock: return ("Lock Screen", "lock")
        case .sleep: return ("Sleep Mac", "moon")
        case .missionControl: return ("Mission Control", "rectangle.3.group")
        case .showDesktop: return ("Show Desktop", "macwindow")
        case .spaceLeft: return ("Previous desktop", "arrow.left.square")
        case .spaceRight: return ("Next desktop", "arrow.right.square")
        case .mute: return ("Toggle Mute", "speaker.slash")
        case .volumeDown: return ("Volume Down", "speaker.minus")
        case .volumeUp: return ("Volume Up", "speaker.plus")
        case .compose: return ("Type or dictate", "mic")
        case .files: return ("Transfer files", "folder")
        case .audio: return ("Listen to Mac", "speaker.wave.2")
        case .cover: return ("Cover Mac display", "eye.slash")
        case .resetZoom: return ("Reset zoom", "arrow.down.right.and.arrow.up.left")
        case .spotlight: return ("Spotlight", "magnifyingglass")
        case .copy: return ("Copy", "doc.on.doc")
        case .paste: return ("Paste", "doc.on.clipboard")
        case .undo: return ("Undo", "arrow.uturn.backward")
        }
    }
}

struct QuickBarPreferences: RawRepresentable, Equatable {
    var pinApps: Bool
    var collapsed = false
    var showDisconnect = true
    var showCurrentApp = true
    var actions = QuickAction.standard

    init(pinApps: Bool) { self.pinApps = pinApps }

    // Keep an intentionally empty action list distinct from first launch.
    init?(rawValue: String) {
        let parts = rawValue.components(separatedBy: ",")
        guard parts.count >= 5, parts[0] == "v1",
              let pin = Bool(parts[1]), let closed = Bool(parts[2]),
              let disconnect = Bool(parts[3]), let app = Bool(parts[4]) else { return nil }
        pinApps = pin
        collapsed = closed
        showDisconnect = disconnect
        showCurrentApp = app
        var seen = Set<QuickAction>()
        actions = parts.dropFirst(5).compactMap(QuickAction.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    var rawValue: String {
        let flags = [pinApps, collapsed, showDisconnect, showCurrentApp].map { String($0) }
        return (["v1"] + flags + actions.map(\.rawValue)).joined(separator: ",")
    }
}

/// Reserve the menu and a reachable app handle even in split view. When
/// space is tight, only the pinned actions and app icons scroll horizontally.
struct QuickBarWidths {
    let title: CGFloat
    let actions: CGFloat
    let scrollActions: Bool

    init(width: CGFloat, preferences: QuickBarPreferences, count: Int, inline: Bool, handle: Bool) {
        let available = max(0, width.rounded(.down) - 12 - 44 - (preferences.showDisconnect ? 44 : 0) - (handle ? 44 : 0))
        let requested = CGFloat(count) * 44
        let iconSpace: CGFloat = inline ? min(132, max(48, (available * 0.32).rounded())) : 0
        let titleRoom = available - iconSpace - min(requested, 132)
        let ideal = min(176, max(44, available - iconSpace - requested))
        title = preferences.showCurrentApp && titleRoom >= 44 ? ideal : 0
        actions = min(requested, max(0, available - title - iconSpace))
        scrollActions = requested > actions
    }
}
