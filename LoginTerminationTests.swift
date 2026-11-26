import AppKit

/// Constructed Apple events only: no event is sent and no app or login ends.
enum LoginTerminationTests {
    static func run() -> [String: Bool] {
        var results: [String: Bool] = [:]
        func event(attribute: NSAppleEventDescriptor? = nil,
                   parameter: NSAppleEventDescriptor? = nil,
                   eventClass: AEEventClass = AEEventClass(kCoreEventClass),
                   eventID: AEEventID = AEEventID(kAEQuitApplication)) -> NSAppleEventDescriptor {
            let value = NSAppleEventDescriptor(eventClass: eventClass, eventID: eventID,
                                              targetDescriptor: nil,
                                              returnID: AEReturnID(kAutoGenerateReturnID),
                                              transactionID: AETransactionID(kAnyTransactionID))
            if let attribute { value.setAttribute(attribute, forKeyword: AEKeyword(kAEQuitReason)) }
            if let parameter { value.setParam(parameter, forKeyword: AEKeyword(kAEQuitReason)) }
            return value
        }
        func accepted(_ value: NSAppleEventDescriptor?, running: Bool = true) -> LoginSystemTermination? {
            LoginTerminationPolicy.systemReason(loginFocusRunning: running, event: value)
        }
        func integer(_ code: OSType) -> NSAppleEventDescriptor {
            NSAppleEventDescriptor(int32: Int32(bitPattern: code))
        }
        let cases: [(String, OSType, LoginSystemTermination)] = [
            ("shutdown", OSType(kAEShutDown), .shutDown),
            ("shutdown_dialog", OSType(kAEShowShutdownDialog), .shutDown),
            ("restart", OSType(kAERestart), .restart),
            ("restart_dialog", OSType(kAEShowRestartDialog), .restart),
            ("logout", OSType(kAELogOut), .logOut),
            ("really_logout", OSType(kAEReallyLogOut), .logOut)
        ]
        for (name, code, expected) in cases {
            // macOS-style attribute and integer payload: this was absent from
            // the original tests, which only reproduced the parameter reader.
            let systemEvent = event(attribute: integer(code))
            results["login_termination_attribute_int32_\(name)"] = accepted(systemEvent) == expected
            results["login_termination_attribute_is_not_parameter_\(name)"] = systemEvent.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil
            results["login_termination_manual_policy_unchanged_for_\(name)"] = accepted(systemEvent, running: false) == nil
            results["login_termination_attribute_enum_\(name)"] = accepted(event(attribute: NSAppleEventDescriptor(enumCode: code))) == expected
            results["login_termination_attribute_type_\(name)"] = accepted(event(attribute: NSAppleEventDescriptor(typeCode: code))) == expected
            results["login_termination_parameter_fallback_\(name)"] = accepted(event(parameter: NSAppleEventDescriptor(enumCode: code))) == expected
        }
        results["login_termination_normal_quit_has_no_exception"] = accepted(event()) == nil
        results["login_termination_nil_event_has_no_exception"] = accepted(nil) == nil
        results["login_termination_quit_all_has_no_exception"] = accepted(event(attribute: integer(OSType(kAEQuitAll)))) == nil
        results["login_termination_unknown_reason_has_no_exception"] = accepted(event(attribute: integer(0x3F3F3F3F))) == nil
        results["login_termination_wrong_event_class_has_no_exception"] = accepted(event(attribute: integer(OSType(kAEShutDown)), eventClass: 0x3F3F3F3F)) == nil
        results["login_termination_wrong_event_id_has_no_exception"] = accepted(event(attribute: integer(OSType(kAEShutDown)), eventID: AEEventID(kAEOpenApplication))) == nil
        results["login_termination_non_event_has_no_exception"] = accepted(NSAppleEventDescriptor(string: "shut")) == nil
        results["login_termination_text_reason_has_no_exception"] = accepted(event(attribute: NSAppleEventDescriptor(string: "shut"))) == nil
        results["login_termination_boolean_reason_has_no_exception"] = accepted(event(attribute: NSAppleEventDescriptor(boolean: true))) == nil
        results["login_termination_negative_integer_has_no_exception"] = accepted(event(attribute: NSAppleEventDescriptor(int32: -1))) == nil
        results["login_termination_unknown_attribute_cannot_fall_back"] = accepted(event(attribute: integer(0x3F3F3F3F), parameter: integer(OSType(kAEShutDown)))) == nil
        results["login_termination_bad_attribute_cannot_fall_back"] = accepted(event(attribute: NSAppleEventDescriptor(string: "shut"), parameter: integer(OSType(kAEShutDown)))) == nil
        results["login_termination_conflicting_reasons_have_no_exception"] = accepted(event(attribute: integer(OSType(kAEShutDown)), parameter: integer(OSType(kAERestart)))) == nil
        results["login_termination_matching_reasons_are_accepted"] = accepted(event(attribute: integer(OSType(kAEShutDown)), parameter: NSAppleEventDescriptor(enumCode: OSType(kAEShutDown)))) == .shutDown
        results["login_termination_malformed_parameter_conflict_is_rejected"] = accepted(event(attribute: integer(OSType(kAEShutDown)), parameter: NSAppleEventDescriptor(string: "shut"))) == nil
        let shortPayload = NSAppleEventDescriptor(descriptorType: typeSInt32, data: Data([0x73, 0x68]))
        results["login_termination_short_scalar_is_rejected"] = shortPayload != nil && accepted(event(attribute: shortPayload)) == nil
        let sensitiveText = "PRIVATE_DOCUMENT_TITLE_NOT_FOR_LOGS"
        let diagnostic = LoginTerminationPolicy.diagnosticSummary(loginFocusRunning: true, event: event(attribute: NSAppleEventDescriptor(string: sensitiveText)))
        results["login_termination_diagnostics_omit_event_content"] = !diagnostic.contains(sensitiveText) && diagnostic.contains("invalid")
        results["login_termination_records_distinct_system_reasons"] = Set(cases.map { $0.2.recordReason }).count == 3
        return results
    }
}
