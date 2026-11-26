import Foundation

/// Deterministic activity samples; no accessibility permission, foreground app
/// manipulation, system clock changes, or access to the user's history.
enum AutomaticRecordingTests {
    static func run(directory: URL) -> [String: Bool] {
        var results: [String: Bool] = [:]
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let fixtureDirectory = directory.appendingPathComponent("automatic-recording-\(UUID().uuidString)")
        func fixture(_ name: String) -> (SessionStore, AutomaticRecordingEngine) {
            let store = SessionStore(storageURL: fixtureDirectory.appendingPathComponent("\(name).json"))
            return (store, AutomaticRecordingEngine(store: store))
        }
        func sample(_ engine: AutomaticRecordingEngine, _ time: Double, front: Bool = true,
                    idle: Double = 0, suspended: Bool = false, focus: Bool = false, wall: Date? = nil) {
            engine.update(isTargetAppFrontmost: front, idleSeconds: idle, isSuspended: suspended,
                          focusSessionRunning: focus, now: wall ?? base.addingTimeInterval(time), clock: time)
        }
        func total(_ store: SessionStore) -> Double { store.records.reduce(0) { $0 + $1.blockedSeconds } }
        func near(_ first: Double, _ second: Double) -> Bool { abs(first - second) < 0.0001 }

        do {
            let (store, engine) = fixture("fragments")
            sample(engine, 0)
            sample(engine, 3, front: false)
            sample(engine, 12)
            sample(engine, 13)
            sample(engine, 13.5, front: false)
            results["automatic_short_fragments_and_app_switch"] = near(total(store), 4.5)
                && store.records.count == 2 && store.records.allSatisfy { $0.source == .automatic && $0.end != nil }
                && !engine.isRecording
        }
        do {
            let (store, engine) = fixture("idle")
            sample(engine, 0, idle: 299)
            sample(engine, 2, idle: 301)
            let cutoffExact = store.records.first?.end == base.addingTimeInterval(1)
                && !engine.isRecording && near(total(store), 1)
            sample(engine, 3, idle: 302)
            sample(engine, 4, idle: 0)
            sample(engine, 6, idle: 2)
            results["automatic_idle_clips_at_threshold_and_resumes"] = cutoffExact
                && engine.isRecording && near(total(store), 3) && store.records.count == 2
        }
        do {
            let (store, engine) = fixture("idle-gap")
            sample(engine, 0, idle: 299)
            sample(engine, 4, idle: 1)
            results["automatic_input_after_idle_does_not_backfill_gap"] = near(total(store), 2)
                && store.records.count == 2
                && store.records[0].end == base.addingTimeInterval(1)
                && store.records[1].start == base.addingTimeInterval(3)
        }
        do {
            let (store, engine) = fixture("manual-focus")
            let manual = SessionEngine(store: store)
            sample(engine, 0)
            sample(engine, 3)
            manual.start(mode: .stopwatch, duration: 60, now: base.addingTimeInterval(3), clock: 3)
            sample(engine, 3, focus: true)
            _ = manual.tick(now: base.addingTimeInterval(6), clock: 6)
            sample(engine, 6, focus: true)
            manual.stop(reason: "test", now: base.addingTimeInterval(7), clock: 7)
            sample(engine, 7)
            sample(engine, 9)
            let automatic = store.records.filter { $0.source == .automatic }.reduce(0) { $0 + $1.blockedSeconds }
            let manualSeconds = store.records.filter { $0.source == nil }.reduce(0) { $0 + $1.blockedSeconds }
            results["automatic_never_overlaps_manual_focus"] = near(automatic, 5) && near(manualSeconds, 4)
                && near(total(store), 9)
        }
        do {
            let (store, engine) = fixture("pause")
            sample(engine, 0)
            sample(engine, 2)
            engine.enabled = false
            sample(engine, 3)
            let disabled = !engine.isRecording
            sample(engine, 5)
            engine.enabled = true
            sample(engine, 6)
            sample(engine, 8)
            sample(engine, 9, suspended: true)
            let suspended = !engine.isRecording
            sample(engine, 100)
            sample(engine, 103)
            results["automatic_disable_sleep_and_session_inactive"] = disabled && suspended && near(total(store), 9)
        }
        do {
            let (store, engine) = fixture("observation-gap")
            sample(engine, 0)
            sample(engine, 5)
            sample(engine, 20)
            sample(engine, 22)
            engine.stop(reason: "test shutdown", now: base.addingTimeInterval(100), clock: 100)
            results["automatic_missed_sleep_and_shutdown_do_not_invent_time"] = near(total(store), 7)
                && store.records.last?.end == base.addingTimeInterval(22) && !engine.isRecording
        }
        do {
            let (store, engine) = fixture("relaunch")
            sample(engine, 0)
            sample(engine, 1)
            let reopened = SessionStore(storageURL: store.storageURL)
            let recovered = reopened.records.count == 1 && reopened.records[0].end == base.addingTimeInterval(1)
            let resumed = AutomaticRecordingEngine(store: reopened)
            sample(resumed, 10_000)
            sample(resumed, 10_002)
            resumed.stop(reason: "test")
            let persisted = SessionStore(storageURL: store.storageURL)
            results["automatic_relaunch_and_persistence"] = recovered && near(total(persisted), 3)
                && persisted.records.count == 2 && persisted.records.allSatisfy { $0.end != nil }
                && persisted.persistenceError == nil
        }
        do {
            let (store, engine) = fixture("midnight")
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
            let midnight = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14))!
            sample(engine, 0, wall: midnight.addingTimeInterval(-2))
            sample(engine, 2, wall: midnight)
            sample(engine, 4, wall: midnight.addingTimeInterval(2))
            let days = store.dailyTotals(days: 2, now: midnight.addingTimeInterval(10), calendar: calendar)
            results["automatic_midnight_splits_statistics"] = days.count == 2
                && near(days[0].seconds, 2) && near(days[1].seconds, 2)
        }
        do {
            let (store, engine) = fixture("wall-clock")
            sample(engine, 0)
            sample(engine, 1)
            sample(engine, 2, wall: base.addingTimeInterval(3_602))
            sample(engine, 3, wall: base.addingTimeInterval(-3_597))
            engine.stop(reason: "test")
            results["automatic_wall_clock_jumps_cannot_inflate_time"] = near(total(store), 3)
                && store.records.allSatisfy { record in
                    record.intervals.allSatisfy { near($0.end.timeIntervalSince($0.start), $0.seconds) }
                        && (record.end ?? record.start) >= record.start
                }
        }
        do {
            let (store, engine) = fixture("unavailable-idle")
            sample(engine, 0, idle: .nan)
            sample(engine, 2, idle: .infinity)
            let unavailable = !engine.isRecording && near(total(store), 0)
            sample(engine, 3)
            sample(engine, 5)
            results["automatic_missing_activity_does_not_claim_time"] = unavailable && near(total(store), 2)
        }
        do {
            let (store, engine) = fixture("custom-threshold")
            engine.idleLimit = 60
            sample(engine, 0, idle: 59)
            sample(engine, 5, idle: 64)
            results["automatic_idle_threshold_is_configurable"] = near(total(store), 1) && !engine.isRecording
        }
        do {
            let (store, _) = fixture("legacy")
            let record = SessionRecord(mode: .countdown, start: base, end: base.addingTimeInterval(9),
                                       plannedSeconds: 60,
                                       intervals: [BlockInterval(start: base, end: base.addingTimeInterval(9), seconds: 9)],
                                       reason: "완료")
            let data = try JSONEncoder().encode(SessionArchive(records: [record]))
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            var records = object["records"] as! [[String: Any]]
            records[0].removeValue(forKey: "source")
            object["records"] = records
            try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: store.storageURL)
            let legacy = SessionStore(storageURL: store.storageURL)
            let automatic = AutomaticRecordingEngine(store: legacy)
            sample(automatic, 10)
            sample(automatic, 12)
            automatic.stop(reason: "test")
            let saved = SessionStore(storageURL: store.storageURL)
            results["automatic_preserves_legacy_archive_v1_and_labels"] = saved.persistenceError == nil
                && saved.records.count == 2 && near(total(saved), 11)
                && saved.records[0].source == nil && saved.records[0].modeLabel == "타이머"
                && saved.records[1].modeLabel == "자동 기록"
                && SessionRecord(mode: .stopwatch, start: base, plannedSeconds: 0).modeLabel == "스톱워치"
        } catch { results["automatic_preserves_legacy_archive_v1_and_labels"] = false }
        return results
    }
}
