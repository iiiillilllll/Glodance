import Foundation

/// Pure state/persistence tests. Every state file is under the explicitly
/// supplied fixture directory; no real login inquiry or login-item API runs.
enum LoginFocusTests {
    static func run(directory: URL) -> [String: Bool] {
        var results: [String: Bool] = [:]
        let fixtures = directory.appendingPathComponent("login-focus-\(UUID().uuidString)")
        let first = LoginSessionIdentity(bootUUID: "boot-one", securitySessionID: 100)
        let second = LoginSessionIdentity(bootUUID: "boot-one", securitySessionID: 101)
        let third = LoginSessionIdentity(bootUUID: "boot-one", securitySessionID: 102)
        let rebooted = LoginSessionIdentity(bootUUID: "boot-two", securitySessionID: 101)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func fixture(_ name: String) -> LoginFocusController {
            LoginFocusController(storageURL: fixtures.appendingPathComponent("\(name)/login-focus.json"))
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000001 }
        func fails(_ expected: LoginFocusError, _ action: () throws -> Void) -> Bool {
            do { try action(); return false } catch let error as LoginFocusError { return error == expected } catch { return false }
        }
        func test(_ name: String, _ body: () throws -> Bool) {
            do { results[name] = try body() } catch { results[name] = false }
        }
        func armAndBegin(_ controller: LoginFocusController) throws {
            try controller.armForNextLogin(session: first, now: base, clock: 100)
            _ = try controller.begin(session: second, now: base.addingTimeInterval(100), clock: 200)
        }

        func legacy(_ controller: LoginFocusController, phase: String = "active", session: LoginSessionIdentity = second) throws {
            var json: [String: Any] = ["version": 1, "session": ["bootUUID": session.bootUUID, "securitySessionID": session.securitySessionID], "phase": phase]
            if phase == "active" {
                json["startedAt"] = base.timeIntervalSinceReferenceDate
                json["deadline"] = base.addingTimeInterval(1800).timeIntervalSinceReferenceDate
                json["startClock"] = 200.0
                json["deadlineClock"] = 2000.0
            }
            try FileManager.default.createDirectory(at: controller.storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json, options: .sortedKeys).write(to: controller.storageURL)
        }
        func stateJSON(_ controller: LoginFocusController) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: controller.storageURL)) as! [String: Any]
        }

        func versionTwo(_ controller: LoginFocusController, phase: String = "active") throws {
            try legacy(controller, phase: phase)
            var json = try stateJSON(controller)
            json["version"] = 2
            json["clockDomain"] = "awake"
            if phase == "active" { json["allocatedSeconds"] = 1800.0 }
            try JSONSerialization.data(withJSONObject: json, options: .sortedKeys).write(to: controller.storageURL)
        }

        test("login_focus_missing_state_does_not_start_or_write") {
            let c = fixture("missing")
            let configured = try c.isConfigured
            let request = try c.request(session: first, now: base, clock: 100)
            return !configured && request == nil && !FileManager.default.fileExists(atPath: c.storageURL.deletingLastPathComponent().path)
                && fails(.notArmed) { _ = try c.begin(session: first, now: base, clock: 100) }
        }
        test("login_focus_setup_skips_current_login") {
            let c = fixture("arm")
            try c.armForNextLogin(session: first, now: base, clock: 100)
            let configured = try c.isConfigured
            let request = try c.request(session: first, now: base.addingTimeInterval(1), clock: 101)
            let begin = try c.begin(session: first, now: base.addingTimeInterval(1), clock: 101)
            return configured && request == nil && begin == 0
        }
        test("login_focus_new_login_requests_thirty_minutes_without_consuming_it") {
            let c = fixture("pending")
            try c.armForNextLogin(session: first, now: base, clock: 100)
            let before = try Data(contentsOf: c.storageURL)
            let firstRequest = try c.request(session: second, now: base.addingTimeInterval(100), clock: 200)
            let laterRequest = try c.request(session: second, now: base.addingTimeInterval(900), clock: 1000)
            return try firstRequest == LoginFocusRequest(kind: .fresh, duration: 1800)
                && laterRequest == firstRequest && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_begin_and_relaunch_keep_original_deadline") {
            let c = fixture("restore")
            try armAndBegin(c)
            let before = try Data(contentsOf: c.storageURL)
            let again = LoginFocusController(storageURL: c.storageURL)
            let request = try again.request(session: second, now: base.addingTimeInterval(110), clock: 210)
            let seconds = try again.begin(session: second, now: base.addingTimeInterval(115), clock: 215)
            return try request?.kind == .resume && near(request?.duration ?? 0, 1790) && near(seconds, 1785)
                && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_subminute_restore_is_not_rounded_up") {
            let c = fixture("subminute")
            try armAndBegin(c)
            let request = try c.request(session: second, now: base.addingTimeInterval(1887.5), clock: 1987.5)
            return try request?.kind == .resume && near(request?.duration ?? 0, 12.5)
                && near(try c.begin(session: second, now: base.addingTimeInterval(1887.5), clock: 1987.5), 12.5)
        }
        test("login_focus_calendar_clock_changes_do_not_alter_remaining_time") {
            let c = fixture("clocks")
            try armAndBegin(c)
            let forward = try c.request(session: second, now: base.addingTimeInterval(86400), clock: 800)
            let backward = try c.request(session: second, now: base.addingTimeInterval(-86400), clock: 801)
            return near(forward?.duration ?? 0, 1200) && near(backward?.duration ?? 0, 1199)
        }
        test("login_focus_early_finish_and_rearm_cannot_clear_active_timer") {
            let c = fixture("early")
            try armAndBegin(c)
            let before = try Data(contentsOf: c.storageURL)
            let finished = try c.completeIfExpired(session: second, now: base.addingTimeInterval(101), clock: 201)
            let denied = fails(.activeSession) { try c.armForNextLogin(session: second, now: base.addingTimeInterval(101), clock: 201) }
            return try !finished && denied && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_expiry_is_persisted_and_never_restarts_same_login") {
            let c = fixture("expiry")
            try armAndBegin(c)
            let request = try c.request(session: second, now: base.addingTimeInterval(1900), clock: 2000)
            let again = LoginFocusController(storageURL: c.storageURL)
            let later = try again.request(session: second, now: base.addingTimeInterval(3000), clock: 3100)
            let nextLogin = try again.request(session: third, now: base.addingTimeInterval(3001), clock: 3101)
            return request == nil && later == nil && nextLogin == LoginFocusRequest(kind: .fresh, duration: 1800)
        }
        test("login_focus_explicit_completion_only_after_deadline") {
            let c = fixture("complete")
            try armAndBegin(c)
            let early = try c.completeIfExpired(session: second, now: base.addingTimeInterval(1899), clock: 1999)
            let done = try c.completeIfExpired(session: second, now: base.addingTimeInterval(1900), clock: 2000)
            let twice = try c.completeIfExpired(session: second, now: base.addingTimeInterval(1901), clock: 2001)
            return try !early && done && !twice && (try c.request(session: second, now: base.addingTimeInterval(1902), clock: 2002)) == nil
        }
        test("login_focus_new_login_and_reboot_start_full_duration") {
            let c = fixture("reboot")
            try armAndBegin(c)
            let relogin = try c.request(session: third, now: base.addingTimeInterval(110), clock: 210)
            let reboot = try c.request(session: rebooted, now: base.addingTimeInterval(120), clock: 5)
            let duration = try c.begin(session: rebooted, now: base.addingTimeInterval(120), clock: 5)
            return relogin == LoginFocusRequest(kind: .fresh, duration: 1800)
                && reboot == relogin && duration == 1800
        }
        test("login_focus_invalid_clock_does_not_mutate_state") {
            let c = fixture("bad-clock")
            try armAndBegin(c)
            let before = try Data(contentsOf: c.storageURL)
            let backward = fails(.invalidClock) { _ = try c.request(session: second, now: base, clock: 199) }
            let infinite = fails(.invalidClock) { _ = try c.request(session: second, now: base, clock: .infinity) }
            return try backward && infinite && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_legacy_preferences_and_statistics_remain_untouched") {
            let c = fixture("legacy")
            let parent = c.storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let prefs = parent.appendingPathComponent("preferences.json")
            let history = parent.appendingPathComponent("sessions.json")
            let prefsData = Data("{\"dailyGoalMinutes\":120,\"version\":1}".utf8)
            let historyData = Data("{\"records\":[],\"version\":1}".utf8)
            try prefsData.write(to: prefs); try historyData.write(to: history)
            let missing = try !c.isConfigured
            try c.armForNextLogin(session: first, now: base, clock: 100)
            return try missing && prefsData == (try Data(contentsOf: prefs)) && historyData == (try Data(contentsOf: history))
        }
        test("login_focus_corrupt_state_is_preserved") {
            let c = fixture("corrupt")
            try FileManager.default.createDirectory(at: c.storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let corrupt = Data("{unfinished".utf8)
            try corrupt.write(to: c.storageURL)
            let inspect = fails(.invalidState) { _ = try c.isConfigured }
            let request = fails(.invalidState) { _ = try c.request(session: second, now: base, clock: 100) }
            let arm = fails(.invalidState) { try c.armForNextLogin(session: first, now: base, clock: 100) }
            return try inspect && request && arm && corrupt == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_unknown_version_is_not_downgraded") {
            let c = fixture("version")
            try FileManager.default.createDirectory(at: c.storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let future = Data("{\"version\":5,\"newSchema\":true}".utf8)
            try future.write(to: c.storageURL)
            let request = fails(.unsupportedVersion) { _ = try c.request(session: second, now: base, clock: 100) }
            let arm = fails(.unsupportedVersion) { try c.armForNextLogin(session: first, now: base, clock: 100) }
            return try request && arm && future == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_inconsistent_deadline_is_rejected") {
            let c = fixture("invalid-deadline")
            try armAndBegin(c)
            var json = try JSONSerialization.jsonObject(with: Data(contentsOf: c.storageURL)) as! [String: Any]
            json["deadlineClock"] = 201
            let invalid = try JSONSerialization.data(withJSONObject: json)
            try invalid.write(to: c.storageURL)
            return try fails(.invalidState) { _ = try c.request(session: second, now: base, clock: 200) }
                && invalid == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_unreadable_path_is_not_treated_as_missing") {
            let c = fixture("directory-instead-of-state")
            try FileManager.default.createDirectory(at: c.storageURL, withIntermediateDirectories: true)
            return fails(.unreadableState) { _ = try c.isConfigured }
                && fails(.unreadableState) { try c.armForNextLogin(session: first, now: base, clock: 100) }
        }
        test("login_focus_write_failure_preserves_existing_state") {
            let c = fixture("write-failure")
            try c.armForNextLogin(session: first, now: base, clock: 100)
            let before = try Data(contentsOf: c.storageURL)
            let parent = c.storageURL.deletingLastPathComponent()
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
            let failed = fails(.saveFailed) { _ = try c.begin(session: second, now: base.addingTimeInterval(100), clock: 200) }
            return try failed && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_sleep_preserves_remaining_across_relaunch") {
            let c = fixture("sleep")
            try armAndBegin(c)
            let beforeSleep = try c.request(session: second, now: base.addingTimeInterval(700), clock: 800, legacyClock: 800)
            let before = try Data(contentsOf: c.storageURL)
            let again = LoginFocusController(storageURL: c.storageURL)
            let afterSleep = try again.request(session: second, now: base.addingTimeInterval(7900), clock: 800, legacyClock: 8000)
            let resumed = try again.begin(session: second, now: base.addingTimeInterval(7901), clock: 801, legacyClock: 8001)
            let notFinished = try !again.completeIfExpired(session: second, now: base.addingTimeInterval(7901), clock: 801, legacyClock: 8001)
            return try beforeSleep == LoginFocusRequest(kind: .resume, duration: 1200)
                && afterSleep == beforeSleep && near(resumed, 1199) && notFinished
                && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_legacy_migration_preserves_remaining_then_excludes_sleep") {
            let c = fixture("migration")
            try legacy(c)
            let before = try Data(contentsOf: c.storageURL)
            let configured = try c.isConfigured
            let inspectionDidNotWrite = try before == Data(contentsOf: c.storageURL)
            let migrated = try c.request(session: second, now: base.addingTimeInterval(600), clock: 300, legacyClock: 800)
            let json = try stateJSON(c)
            let saved = try Data(contentsOf: c.storageURL)
            let again = LoginFocusController(storageURL: c.storageURL)
            let slept = try again.request(session: second, now: base.addingTimeInterval(7800), clock: 300, legacyClock: 8000)
            let awake = try again.begin(session: second, now: base.addingTimeInterval(7805), clock: 305, legacyClock: 8005)
            return try configured && inspectionDidNotWrite && migrated == LoginFocusRequest(kind: .resume, duration: 1200)
                && slept == migrated && near(awake, 1195) && json["version"] as? Int == 4
                && json["clockDomain"] as? String == "awake" && near(json["allocatedSeconds"] as? Double ?? 0, 1200)
                && saved == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_legacy_migration_handles_short_awake_uptime_and_subminute_remaining") {
            let c = fixture("migration-short-uptime")
            try legacy(c)
            let seconds = try c.begin(session: second, now: base.addingTimeInterval(1787.5), clock: 5, legacyClock: 1987.5)
            let json = try stateJSON(c)
            let done = try c.completeIfExpired(session: second, now: base.addingTimeInterval(1800), clock: 17.5, legacyClock: 2000)
            return near(seconds, 12.5) && near(json["startClock"] as? Double ?? -1, 5)
                && near(json["allocatedSeconds"] as? Double ?? 0, 12.5) && done
        }
        test("login_focus_legacy_armed_and_completed_states_keep_same_login_settled") {
            for phase in ["armed", "completed"] {
                let c = fixture("migration-" + phase)
                try legacy(c, phase: phase)
                guard try c.request(session: second, now: base, clock: 5, legacyClock: 5000) == nil else { return false }
                guard try c.begin(session: second, now: base, clock: 5, legacyClock: 5000) == 0 else { return false }
                let json = try stateJSON(c)
                guard json["version"] as? Int == 4, json["phase"] as? String == phase,
                      json["clockDomain"] as? String == "awake", json["allocatedSeconds"] == nil else { return false }
                guard try c.request(session: third, now: base, clock: 5, legacyClock: 5000) == LoginFocusRequest(kind: .fresh, duration: 1800) else { return false }
            }
            return true
        }
        test("login_focus_expired_legacy_timer_is_completed_without_new_time") {
            for operation in ["request", "begin", "complete"] {
                let c = fixture("migration-expired-" + operation)
                try legacy(c)
                if operation == "request" {
                    guard try c.request(session: second, now: base, clock: 5, legacyClock: 2000) == nil else { return false }
                } else if operation == "begin" {
                    guard try c.begin(session: second, now: base, clock: 5, legacyClock: 2000) == 0 else { return false }
                } else {
                    guard try c.completeIfExpired(session: second, now: base, clock: 5, legacyClock: 2000) else { return false }
                }
                let json = try stateJSON(c)
                guard json["version"] as? Int == 4, json["phase"] as? String == "completed", json["allocatedSeconds"] == nil else { return false }
            }
            return true
        }
        test("login_focus_legacy_other_login_request_does_not_migrate_or_consume_time") {
            let c = fixture("migration-new-login")
            try legacy(c)
            let before = try Data(contentsOf: c.storageURL)
            let next = try c.request(session: third, now: base, clock: 5, legacyClock: 10)
            let reboot = try c.request(session: rebooted, now: base, clock: 5, legacyClock: 10)
            let unchanged = try before == Data(contentsOf: c.storageURL)
            let began = try c.begin(session: rebooted, now: base, clock: 5, legacyClock: 10)
            let json = try stateJSON(c)
            return next == LoginFocusRequest(kind: .fresh, duration: 1800) && reboot == next && unchanged && began == 1800
                && json["version"] as? Int == 4 && near(json["allocatedSeconds"] as? Double ?? 0, 1800)
        }
        test("login_focus_invalid_legacy_clock_preserves_original_state") {
            let c = fixture("migration-bad-clock")
            try legacy(c)
            let before = try Data(contentsOf: c.storageURL)
            let backward = fails(.invalidClock) { _ = try c.request(session: second, now: base, clock: 5, legacyClock: 199) }
            let invalid = fails(.invalidClock) { _ = try c.begin(session: second, now: base, clock: 5, legacyClock: .infinity) }
            let rearm = fails(.activeSession) { try c.armForNextLogin(session: second, now: base, clock: 5, legacyClock: 800) }
            return try backward && invalid && rearm && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_failed_migration_write_preserves_original_state") {
            let c = fixture("migration-write-failure")
            try legacy(c)
            let before = try Data(contentsOf: c.storageURL)
            let parent = c.storageURL.deletingLastPathComponent()
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
            let failed = fails(.saveFailed) { _ = try c.request(session: second, now: base, clock: 5, legacyClock: 800) }
            return try failed && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_clock_domain_is_validated") {
            let c = fixture("invalid-domain")
            try armAndBegin(c)
            var json = try stateJSON(c)
            json["clockDomain"] = "continuous"
            let invalid = try JSONSerialization.data(withJSONObject: json)
            try invalid.write(to: c.storageURL)
            return try fails(.invalidState) { _ = try c.request(session: second, now: base, clock: 200) }
                && invalid == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_missing_allocated_duration_is_rejected") {
            let c = fixture("missing-duration")
            try armAndBegin(c)
            var json = try stateJSON(c)
            json.removeValue(forKey: "allocatedSeconds")
            let invalid = try JSONSerialization.data(withJSONObject: json)
            try invalid.write(to: c.storageURL)
            return try fails(.invalidState) { _ = try c.request(session: second, now: base, clock: 200) }
                && invalid == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_persistent_pause_ignores_multiple_dark_wakes") {
            let c = fixture("dark-wakes")
            try armAndBegin(c)
            guard try c.setPaused(true, session: second, now: base.addingTimeInterval(700), clock: 800) else { return false }
            let before = try Data(contentsOf: c.storageURL)
            for awake in [900.0, 2500.0, 8000.0] {
                guard try c.setPaused(true, session: second, now: base.addingTimeInterval(awake), clock: awake) else { return false }
                guard try c.request(session: second, now: base.addingTimeInterval(awake), clock: awake) == LoginFocusRequest(kind: .resume, duration: 1200) else { return false }
                guard try !c.completeIfExpired(session: second, now: base.addingTimeInterval(awake), clock: awake) else { return false }
            }
            let denied = fails(.activeSession) { try c.armForNextLogin(session: second, now: base, clock: 8000) }
            return try denied && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_pause_query_is_readonly_and_specific_to_login") {
            let c = fixture("pause-query")
            guard try !c.isPaused(session: second) else { return false }
            guard !FileManager.default.fileExists(atPath: c.storageURL.path) else { return false }
            try versionTwo(c)
            let legacyData = try Data(contentsOf: c.storageURL)
            guard try !c.isPaused(session: second), try legacyData == Data(contentsOf: c.storageURL) else { return false }
            _ = try c.setPaused(true, session: second, now: base, clock: 800)
            let before = try Data(contentsOf: c.storageURL)
            let again = LoginFocusController(storageURL: c.storageURL)
            guard try again.isPaused(session: second), try !again.isPaused(session: third), try !again.isPaused(session: rebooted) else { return false }
            return try before == Data(contentsOf: c.storageURL)
        }
        test("login_focus_full_wake_resumes_remaining_once_without_reset") {
            let c = fixture("full-wake")
            try armAndBegin(c)
            _ = try c.setPaused(true, session: second, now: base, clock: 800)
            guard try c.setPaused(false, session: second, now: base.addingTimeInterval(7200), clock: 8000) else { return false }
            let afterResume = try Data(contentsOf: c.storageURL)
            let json = try stateJSON(c)
            guard json["pausedClock"] == nil, near(json["startClock"] as? Double ?? 0, 7400),
                  near(json["deadlineClock"] as? Double ?? 0, 9200), near(json["allocatedSeconds"] as? Double ?? 0, 1800) else { return false }
            guard try c.setPaused(false, session: second, now: base, clock: 8010) else { return false }
            let remaining = try c.begin(session: second, now: base, clock: 8010)
            return try near(remaining, 1190) && afterResume == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_paused_state_survives_relaunch_and_begin") {
            let c = fixture("paused-relaunch")
            try armAndBegin(c)
            _ = try c.setPaused(true, session: second, now: base, clock: 1987.5)
            let before = try Data(contentsOf: c.storageURL)
            let again = LoginFocusController(storageURL: c.storageURL)
            let request = try again.request(session: second, now: base.addingTimeInterval(86400), clock: 6000)
            let begin = try again.begin(session: second, now: base.addingTimeInterval(86400), clock: 6000)
            return try request == LoginFocusRequest(kind: .resume, duration: 12.5) && near(begin, 12.5)
                && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_new_login_does_not_inherit_previous_pause") {
            let c = fixture("paused-new-login")
            try armAndBegin(c)
            _ = try c.setPaused(true, session: second, now: base, clock: 800)
            let before = try Data(contentsOf: c.storageURL)
            let request = try c.request(session: third, now: base, clock: 900)
            let untouched = try before == Data(contentsOf: c.storageURL)
            let duration = try c.begin(session: third, now: base, clock: 900)
            let json = try stateJSON(c)
            return request == LoginFocusRequest(kind: .fresh, duration: 1800) && untouched && duration == 1800
                && json["pausedClock"] == nil && near(json["startClock"] as? Double ?? 0, 900)
        }
        test("login_focus_pause_does_not_arm_restart_or_change_another_login") {
            let c = fixture("pause-inactive")
            guard try !c.setPaused(true, session: first, now: base, clock: 100) else { return false }
            guard !FileManager.default.fileExists(atPath: c.storageURL.path) else { return false }
            try c.armForNextLogin(session: first, now: base, clock: 100)
            let armed = try Data(contentsOf: c.storageURL)
            guard try !c.setPaused(true, session: first, now: base, clock: 100) else { return false }
            guard try armed == Data(contentsOf: c.storageURL) else { return false }
            _ = try c.begin(session: second, now: base, clock: 200)
            let active = try Data(contentsOf: c.storageURL)
            guard try !c.setPaused(false, session: third, now: base, clock: 300) else { return false }
            guard try active == Data(contentsOf: c.storageURL) else { return false }
            _ = try c.completeIfExpired(session: second, now: base, clock: 2000)
            let complete = try Data(contentsOf: c.storageURL)
            guard try !c.setPaused(true, session: second, now: base, clock: 2000) else { return false }
            return try complete == Data(contentsOf: c.storageURL)
        }
        test("login_focus_pause_at_expiry_cannot_revive_timer") {
            for pause in [true, false] {
                let c = fixture("pause-expired-\(pause)")
                try armAndBegin(c)
                guard try !c.setPaused(pause, session: second, now: base, clock: 2000) else { return false }
                let json = try stateJSON(c)
                guard json["phase"] as? String == "completed", json["pausedClock"] == nil else { return false }
                guard try c.request(session: second, now: base, clock: 3000) == nil else { return false }
            }
            return true
        }
        test("login_focus_pause_migrates_v1_and_v2_without_losing_remaining") {
            for version in [1, 2] {
                let c = fixture("pause-migration-\(version)")
                if version == 1 { try legacy(c) } else { try versionTwo(c) }
                let awake = version == 1 ? 300.0 : 800.0
                guard try c.setPaused(true, session: second, now: base, clock: awake, legacyClock: 800) else { return false }
                let json = try stateJSON(c)
                guard json["version"] as? Int == 4, near(json["pausedClock"] as? Double ?? 0, awake) else { return false }
                guard try c.begin(session: second, now: base, clock: 8000, legacyClock: 9000) == 1200 else { return false }
                guard try c.setPaused(false, session: second, now: base, clock: 8000, legacyClock: 9000) else { return false }
                guard try c.begin(session: second, now: base, clock: 8010, legacyClock: 9010) == 1190 else { return false }
            }
            return true
        }
        test("login_focus_v2_migration_preserves_active_armed_and_completed_states") {
            for phase in ["active", "armed", "completed"] {
                let c = fixture("v2-migration-" + phase)
                try versionTwo(c, phase: phase)
                let before = try stateJSON(c)
                let request = try c.request(session: second, now: base, clock: 800, legacyClock: 9000)
                let after = try stateJSON(c)
                guard after["version"] as? Int == 4, after["phase"] as? String == phase, after["pausedClock"] == nil else { return false }
                if phase == "active" {
                    guard request == LoginFocusRequest(kind: .resume, duration: 1200),
                          after["startClock"] as? Double == before["startClock"] as? Double,
                          after["deadlineClock"] as? Double == before["deadlineClock"] as? Double else { return false }
                } else if request != nil { return false }
            }
            return true
        }
        test("login_focus_invalid_pause_anchor_preserves_file") {
            for pause in [199.0, 2000.0, 3000.0] {
                let c = fixture("invalid-pause-\(pause)")
                try armAndBegin(c)
                var json = try stateJSON(c)
                json["pausedClock"] = pause
                let invalid = try JSONSerialization.data(withJSONObject: json)
                try invalid.write(to: c.storageURL)
                guard fails(.invalidState, { _ = try c.request(session: second, now: base, clock: 8000) }) else { return false }
                guard try invalid == Data(contentsOf: c.storageURL) else { return false }
            }
            return true
        }
        test("login_focus_pause_rejects_backward_clock_without_mutation") {
            let c = fixture("paused-backward-clock")
            try armAndBegin(c)
            _ = try c.setPaused(true, session: second, now: base, clock: 800)
            let before = try Data(contentsOf: c.storageURL)
            let request = fails(.invalidClock) { _ = try c.request(session: second, now: base, clock: 799) }
            let resume = fails(.invalidClock) { _ = try c.setPaused(false, session: second, now: base, clock: 799) }
            return try request && resume && before == (try Data(contentsOf: c.storageURL))
        }
        test("login_focus_pause_and_resume_write_failure_preserve_original") {
            for resume in [false, true] {
                let c = fixture("pause-save-failure-\(resume)")
                try armAndBegin(c)
                if resume { _ = try c.setPaused(true, session: second, now: base, clock: 800) }
                let before = try Data(contentsOf: c.storageURL)
                let parent = c.storageURL.deletingLastPathComponent()
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
                let failed = fails(.saveFailed) { _ = try c.setPaused(!resume, session: second, now: base, clock: resume ? 8000 : 800) }
                guard failed, try before == Data(contentsOf: c.storageURL) else { return false }
            }
            return true
        }
        test("login_focus_multiple_pause_cycles_preserve_exact_elapsed_time") {
            let c = fixture("pause-cycles")
            try armAndBegin(c)
            _ = try c.setPaused(true, session: second, now: base, clock: 800)
            _ = try c.setPaused(false, session: second, now: base, clock: 2000)
            _ = try c.setPaused(true, session: second, now: base, clock: 2300)
            _ = try c.setPaused(false, session: second, now: base, clock: 8000)
            let remaining = try c.begin(session: second, now: base, clock: 8000)
            let early = try c.completeIfExpired(session: second, now: base, clock: 8899)
            let done = try c.completeIfExpired(session: second, now: base, clock: 8900)
            return near(remaining, 900) && !early && done
        }
        return results
    }
}
