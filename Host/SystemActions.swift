import ApplicationServices
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio
import Foundation
import IOKit.pwr_mgt

/// Invoked only after the host has verified the paired, live control session.
/// No filenames, key codes, process names or command arguments come from the phone.
@MainActor
final class SystemActions {
    static let supported = ["lock","sleep","missionControl","showDesktop","spaceLeft","spaceRight","mute","volumeDown","volumeUp"]

    /// The client sends an explicit second confirmation only for Sleep.
    static func allowed(_ event: [String:Any], currentStream: String, canControl: Bool) -> String? {
        guard canControl, !currentStream.isEmpty, event["stream"] as? String == currentStream,
              let name = event["action"] as? String, supported.contains(name),
              name != "sleep" || event["confirmed"] as? Bool == true else { return nil }
        return name
    }

    func run(_ action: String, completion: @escaping (Bool,String) -> Void) {
        switch action {
        case "lock":
            shortcut(kVK_ANSI_Q, flags: [.maskControl,.maskCommand], name: "Lock Screen", completion)
        case "sleep":
            let port = IOPMFindPowerManagement(kIOMainPortDefault)
            guard port != 0 else { completion(false, "Power management is unavailable."); return }
            defer { IOServiceClose(port) }
            if IOPMSleepSystem(port) == kIOReturnSuccess {
                completion(true, "Sleep requested. Wake the Mac before reconnecting.")
            } else {
                completion(false, "macOS declined the sleep request.")
            }
        case "volumeDown", "volumeUp", "mute":
            changeAudio(action, completion)
        case "missionControl":
            shortcut(kVK_UpArrow, flags:[.maskControl,.maskSecondaryFn,.maskNumericPad],
                     name:"Mission Control", completion)
        case "spaceLeft", "spaceRight":
            let left = action == "spaceLeft"
            shortcut(left ? kVK_LeftArrow : kVK_RightArrow, flags:[.maskControl,.maskSecondaryFn,.maskNumericPad],
                     name:left ? "Move left a space" : "Move right a space", completion)
        case "showDesktop":
            shortcut(kVK_F11, flags:[.maskSecondaryFn], name:"Show Desktop", completion)
        default:
            completion(false, "Unknown Mac action.")
        }
    }

    /// Avoid sending a function key into the active app when the system
    /// shortcut has been disabled or moved to another key combination.
    private func registered(_ code: Int, flags: CGEventFlags) -> Bool {
        var result: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&result) == noErr,
              let keys = result?.takeRetainedValue() as? [[String:Any]] else { return false }
        let modifiers = Int(kEventKeyModifierFnMask) | (flags.contains(.maskControl) ? Int(controlKey) : 0)
        return keys.contains {
            $0[kHISymbolicHotKeyCode] as? Int == code &&
            $0[kHISymbolicHotKeyEnabled] as? Bool == true &&
            $0[kHISymbolicHotKeyModifiers] as? Int == modifiers
        }
    }

    private func shortcut(_ code: Int, flags: CGEventFlags, name: String,
                          _ completion: (Bool,String) -> Void) {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            completion(false, "Allow Accessibility for PocketDesk Host.")
            return
        }
        guard code == kVK_ANSI_Q || registered(code, flags:flags) else {
            completion(false, "Enable the standard \(name) shortcut in Mac Keyboard settings.")
            return
        }
        // Allocate the entire chord before posting so an allocation failure
        // cannot send only a partial shortcut or leave a modifier held.
        guard let source = CGEventSource(stateID:.privateState),
              let down = CGEvent(keyboardEventSource:source, virtualKey:CGKeyCode(code), keyDown:true),
              let up = CGEvent(keyboardEventSource:source, virtualKey:CGKeyCode(code), keyDown:false) else {
            completion(false, "Couldn’t prepare the \(name) shortcut.")
            return
        }
        down.flags = flags
        up.flags = flags
        var held: CGEventFlags = []
        var presses = [CGEvent](), releases = [CGEvent]()
        let modifiers: [(CGEventFlags,Int)] = [(.maskControl,kVK_Control),(.maskCommand,kVK_Command)]
        for (modifier,key) in modifiers where flags.contains(modifier) {
            guard let press = CGEvent(keyboardEventSource:source, virtualKey:CGKeyCode(key), keyDown:true),
                  let release = CGEvent(keyboardEventSource:source, virtualKey:CGKeyCode(key), keyDown:false) else {
                completion(false, "Couldn’t prepare the \(name) shortcut.")
                return
            }
            release.flags = held
            held.insert(modifier)
            press.flags = held
            presses.append(press)
            releases.append(release)
        }
        for press in presses { press.post(tap:.cghidEventTap) }
        down.post(tap:.cghidEventTap)
        up.post(tap:.cghidEventTap)
        for release in releases.reversed() { release.post(tap:.cghidEventTap) }
        // Quartz does not promise the target action was completed.
        completion(true, "\(name) shortcut sent.")
    }

    private func changeAudio(_ action: String, _ completion: (Bool,String) -> Void) {
        var route = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
                                               mScope:kAudioObjectPropertyScopeGlobal,
                                               mElement:kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var count = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&route,0,nil,&count,&device) == noErr,
              device != kAudioObjectUnknown else {
            completion(false, "No Mac audio output is available.")
            return
        }

        func writable(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress? {
            var address = AudioObjectPropertyAddress(mSelector:selector,mScope:kAudioDevicePropertyScopeOutput,
                                                     mElement:kAudioObjectPropertyElementMain)
            var canSet = DarwinBoolean(false)
            guard AudioObjectIsPropertySettable(device,&address,&canSet) == noErr, canSet.boolValue else { return nil }
            return address
        }

        if action == "mute" {
            var muted: UInt32 = 0
            count = UInt32(MemoryLayout<UInt32>.size)
            guard var address = writable(kAudioDevicePropertyMute),
                  AudioObjectGetPropertyData(device,&address,0,nil,&count,&muted) == noErr else {
                completion(false, "This output doesn’t support muting.")
                return
            }
            muted = muted == 0 ? 1 : 0
            guard AudioObjectSetPropertyData(device,&address,0,nil,count,&muted) == noErr else {
                completion(false, "The Mac couldn’t change mute.")
                return
            }
            completion(true, muted == 0 ? "Mac unmuted." : "Mac muted.")
            return
        }

        // The virtual main level preserves channel balance on multi-channel
        // devices. Never unmute the Mac implicitly when adjusting the level.
        var level: Float32 = 0
        count = UInt32(MemoryLayout<Float32>.size)
        guard var address = writable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume) ?? writable(kAudioDevicePropertyVolumeScalar),
              AudioObjectGetPropertyData(device,&address,0,nil,&count,&level) == noErr, level.isFinite else {
            completion(false, "This output uses its own volume control.")
            return
        }
        level = min(1,max(0,level + (action == "volumeUp" ? 1 : -1) / 16))
        guard AudioObjectSetPropertyData(device,&address,0,nil,count,&level) == noErr else {
            completion(false, "The Mac couldn’t change volume.")
            return
        }
        completion(true, "Mac volume \(Int((level * 100).rounded()))%")
    }
}
