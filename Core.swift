import Foundation
import Darwin

enum SessionMode: String, Codable { case countdown, stopwatch }
/// Missing on archives written before automatic writing records were introduced.
enum SessionSource: String, Codable { case automatic }
struct BlockInterval: Codable {
    var start: Date
    var end: Date
    var seconds: Double
}
struct SessionRecord: Codable, Identifiable {
    var id = UUID()
    var mode: SessionMode
    var source: SessionSource? = nil
    var start: Date
    var end: Date?
    var plannedSeconds: Double
    var intervals: [BlockInterval] = []
    var reason: String = "진행 중"
    var blockedSeconds: Double { intervals.reduce(0) { $0 + max(0, $1.seconds) } }
    var modeLabel: String { source == .automatic ? "자동 기록" : (mode == .countdown ? "타이머" : "스톱워치") }
}
struct HourTotal { var hour: Int; var seconds: Double }
struct DayTotal { var date: Date; var seconds: Double }
struct SessionArchive: Codable { var version = 1; var records: [SessionRecord] }

struct DailyGoalProgress {
    let goalMinutes: Int
    let todaySeconds: Double
    var isConfigured: Bool { goalMinutes > 0 }
    var fraction: Double { isConfigured ? min(1, todaySeconds / Double(goalMinutes * 60)) : 0 }
    var percent: Int { Int((fraction * 100).rounded(.down)) }
    var isReached: Bool { isConfigured && todaySeconds >= Double(goalMinutes * 60) }
    var remainingSeconds: Double { isConfigured ? max(0, Double(goalMinutes * 60) - todaySeconds) : 0 }
    var caption: String {
        guard isConfigured else { return "오늘 \(durationText(todaySeconds)) · 하루 목표 미설정" }
        return "오늘 \(durationText(todaySeconds)) / 목표 \(durationText(Double(goalMinutes * 60))) · \(isReached ? "달성" : "\(percent)%")"
    }
}

/// The same optional goal applies each calendar day. It never changes session behavior.
final class DailyGoalStore {
    private struct Preferences: Codable {
        var version = 1
        var dailyGoalMinutes: Int
    }
    let storageURL: URL
    private(set) var dailyGoalMinutes = 0
    private(set) var persistenceError: String?
    private var unreadablePreferences = false

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex/preferences.json")
        guard FileManager.default.fileExists(atPath: self.storageURL.path) else { return }
        do {
            let preferences = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: self.storageURL))
            guard preferences.version == 1, (0...1440).contains(preferences.dailyGoalMinutes) else {
                throw NSError(domain: "WorkMode", code: 2)
            }
            dailyGoalMinutes = preferences.dailyGoalMinutes
        } catch {
            unreadablePreferences = true
            persistenceError = "하루 목표 설정을 읽지 못했습니다. 기존 설정 파일은 보존했습니다."
        }
    }

    @discardableResult
    func setDailyGoal(minutes: Int) -> Bool {
        guard (1...1440).contains(minutes) else { return false }
        return persist(minutes: minutes)
    }

    @discardableResult
    func clearDailyGoal() -> Bool { persist(minutes: 0) }

    func progress(todaySeconds: Double) -> DailyGoalProgress {
        DailyGoalProgress(goalMinutes: dailyGoalMinutes, todaySeconds: todaySeconds.isFinite ? max(0, todaySeconds) : 0)
    }

    private func persist(minutes: Int) -> Bool {
        guard !unreadablePreferences else { return false }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Preferences(dailyGoalMinutes: minutes)).write(to: storageURL, options: .atomic)
            dailyGoalMinutes = minutes
            persistenceError = nil
            return true
        } catch {
            persistenceError = "하루 목표를 저장하지 못했습니다: \(error.localizedDescription)"
            return false
        }
    }
}

/// The continuous clock advances during sleep. Statistics are separately closed
/// on workspace sleep/session-resign notifications and never record key events.
func continuousSeconds() -> Double {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
}

