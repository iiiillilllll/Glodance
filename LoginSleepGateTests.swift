import Foundation

/// Synthetic observations only: these tests never query hardware or change
/// display, sleep, login, or permission settings.
enum LoginSleepGateTests {
    static func run() -> [String: Bool] {
        var results: [String: Bool] = [:]
        let awake = LoginSleepSnapshot(lidClosed: false, displayAwake: true)
        let displayOff = LoginSleepSnapshot(lidClosed: false, displayAwake: false)
        let closed = LoginSleepSnapshot(lidClosed: true, displayAwake: false)
        let closedWithDisplay = LoginSleepSnapshot(lidClosed: true, displayAwake: true)
        let unknown = LoginSleepSnapshot(lidClosed: nil, displayAwake: nil)

        var idle = LoginSleepGate()
        results["login_sleep_gate_awake_idle_keeps_counting"] = !idle.update(snapshot: awake)
        results["login_sleep_gate_display_only_sleep_keeps_counting"] = !idle.update(.screensDidSleep, snapshot: displayOff)
        results["login_sleep_gate_display_only_wake_keeps_counting"] = !idle.update(.screensDidWake, snapshot: awake)

        var sleep = LoginSleepGate()
        let entered = sleep.update(.willSleep, snapshot: awake)
        let immediatePoll = sleep.update(snapshot: awake)
        results["login_sleep_gate_will_sleep_latches_before_hardware_changes"] = entered && immediatePoll
        results["login_sleep_gate_full_wake_resumes"] = !sleep.update(.didWake, snapshot: awake)

        var lid = LoginSleepGate()
        let lidClosed = lid.update(snapshot: closed)
        let darkWake = lid.update(.didWake, snapshot: closed)
        let repeatedDarkWake = lid.update(.didWake, snapshot: closedWithDisplay)
        let lidOpenDisplayOff = lid.update(snapshot: displayOff)
        results["login_sleep_gate_lid_closed_holds_across_dark_wakes"] = lidClosed && darkWake && repeatedDarkWake && lidOpenDisplayOff
        results["login_sleep_gate_lid_open_and_display_awake_resumes"] = !lid.update(snapshot: awake)

        var menuSleep = LoginSleepGate()
        _ = menuSleep.update(.willSleep, snapshot: awake)
        _ = menuSleep.update(snapshot: displayOff)
        results["login_sleep_gate_open_lid_dark_wake_stays_paused"] = menuSleep.update(.didWake, snapshot: displayOff)
        results["login_sleep_gate_display_wake_before_system_wake_resumes"] = !menuSleep.update(.screensDidWake, snapshot: awake)
        results["login_sleep_gate_late_wake_notification_does_not_repause"] = !menuSleep.update(.didWake, snapshot: awake)

        var repeatedSleep = LoginSleepGate()
        _ = repeatedSleep.update(.willSleep, snapshot: closed)
        _ = repeatedSleep.update(.didWake, snapshot: closed)
        _ = repeatedSleep.update(.willSleep, snapshot: closed)
        results["login_sleep_gate_repeated_sleep_and_dark_wake_stays_paused"] = repeatedSleep.update(.didWake, snapshot: closed)

        var missedWake = LoginSleepGate()
        _ = missedWake.update(.willSleep, snapshot: awake)
        _ = missedWake.update(snapshot: displayOff)
        results["login_sleep_gate_poll_recovers_missed_wake_notification"] = !missedWake.update(snapshot: awake)

        var unknownWake = LoginSleepGate()
        _ = unknownWake.update(.willSleep, snapshot: closed)
        let bothUnknown = unknownWake.update(.didWake, snapshot: unknown)
        let unknownLid = unknownWake.update(.screensDidWake, snapshot: LoginSleepSnapshot(lidClosed: nil, displayAwake: true))
        let unknownDisplay = unknownWake.update(snapshot: LoginSleepSnapshot(lidClosed: false, displayAwake: nil))
        results["login_sleep_gate_unknown_reads_never_clear_pause"] = bothUnknown && unknownLid && unknownDisplay
        results["login_sleep_gate_recovers_after_unknown_query"] = !unknownWake.update(snapshot: awake)

        var restored = LoginSleepGate(restoringPaused: true)
        let restoredUnknown = restored.update(snapshot: unknown)
        let restoredClosed = restored.update(.didWake, snapshot: closed)
        results["login_sleep_gate_restored_pause_survives_dark_wake"] = restoredUnknown && restoredClosed
        results["login_sleep_gate_restored_pause_resumes_when_user_returns"] = !restored.update(snapshot: awake)
        var restoredAtDesktop = LoginSleepGate(restoringPaused: true)
        results["login_sleep_gate_restored_open_awake_session_resumes_immediately"] = !restoredAtDesktop.update(snapshot: awake)

        var unknownWhileActive = LoginSleepGate()
        results["login_sleep_gate_unknown_read_does_not_invent_a_sleep"] = !unknownWhileActive.update(snapshot: unknown)
        return results
    }
}
