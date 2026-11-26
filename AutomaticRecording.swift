import Foundation

/// Records only intervals between observed foreground/activity samples. This
/// engine receives idle age, never keys, text, mouse positions or document data.
/// All calls are serialized by the app's main thread.
final class AutomaticRecordingEngine {
    let store: SessionStore
    var enabled = true
    var idleLimit: Double = 300
    var targetAppName = "스크리브너"
    private(set) var statusText = "선택한 앱을 기다려요"
    private(set) var isRecording = false
    var currentSeconds: Double { current?.blockedSeconds ?? 0 }

    private struct Sample {
        var wall: Date
        var clock: Double
        var idle: Double
        var eligible: Bool
        var idleLimit: Double
    }
    private var previous: Sample?
    private var current: SessionRecord?
    private var lastPersistClock = 0.0
    private var needsInitialPersist = false
    // A stopped run loop or missed sleep notification must not invent work.
    private let maximumObservedGap: Double = 10

    init(store: SessionStore) { self.store = store }

    func update(isTargetAppFrontmost: Bool, idleSeconds: Double, isSuspended: Bool,
                focusSessionRunning: Bool, now: Date = Date(), clock: Double = continuousSeconds()) {
        let validIdle = idleSeconds.isFinite && idleSeconds >= 0
        let limit = idleLimit.isFinite ? max(1, idleLimit) : 300
        let eligible = enabled && isTargetAppFrontmost && !isSuspended && !focusSessionRunning && validIdle
        let idle = validIdle ? idleSeconds : .infinity
        let sample = Sample(wall: now, clock: clock, idle: idle, eligible: eligible, idleLimit: limit)

        if let prior = previous {
            let delta = clock - prior.clock
            if !delta.isFinite || delta < 0 || delta > maximumObservedGap {
                close(reason: "기록 확인 공백")
            } else if delta > 0, prior.eligible {
                let wallSpan = now.timeIntervalSince(prior.wall)
                let clockChanged = abs(wallSpan - delta) >= 2
                if clockChanged { close(reason: "시계 변경") }

                // The prior sample governs the interval up to this transition.
                // If idle expires between samples, count only to that instant.
                var pieces: [(start: Double, end: Double)] = []
                let firstEnd = min(delta, max(0, prior.idleLimit - prior.idle))
                if firstEnd > 0 { pieces.append((0, firstEnd)) }

                // A new input may follow an idle cutoff within this same sample
                // interval. Its age identifies the latest observed input time.
                // Never backfill before that input, or before an app transition.
                if validIdle, idle < delta {
                    let inputStart = max(0, delta - idle)
                    let inputEnd = min(delta, inputStart + prior.idleLimit)
                    if inputEnd > inputStart {
                        if let first = pieces.first, inputStart <= first.end {
                            pieces[0].end = max(first.end, inputEnd)
                        } else { pieces.append((inputStart, inputEnd)) }
                    }
                }

                var through = 0.0
                for piece in pieces {
                    if piece.start > through { close(reason: "입력 없이 잠시 쉬는 중") }
                    let end = clockChanged ? now.addingTimeInterval(piece.end - delta)
                        : prior.wall.addingTimeInterval(piece.end)
                    append(start: end.addingTimeInterval(piece.start - piece.end), end: end,
                           seconds: piece.end - piece.start)
                    through = piece.end
                }
                if through < delta { close(reason: "입력 없이 잠시 쉬는 중") }
            }
        }

        isRecording = eligible && idle < limit
        if !enabled { statusText = "자동 기록 꺼짐" }
        else if focusSessionRunning { statusText = "집중 작업 기록 중" }
        else if isSuspended { statusText = "자동 기록 쉬는 중" }
        else if !isTargetAppFrontmost { statusText = "\(targetAppName)를 기다려요" }
        else if !validIdle { statusText = "활동 확인을 기다려요" }
        else if idle >= limit { statusText = "입력을 기다려요" }
        else { statusText = "\(targetAppName) 작업 기록 중" }

        if !isRecording { close(reason: statusText) }
        else if let current, needsInitialPersist || clock - lastPersistClock >= 5 {
            store.upsert(current)
            lastPersistClock = clock
            needsInitialPersist = false
        }
        previous = clock.isFinite ? sample : nil
    }

    /// Shutdown can occur after an arbitrary delay. Only update() may add time;
    /// this method closes the last actual observation without extrapolating.
    func stop(reason: String, now: Date = Date(), clock: Double = continuousSeconds()) {
        close(reason: reason)
        previous = nil
        isRecording = false
        statusText = reason
    }

    private func append(start: Date, end: Date, seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        if current == nil {
            current = SessionRecord(mode: .stopwatch, source: .automatic, start: start, plannedSeconds: 0)
            needsInitialPersist = true
        }
        guard var record = current else { return }
        if let last = record.intervals.last, abs(last.end.timeIntervalSince(start)) < 0.05 {
            record.intervals[record.intervals.count - 1].end = end
            record.intervals[record.intervals.count - 1].seconds += seconds
        } else { record.intervals.append(BlockInterval(start: start, end: end, seconds: seconds)) }
        current = record
        store.upsert(record, persist: false)
    }

    private func close(reason: String) {
        guard var record = current else { return }
        record.end = record.intervals.last?.end ?? record.start
        record.reason = reason
        store.upsert(record)
        current = nil
        needsInitialPersist = false
    }
}
