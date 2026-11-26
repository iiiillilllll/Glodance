import AppKit

/// An isolated QA check of Cocoa's installed quit handler and currentAppleEvent.
/// Call only from QARunner, on the main thread, after NSApplication is running.
/// This does not replace an Apple-event handler or send an event anywhere:
/// InvokeAEEventHandlerUPP invokes the Cocoa handler already registered here.
enum LoginTerminationDispatchTests {
    private final class CancellingDelegate: NSObject, NSApplicationDelegate {
        var automaticLogin = true
        var calls = 0
        var lastReason: LoginSystemTermination?
        var sawQuitEvent = false
        var sawIntegerAttribute = false
        var parameterWasAbsent = false

        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            calls += 1
            let event = NSAppleEventManager.shared().currentAppleEvent
            sawQuitEvent = event?.eventClass == AEEventClass(kCoreEventClass)
                && event?.eventID == AEEventID(kAEQuitApplication)
            sawIntegerAttribute = event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.descriptorType == typeSInt32
            parameterWasAbsent = event?.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil
            // Exercise the default argument, exactly as the production delegate
            // does, instead of injecting the constructed event into the policy.
            lastReason = LoginTerminationPolicy.systemReason(loginFocusRunning: automaticLogin)
            // Regardless of what the policy says, the test must never quit.
            return .terminateCancel
        }
    }

    static func run() -> [String: Bool] {
        guard Thread.isMainThread, let application = NSApp, application.isRunning,
              application.activationPolicy() == .accessory,
              CommandLine.arguments.contains("--qa-dir") else {
            return ["login_termination_dispatch_isolated_qa_required": false]
        }
        var results: [String: Bool] = ["login_termination_dispatch_isolated_qa_required": true]
        // Use Cocoa's existing registration context rather than fabricating a
        // pointer or installing a replacement handler just for the test.
        var registeredHandler: AEEventHandlerUPP?
        var registeredRefCon: UnsafeMutableRawPointer?
        let lookup = AEGetEventHandler(AEEventClass(kCoreEventClass), AEEventID(kAEQuitApplication),
                                       &registeredHandler, &registeredRefCon, false)
        guard lookup == noErr, let registeredHandler else {
            results["login_termination_dispatch_cocoa_handler_installed"] = false
            return results
        }
        results["login_termination_dispatch_cocoa_handler_installed"] = true
        let originalDelegate = application.delegate
        let fixture = CancellingDelegate()
        application.delegate = fixture
        defer { application.delegate = originalDelegate }

        let cases: [(String, OSType?, Bool, LoginSystemTermination?)] = [
            ("shutdown", OSType(kAEShowShutdownDialog), true, .shutDown),
            ("restart", OSType(kAEShowRestartDialog), true, .restart),
            ("logout", OSType(kAELogOut), true, .logOut),
            ("normal_quit", nil, true, nil),
            ("manual_timer", OSType(kAEShowShutdownDialog), false, nil)
        ]
        for (name, code, automatic, expected) in cases {
            fixture.automaticLogin = automatic
            let before = fixture.calls
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                              eventID: AEEventID(kAEQuitApplication),
                                              targetDescriptor: nil,
                                              returnID: AEReturnID(kAutoGenerateReturnID),
                                              transactionID: AETransactionID(kAnyTransactionID))
            if let code {
                event.setAttribute(NSAppleEventDescriptor(int32: Int32(bitPattern: code)),
                                   forKeyword: AEKeyword(kAEQuitReason))
            }
            guard let rawEvent = event.aeDesc else {
                results["login_termination_dispatch_\(name)"] = false
                continue
            }
            var rawReply = AppleEvent(descriptorType: typeNull, dataHandle: nil)
            // Cocoa legitimately registers this callback with a nil refcon.
            // Invoke that original callback with its exact context; do not
            // fabricate a non-null pointer for Foundation's annotated API.
            let status = InvokeAEEventHandlerUPP(rawEvent, &rawReply, registeredRefCon, registeredHandler)
            AEDisposeDesc(&rawReply)
            // Cancellation may be encoded in the reply or returned directly.
            // In either case, prove Cocoa called our cancelling delegate once.
            results["login_termination_dispatch_\(name)"] = (status == noErr || status == userCanceledErr)
                && fixture.calls == before + 1
                && fixture.sawQuitEvent
                && fixture.lastReason == expected
                && fixture.parameterWasAbsent
                && (code == nil || fixture.sawIntegerAttribute)
                && application.isRunning
        }
        results["login_termination_dispatch_never_terminated"] = fixture.calls == cases.count && application.isRunning
        return results
    }
}