/// System awake time, independent of keyboard activity and calendar changes.
/// Only the automatic login countdown uses this sleep-excluding clock.
func awakeSeconds() -> Double {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(mach_absolute_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
}

final class SessionStore {
    let storageURL: URL
    private(set) var records: [SessionRecord] = []
    private(set) var persistenceError: String?
    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("GlodanceFlex/sessions.json")
        guard FileManager.default.fileExists(atPath: self.storageURL.path) else { return }
        do {
            let archive = try JSONDecoder().decode(SessionArchive.self, from: Data(contentsOf: self.storageURL))
            guard archive.version == 1 else { throw NSError(domain: "WorkMode", code: 1) }
            records = archive.records
            // An interrupted process does not claim time it never observed.
            var recovered = false
            for i in records.indices where records[i].end == nil {
                records[i].end = records[i].intervals.last?.end ?? records[i].start
                records[i].reason = "앱 종료로 중단"
                recovered = true
            }
            if recovered { save() }
        } catch { persistenceError = "통계 파일을 읽지 못했습니다. 원본을 보존하고 이번 실행의 기록은 저장하지 않습니다." }
    }
    func upsert(_ record: SessionRecord, persist: Bool = true) {
        if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
        else { records.append(record) }
        if persist { save() }
    }
    func save() {
        guard persistenceError == nil else { return }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(SessionArchive(records: records)).write(to: storageURL, options: .atomic)
        } catch { persistenceError = "통계를 저장하지 못했습니다: \(error.localizedDescription)" }
    }
    /// Split by real calendar-hour boundaries; intervals carry observed seconds,
    /// so system clock corrections cannot create extra working time.
    func seconds(from start: Date, to end: Date) -> Double {
        records.flatMap(\.intervals).reduce(0) { total, item in
            let span = item.end.timeIntervalSince(item.start)
            guard span > 0, item.seconds.isFinite else { return total }
            let overlap = min(end, item.end).timeIntervalSince(max(start, item.start))
            return total + max(0, overlap) / span * max(0, item.seconds)
        }
    }
    func dailyTotals(days: Int = 7, now: Date = Date(), calendar: Calendar = .current) -> [DayTotal] {
        let today = calendar.startOfDay(for: now)
        return (0..<days).reversed().map { offset in
            let day = calendar.date(byAdding: .day, value: -offset, to: today)!
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            return DayTotal(date: day, seconds: seconds(from: day, to: next))
        }
    }
    func hourlyTotals(days: Int = 7, now: Date = Date(), calendar: Calendar = .current) -> [HourTotal] {
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let start = calendar.date(byAdding: .day, value: -days, to: end)!
        var buckets = Array(repeating: 0.0, count: 24)
        var cursor = start
        while cursor < end {
            let next = min(calendar.dateInterval(of: .hour, for: cursor)!.end, end)
            guard next > cursor else { break }
            buckets[calendar.component(.hour, from: cursor)] += seconds(from: cursor, to: next)
            cursor = next
        }
        return buckets.enumerated().map { HourTotal(hour: $0.offset, seconds: $0.element) }
    }
}

