import Foundation
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

/// A read-only view of whether the user-facing computer has returned from sleep.
/// nil means a query failed or its result could not be trusted; it never means
/// that a previously paused countdown may resume.
struct LoginSleepSnapshot: Equatable {
    let lidClosed: Bool?
    let displayAwake: Bool?

    static func current() -> LoginSleepSnapshot {
        LoginSleepSnapshot(lidClosed: readLidClosed(), displayAwake: readDisplayAwake())
    }

    private static func readLidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }

        // Read the property dictionary so an absent lid on desktop hardware can
        // be distinguished from a failed registry query. IOPM.h documents an
        // absent AppleClamshellState key as hardware without a clamshell.
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(root, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = properties?.takeRetainedValue() else { return nil }
        let values = properties as NSDictionary
        guard let value = values[kAppleClamshellStateKey] else { return false }
        guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func readDisplayAwake() -> Bool? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success,
              count > 0, count <= 128 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var returnedCount: UInt32 = 0
        guard CGGetOnlineDisplayList(count, &displays, &returnedCount) == .success,
              returnedCount > 0, returnedCount <= count else { return nil }
        // A connected external display is sufficient when the lid is open.
        // A closed lid independently holds the gate, even during DarkWake.
        return displays.prefix(Int(returnedCount)).contains { CGDisplayIsAsleep($0) == 0 }
    }
}

/// A pure latch for the automatic login countdown only. It owns no timer,
/// storage, notification observer, power assertion, or system setting.
///
/// Display-only sleep does not pause an active countdown. Actual system sleep
/// or a closed lid does. Resuming needs positive evidence that the lid is open
/// (or absent) and a display is awake, rather than a background didWake alone.
struct LoginSleepGate {
    enum Event { case poll, willSleep, didWake, screensDidWake, screensDidSleep }

    private(set) var isPaused: Bool
    private var restoringPaused: Bool
    private var sawUnavailableSurface = false
    private var receivedWakeSignal = false

    init(restoringPaused: Bool = false) {
        isPaused = restoringPaused
        self.restoringPaused = restoringPaused
    }

    /// Returns the current pause state. The caller persists transitions before
    /// advancing its timer; polling also catches lid changes without an event.
    @discardableResult
    mutating func update(_ event: Event = .poll, snapshot: LoginSleepSnapshot) -> Bool {
        if event == .willSleep {
            isPaused = true
            restoringPaused = false
            receivedWakeSignal = false
            sawUnavailableSurface = snapshot.lidClosed == true || snapshot.displayAwake == false
            // willSleep is delivered before the hardware finishes sleeping.
            // Do not immediately undo it because the snapshot still looks on.
            return true
        }

        if snapshot.lidClosed == true {
            isPaused = true
            sawUnavailableSurface = true
        }
        guard isPaused else { return false }

        if snapshot.displayAwake == false { sawUnavailableSurface = true }
        if event == .didWake || event == .screensDidWake { receivedWakeSignal = true }

        // Unknown observations and a dark/background wake cannot clear a pause.
        guard snapshot.lidClosed == false, snapshot.displayAwake == true else { return true }
        guard restoringPaused || receivedWakeSignal || sawUnavailableSurface else { return true }

        isPaused = false
        restoringPaused = false
        receivedWakeSignal = false
        sawUnavailableSurface = false
        return false
    }
}
