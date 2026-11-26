import Foundation
import Darwin
import Security

/// A graphical login, rather than an app launch or a screen unlock. Security
/// session identifiers can be reused after a reboot, so the boot UUID is part
/// of the identity. SessionGetInfo is an inquiry and never changes a session.
struct LoginSessionIdentity: Codable, Equatable {
    let bootUUID: String
    let securitySessionID: UInt32

    static func current() throws -> LoginSessionIdentity {
        var identifier: SecuritySessionId = 0
        var attributes = SessionAttributeBits(rawValue: 0)
        let status = SessionGetInfo(callerSecuritySession, &identifier, &attributes)
        guard status == errSecSuccess, identifier != 0, identifier != callerSecuritySession else {
            throw LoginFocusError.sessionUnavailable(status)
        }
        // The public AuthSession.h defines this flag as 0x0010. Headless/SSH
        // sessions must never arm or start the user's graphical login timer.
        guard attributes.rawValue & 0x0010 != 0 else { throw LoginFocusError.graphicalLoginRequired }

        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1, size < 256 else {
            throw LoginFocusError.bootIdentityUnavailable
        }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else {
            throw LoginFocusError.bootIdentityUnavailable
        }
        let boot = String(cString: bytes).lowercased()
        guard UUID(uuidString: boot) != nil else { throw LoginFocusError.bootIdentityUnavailable }
        return LoginSessionIdentity(bootUUID: boot, securitySessionID: identifier)
    }
}

struct LoginFocusRequest: Equatable {
    enum Kind: String { case fresh, resume }
    let kind: Kind
    let duration: Double
}

enum LoginFocusError: LocalizedError, Equatable {
    case sessionUnavailable(OSStatus)
    case graphicalLoginRequired
    case bootIdentityUnavailable
    case unreadableState
    case unsupportedVersion
    case invalidState
    case invalidClock
    case notArmed
    case activeSession
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable(let status):
            return "로그인 상태를 확인하지 못해 자동 차단을 시작하지 않았습니다. (\(status))"
        case .graphicalLoginRequired:
            return "Mac 화면에 로그인한 상태에서 자동 차단을 설정해 주세요."
        case .bootIdentityUnavailable:
            return "Mac의 시작 정보를 확인하지 못해 자동 차단을 시작하지 않았습니다."
        case .unreadableState:
            return "로그인 자동 차단 설정을 읽지 못했습니다. 기존 파일은 보존했습니다."
        case .unsupportedVersion:
            return "다른 버전의 로그인 자동 차단 설정입니다. 기존 파일은 보존했습니다."
        case .invalidState:
            return "로그인 자동 차단 설정을 확인할 수 없습니다. 기존 파일은 보존했습니다."
        case .invalidClock:
            return "남은 시간을 확인하지 못해 로그인 자동 차단을 시작하지 않았습니다."
        case .notArmed:
            return "로그인 자동 차단이 아직 설정되지 않았습니다."
        case .activeSession:
            return "진행 중인 로그인 차단은 다시 설정하거나 건너뛸 수 없습니다."
        case .saveFailed:
            return "로그인 자동 차단 상태를 저장하지 못해 새 차단을 시작하지 않았습니다."
        }
    }
}

/// Owns only GlodanceFlex/login-focus.json. It never reads or changes the existing
/// preferences, statistics, accessibility permissions, or login-item setting.
/// Construction is side-effect free. Tests must supply their own storage URL.
///
/// Installation arms the current login without blocking it. Each subsequent
/// distinct login receives one configured timer. App relaunches restore its
/// remaining time; completed logins never start another timer. Version 3 adds
/// a persistent pause to the awake clock: background dark wakes must not consume
/// the interval between system sleep and a confirmed user-visible wake. Manual
/// Version 4 supports configurable durations, retaining each active allocation.
/// Manual timers and statistics are owned elsewhere and keep their existing clocks.
final class LoginFocusController {
    static let duration: Double = 30 * 60
    static let maximumDuration: Double = 720 * 60
    var configuredDuration: Double = duration {
        didSet { if !configuredDuration.isFinite || !(60...Self.maximumDuration).contains(configuredDuration) { configuredDuration = oldValue } }
    }
    let storageURL: URL

