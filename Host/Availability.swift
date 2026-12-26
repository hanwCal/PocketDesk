import AppKit
import IOKit.ps
import IOKit.pwr_mgt

@MainActor
final class Availability {
    private var sleepHold: IOPMAssertionID = 0
    private var lastActivity: IOPMAssertionID = 0
    private var lastWake = Date.distantPast
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey:"availableOnAC") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey:"availableOnAC") }
    }
    var holding: Bool { sleepHold != 0 }

    // This affects idle system sleep only while running on external power.
    // Continue to honor display timeout, explicit sleep, lock and lid closure.
    func update(paused: Bool) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { release(); return }
        let ac = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? == kIOPSACPowerValue
        guard !paused, enabled, ac else { release(); return }
        if !holding {
            var assertion: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "PocketDesk availability on power" as CFString, &assertion) == kIOReturnSuccess {
                sleepHold = assertion
            }
        }
    }
    private func release() {
        if holding { IOPMAssertionRelease(sleepHold); sleepHold = 0 }
    }
    func signalRemoteUser() {
        guard Date().timeIntervalSince(lastWake) > 3 else { return }
        lastWake = Date()
        IOPMAssertionDeclareUserActivity("Paired PocketDesk user" as CFString,kIOPMUserActiveRemote,&lastActivity)
    }
}

struct Monitor: Equatable {
    let number: CGDirectDisplayID
    let id: String
    let name: String
    let frame: CGRect
    let primary: Bool
    let scale: CGFloat
    var descriptor: [String:Any] {
        ["id":id,"name":name,"width":Int(frame.width),"height":Int(frame.height),"primary":primary]
    }
    @MainActor static func connected() -> [Monitor] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  CGDisplayIsInMirrorSet(id) == 0 || CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            var key = String(id)
            if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                key = CFUUIDCreateString(nil,uuid) as String
            }
            return Monitor(number:id,id:key,name:screen.localizedName,frame:CGDisplayBounds(id),primary:id == CGMainDisplayID(),scale:screen.backingScaleFactor)
        }
    }
}