final class SessionEngine {
    let store: SessionStore
    private(set) var current: SessionRecord?
    private(set) var isRunning = false
    private(set) var isSuspended = false
    private(set) var allowsEarlyStop = true
    private(set) var elapsed: Double = 0
    private var startClock = 0.0
    private var usesAwakeClock = false
    private var loginPausedClock: Double?
    var isLoginCountdownPaused: Bool { usesAwakeClock && loginPausedClock != nil }
    private var sampleClock = 0.0
    private var sampleWall = Date()
    private var lastPersistClock = 0.0
    var mode: SessionMode { current?.mode ?? .countdown }
    var remaining: Double { max(0, (current?.plannedSeconds ?? 0) - elapsed) }
    var canUserStop: Bool { !isRunning || mode != .countdown || allowsEarlyStop || remaining <= 0 }
    init(store: SessionStore) { self.store = store }
    func start(mode: SessionMode, duration: Double, allowsEarlyStop: Bool = true, now: Date = Date(), clock: Double = continuousSeconds()) {
        begin(mode:mode,duration:min(43_200,max(60,duration)),allowsEarlyStop:allowsEarlyStop,now:now,clock:clock,awakeClock:nil)
    }
    /// A restored login session may have less than a minute left. Preserve that
    /// deadline instead of applying the manual timer's one-minute minimum.
    func startLoginCountdown(remaining: Double, now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) {
        guard remaining.isFinite, remaining > 0 else { return }
        begin(mode:.countdown,duration:min(LoginFocusController.maximumDuration,remaining),allowsEarlyStop:false,now:now,clock:clock,awakeClock:awakeClock)
    }
    private func begin(mode: SessionMode, duration: Double, allowsEarlyStop: Bool, now: Date, clock: Double, awakeClock: Double?) {
        guard !isRunning else { return }
        current = SessionRecord(mode: mode, start: now, plannedSeconds: duration)
        // A running timer keeps the choice made when it started. A stopwatch is always stoppable.
        self.allowsEarlyStop = mode == .stopwatch || allowsEarlyStop
        isRunning = true; isSuspended = false; elapsed = 0
        usesAwakeClock = awakeClock != nil
        loginPausedClock = nil
        startClock = awakeClock ?? clock; sampleClock = clock; lastPersistClock = clock; sampleWall = now
        store.upsert(current!)
    }
    @discardableResult func tick(now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) -> Bool {
        guard isRunning, var record = current else { return false }
        let previousElapsed = elapsed
        elapsed = max(elapsed, max(0, (usesAwakeClock ? (loginPausedClock ?? awakeClock) : clock) - startClock))
        let delta = max(0, clock - sampleClock)
        // Even if a workspace notification is delayed, a login countdown must
        // never count actual system sleep as work. Manual timing is unchanged.
        let eligibleDelta = usesAwakeClock ? min(delta, max(0, elapsed - previousElapsed)) : delta
        let observed = record.mode == .countdown ? min(eligibleDelta, max(0, record.plannedSeconds - previousElapsed)) : eligibleDelta
        if !isSuspended, observed > 0 {
            // A discontinuous wall clock is represented with the actual duration
            // ending now, rather than spanning an arbitrary changed clock date.
            let wallSpan = now.timeIntervalSince(sampleWall)
            let sleepGap = usesAwakeClock && delta - eligibleDelta >= 2
            let observedEnd = !sleepGap && abs(wallSpan - delta) < 2 ? sampleWall.addingTimeInterval(observed) : now
            let observedStart = observedEnd.addingTimeInterval(-observed)
            // Merge contiguous intervals to keep the history compact.
            if let last = record.intervals.last, abs(last.end.timeIntervalSince(observedStart)) < 0.05 {
                record.intervals[record.intervals.count - 1].end = observedEnd
                record.intervals[record.intervals.count - 1].seconds += observed
            } else { record.intervals.append(BlockInterval(start: observedStart, end: observedEnd, seconds: observed)) }
        }
        sampleClock = clock; sampleWall = now; current = record
        let persist = clock - lastPersistClock >= 5
        store.upsert(record, persist: persist)
        if persist { lastPersistClock = clock }
        return record.mode == .countdown && elapsed >= record.plannedSeconds
    }
    func suspend(now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) {
        guard isRunning, !isSuspended else { return }
        _ = tick(now: now, clock: clock, awakeClock: awakeClock); isSuspended = true; store.save()
    }
    /// The lid/sleep gate freezes the automatic login timer even during DarkWake,
    /// when the hardware awake clock advances without the user returning.
    /// Statistics retain their separate suspension policy. Manual timers ignore
    /// this method entirely.
    func setLoginPaused(_ paused: Bool, now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) {
        guard isRunning, usesAwakeClock else { return }
        if paused {
            guard loginPausedClock == nil else { return }
            _ = tick(now:now,clock:clock,awakeClock:awakeClock)
            loginPausedClock = awakeClock
        } else {
            guard let pauseClock = loginPausedClock else { return }
            _ = tick(now:now,clock:clock,awakeClock:awakeClock)
            startClock += max(0, awakeClock - pauseClock)
            loginPausedClock = nil
            sampleClock = clock; sampleWall = now
        }
    }
    func resume(now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) {
        guard isRunning, isSuspended else { return }
        _ = tick(now: now, clock: clock, awakeClock: awakeClock); isSuspended = false
        sampleClock = clock; sampleWall = now
    }
    func stop(reason: String, now: Date = Date(), clock: Double = continuousSeconds(), awakeClock: Double = awakeSeconds()) {
        guard isRunning else { return }
        _ = tick(now: now, clock: clock, awakeClock: awakeClock)
        isRunning = false; isSuspended = false
        current?.end = now; current?.reason = reason
        if let current { store.upsert(current) }
    }
}

func clockText(_ seconds: Double) -> String {
    let value = max(0, Int(ceil(seconds)))
    return value >= 3600 ? String(format: "%02d:%02d:%02d", value/3600, (value/60)%60, value%60) : String(format: "%02d:%02d", value/60, value%60)
}
func durationText(_ seconds: Double) -> String {
    let mins = max(0, Int(seconds / 60))
    if mins == 0 { return "\(max(0, Int(seconds)))초" }
    return mins >= 60 ? "\(mins/60)시간 \(mins%60)분" : "\(mins)분"
}
