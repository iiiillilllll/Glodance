import AppKit

enum LoginSystemTermination: Equatable {
    case shutDown, restart, logOut

    var recordReason: String {
        switch self {
        case .shutDown: return "시스템 종료"
        case .restart: return "시스템 재시동"
        case .logOut: return "로그아웃"
        }
    }
}

/// An exception for the automatic login countdown only. A normal app quit,
/// an unspecified quit, and Quit All retain the existing cancellation policy.
/// The system supplies kAEQuitReason as an Apple-event attribute. Keep a
/// parameter fallback for older/synthetic callers, but never let a parameter
/// override an unrecognized or malformed attribute. Reject conflicting copies.
enum LoginTerminationPolicy {
    static func systemReason(
        loginFocusRunning: Bool,
        event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent
    ) -> LoginSystemTermination? {
        guard loginFocusRunning, let event,
              event.descriptorType == typeAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication) else {
            return nil
        }
        let attribute = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        let parameter = event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        let reason: OSType
        if let attribute {
            guard let code = reasonCode(attribute) else { return nil }
            if let parameter {
                guard reasonCode(parameter) == code else { return nil }
            }
            reason = code
        } else {
            guard let parameter, let code = reasonCode(parameter) else { return nil }
            reason = code
        }
        switch reason {
        case OSType(kAEShutDown), OSType(kAEShowShutdownDialog): return .shutDown
        case OSType(kAERestart), OSType(kAEShowRestartDialog): return .restart
        case OSType(kAEReallyLogOut), OSType(kAELogOut): return .logOut
        default: return nil
        }
    }

    /// Log only the routing metadata needed to diagnose an actual request.
    /// Never serialize the event itself: it may contain unrelated user data.
    static func diagnosticSummary(
        loginFocusRunning: Bool,
        event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent
    ) -> String {
        let prefix = "loginFocus=\(loginFocusRunning)"
        guard let event else { return "\(prefix) event=nil" }
        guard event.descriptorType == typeAppleEvent else {
            return "\(prefix) eventType=\(hex(event.descriptorType))"
        }
        func describe(_ descriptor: NSAppleEventDescriptor?) -> String {
            guard let descriptor else { return "nil" }
            let code = reasonCode(descriptor).map(hex) ?? "invalid"
            return "\(hex(descriptor.descriptorType)):\(code)"
        }
        let attribute = describe(event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)))
        let parameter = describe(event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)))
        return "\(prefix) event=\(hex(event.eventClass))/\(hex(event.eventID)) attribute=\(attribute) parameter=\(parameter)"
    }

    private static func reasonCode(_ descriptor: NSAppleEventDescriptor) -> OSType? {
        // Codes are four-byte scalars. Do not coerce arbitrary text, booleans,
        // lists, or malformed payloads into a system-termination permission.
        guard descriptor.data.count == MemoryLayout<UInt32>.size else { return nil }
        switch descriptor.descriptorType {
        case typeEnumerated: return descriptor.enumCodeValue
        case typeType: return descriptor.typeCodeValue
        case typeSInt32: return UInt32(bitPattern: descriptor.int32Value)
        default: return nil
        }
    }

    private static func hex(_ value: UInt32) -> String { String(format: "%08X", value) }
}