    private enum Phase: String, Codable { case armed, active, completed }
    private struct State: Codable {
        var version = 4
        var clockDomain: String? = "awake"
        var allocatedSeconds: Double?
        var session: LoginSessionIdentity
        var phase: Phase
        var startedAt: Date?
        var deadline: Date?
        var startClock: Double?
        var deadlineClock: Double?
        var pausedClock: Double?
    }

    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex/login-focus.json")
    }

    /// A missing state may be armed by the updated GUI app on its first launch.
    /// Invalid/unreadable files throw so setup can never silently replace them.
    var isConfigured: Bool { get throws { try read() != nil } }

    /// Read-only restoration hint. An old login's pause never suspends a new
    /// login, and this query neither migrates state nor starts a timer.
    func isPaused(session: LoginSessionIdentity) throws -> Bool {
        guard let state = try read(), state.session == session, state.phase == .active else { return false }
        return state.pausedClock != nil
    }

    /// Explicit installation/setup only. This does not start a timer and cannot
    /// clear a still-active timer in the current login.
    func armForNextLogin(session: LoginSessionIdentity, now: Date = Date(), clock: Double = awakeSeconds(),
                         legacyClock: Double = continuousSeconds()) throws {
        try validate(session: session, now: now, clock: clock)
        if let existing = try read(), existing.session == session, existing.phase == .active,
           try remaining(existing, clock: existing.version == 1 ? legacyClock : clock) > 0 {
            throw LoginFocusError.activeSession
        }
        try save(State(session: session, phase: .armed))
    }

    /// Returns an intention only: a fresh deadline is not written until begin().
    /// The caller first obtains permission and successfully enables its guard.
    /// A same-login legacy deadline is converted once, preserving exactly the
    /// remaining time at upgrade. Sleep before this upgrade is not reconstructed.
    func request(session: LoginSessionIdentity, now: Date = Date(), clock: Double = awakeSeconds(),
                 legacyClock: Double = continuousSeconds()) throws -> LoginFocusRequest? {
        try validate(session: session, now: now, clock: clock)
        guard var state = try read() else { return nil }
        guard state.session == session else {
            return LoginFocusRequest(kind: .fresh, duration: configuredDuration)
        }
        let migrated = try migrate(&state, now: now, clock: clock, legacyClock: legacyClock)
        guard state.phase == .active else {
            if migrated { try save(state) }
            return nil
        }
        let seconds = try remaining(state, clock: clock)
        if seconds <= 0 {
            clearDeadline(&state)
            try save(state)
            return nil
        }
        if migrated { try save(state) }
        return LoginFocusRequest(kind: .resume, duration: seconds)
    }

    /// Commit immediately before starting the countdown, after the guard has
    /// started. Reading again makes retries idempotent and preserves the first
    /// deadline if this method is called twice or the app relaunches.
    /// A zero result means that this login was already completed/armed.
    func begin(session: LoginSessionIdentity, now: Date = Date(), clock: Double = awakeSeconds(),
               legacyClock: Double = continuousSeconds()) throws -> Double {
        try validate(session: session, now: now, clock: clock)
        guard var state = try read() else { throw LoginFocusError.notArmed }
        if state.session == session {
            let migrated = try migrate(&state, now: now, clock: clock, legacyClock: legacyClock)
            guard state.phase == .active else {
                if migrated { try save(state) }
                return 0
            }
            let seconds = try remaining(state, clock: clock)
            if seconds <= 0 { clearDeadline(&state) }
            if migrated || seconds <= 0 { try save(state) }
            return seconds
        }
        state = State(allocatedSeconds: configuredDuration, session: session, phase: .active, startedAt: now,
                      deadline: now.addingTimeInterval(configuredDuration), startClock: clock,
                      deadlineClock: clock + configuredDuration)
        try save(state)
        return configuredDuration
    }

    /// Never clears a deadline early, even if called from a generic finish or
    /// failure path. A failed guard therefore leaves the timer resumable.
    @discardableResult
    func completeIfExpired(session: LoginSessionIdentity, now: Date = Date(), clock: Double = awakeSeconds(),
                           legacyClock: Double = continuousSeconds()) throws -> Bool {
        try validate(session: session, now: now, clock: clock)
        guard var state = try read(), state.session == session, state.phase == .active else { return false }
        let migrated = try migrate(&state, now: now, clock: clock, legacyClock: legacyClock)
        if state.phase == .completed { try save(state); return true }
        guard try remaining(state, clock: clock) <= 0 else {
            if migrated { try save(state) }
            return false
        }
        clearDeadline(&state)
        try save(state)
        return true
    }

    /// Freeze only an active timer belonging to this graphical login. Repeated
    /// pause/resume calls are idempotent; neither can start or reset a timer.
    /// The caller must pause before sleep and resume only after a confirmed full
    /// wake. A persisted pause also survives an app relaunch during a dark wake.
    /// Returns true when an active same-login timer accepted the requested state.
    @discardableResult
    func setPaused(_ paused: Bool, session: LoginSessionIdentity, now: Date = Date(),
                   clock: Double = awakeSeconds(), legacyClock: Double = continuousSeconds()) throws -> Bool {
        try validate(session: session, now: now, clock: clock)
        guard var state = try read(), state.session == session, state.phase == .active else { return false }
        let migrated = try migrate(&state, now: now, clock: clock, legacyClock: legacyClock)
        if state.phase == .completed { try save(state); return false }
        guard try remaining(state, clock: clock) > 0 else {
            clearDeadline(&state)
            try save(state)
            return false
        }
        var changed = migrated
        if paused {
            if state.pausedClock == nil {
                state.pausedClock = clock
                changed = true
            }
        } else if let pause = state.pausedClock {
            guard let start = state.startClock, let deadline = state.deadlineClock else { throw LoginFocusError.invalidState }
            let shift = clock - pause
            guard shift >= 0, (start + shift).isFinite, (deadline + shift).isFinite else { throw LoginFocusError.invalidClock }
            // Move both anchors together, preserving the allocated interval and
            // the exact remaining duration. Calendar dates stay diagnostic only.
            state.startClock = start + shift
            state.deadlineClock = deadline + shift
            state.pausedClock = nil
            changed = true
        }
        if changed { try save(state) }
        return true
    }

    /// Clock domains must never be compared directly. Version 1 stored a
    /// continuous deadline; version 2 stores only its remaining awake interval.
    /// Version 3 retains those anchors and adds an optional persistent pause.
    /// This function mutates a local value. Callers save atomically only after
    /// all validation succeeds, so failed conversion preserves the old file.
    private func migrate(_ state: inout State, now: Date, clock: Double, legacyClock: Double) throws -> Bool {
        guard state.version < 4 else { return false }
        if state.version == 1, state.phase == .active {
            let seconds = try remaining(state, clock: legacyClock)
            if seconds <= 0 {
                clearDeadline(&state)
            } else {
                state.allocatedSeconds = seconds
                state.startedAt = now
                state.deadline = now.addingTimeInterval(seconds)
                state.startClock = clock
                state.deadlineClock = clock + seconds
            }
        }
        state.version = 4
        state.clockDomain = "awake"
        return true
    }

    private func validate(session: LoginSessionIdentity, now: Date, clock: Double) throws {
        guard !session.bootUUID.isEmpty, session.securitySessionID != 0,
              session.securitySessionID != UInt32.max else { throw LoginFocusError.invalidState }
        guard now.timeIntervalSinceReferenceDate.isFinite, clock.isFinite, clock >= 0 else {
            throw LoginFocusError.invalidClock
        }
    }

    private func remaining(_ state: State, clock: Double) throws -> Double {
        guard let start = state.startClock, let deadline = state.deadlineClock,
              clock.isFinite, clock >= start,
              state.pausedClock.map({ clock >= $0 }) ?? true else { throw LoginFocusError.invalidClock }
        // The stored Date range is diagnostic only, not an expiry prediction:
        // sleep extends wall-clock completion. Only this state's clock domain
        // determines expiry, so calendar changes cannot alter the countdown.
        return max(0, min(state.allocatedSeconds ?? Self.duration, deadline - (state.pausedClock ?? clock)))
    }

    private func clearDeadline(_ state: inout State) {
        state.phase = .completed
        state.allocatedSeconds = nil
        state.startedAt = nil; state.deadline = nil
        state.startClock = nil; state.deadlineClock = nil; state.pausedClock = nil
    }

    private func read() throws -> State? {
        let data: Data
        do { data = try Data(contentsOf: storageURL) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        } catch { throw LoginFocusError.unreadableState }
        // Check the version independently so a newer schema is never treated
        // as missing/corrupt and overwritten by setup or automatic recovery.
        struct Version: Decodable { let version: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: data) else { throw LoginFocusError.invalidState }
        guard (1...4).contains(version.version) else { throw LoginFocusError.unsupportedVersion }
        guard let state = try? JSONDecoder().decode(State.self, from: data) else { throw LoginFocusError.invalidState }
        guard !state.session.bootUUID.isEmpty, state.session.securitySessionID != 0,
              state.session.securitySessionID != UInt32.max else { throw LoginFocusError.invalidState }
        if state.version < 3 && state.pausedClock != nil { throw LoginFocusError.invalidState }
        if state.version == 1 {
            guard state.clockDomain == nil, state.allocatedSeconds == nil else { throw LoginFocusError.invalidState }
        } else {
            guard state.clockDomain == "awake" else { throw LoginFocusError.invalidState }
        }
        if state.phase == .active {
            let allocated = state.version == 1 ? Self.duration : (state.allocatedSeconds ?? .nan)
            guard allocated.isFinite, allocated > 0, allocated <= (state.version < 4 ? Self.duration : Self.maximumDuration),
                  let started = state.startedAt, let deadline = state.deadline,
                  let startClock = state.startClock, let deadlineClock = state.deadlineClock,
                  started.timeIntervalSinceReferenceDate.isFinite, deadline.timeIntervalSinceReferenceDate.isFinite,
                  startClock.isFinite, deadlineClock.isFinite, startClock >= 0,
                  abs(deadline.timeIntervalSince(started) - allocated) < 0.001,
                  abs((deadlineClock - startClock) - allocated) < 0.001 else {
                throw LoginFocusError.invalidState
            }
            if let pause = state.pausedClock {
                guard pause.isFinite, pause >= startClock, pause < deadlineClock else { throw LoginFocusError.invalidState }
            }
        } else if state.pausedClock != nil || state.allocatedSeconds != nil || state.startedAt != nil || state.deadline != nil || state.startClock != nil || state.deadlineClock != nil {
            throw LoginFocusError.invalidState
        }
        return state
    }

    private func save(_ state: State) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: storageURL, options: .atomic)
        } catch { throw LoginFocusError.saveFailed }
    }
}
