import Foundation

/// Exercise the gate, persisted deadline, and visible timer together with
/// awake-clock advancement during background wake, as observed on this Mac.
enum LoginPowerIntegrationTests {
    static func run(directory:URL) -> [String:Bool] {
        var checks:[String:Bool]=[:]
        let root=directory.appendingPathComponent(UUID().uuidString)
        let controller=LoginFocusController(storageURL:root.appendingPathComponent("login.json"))
        let engine=SessionEngine(store:SessionStore(storageURL:root.appendingPathComponent("sessions.json")))
        let before=LoginSessionIdentity(bootUUID:"qa-boot",securitySessionID:1)
        let session=LoginSessionIdentity(bootUUID:"qa-boot",securitySessionID:2)
        let base=Date(timeIntervalSince1970:1_800_000_000)
        let open=LoginSleepSnapshot(lidClosed:false,displayAwake:true)
        let closed=LoginSleepSnapshot(lidClosed:true,displayAwake:false)
        var gate=LoginSleepGate()
        func apply(_ event:LoginSleepGate.Event,_ snapshot:LoginSleepSnapshot,_ wall:Double,_ awake:Double) throws {
            let paused=gate.update(event,snapshot:snapshot)
            _ = try controller.setPaused(paused,session:session,now:base.addingTimeInterval(wall),clock:awake,legacyClock:1000+wall)
            engine.setLoginPaused(paused,now:base.addingTimeInterval(wall),clock:1000+wall,awakeClock:awake)
            _ = engine.tick(now:base.addingTimeInterval(wall),clock:1000+wall,awakeClock:awake)
        }
        do {
            try controller.armForNextLogin(session:before,now:base,clock:99,legacyClock:999)
            let duration=try controller.begin(session:session,now:base,clock:100,legacyClock:1000)
            engine.startLoginCountdown(remaining:duration,now:base,clock:1000,awakeClock:100)
            try apply(.poll,open,600,700)
            checks["powerIntegrationAwakeIdleConsumesTime"] = engine.remaining == 1200
            try apply(.willSleep,closed,600,700)
            // Actual observed background wake durations on 2026-11-09:
            // 46 + 45 + 45 + 45 + 453 + 275 + 45 = 954 seconds.
            var awake=700.0
            for (index,delta) in [46.0,45,45,45,453,275,45].enumerated() {
                awake += delta
                try apply(.didWake,closed,600+Double(index+1)*500,awake)
            }
            let remaining=try controller.request(session:session,now:base.addingTimeInterval(4200),clock:awake,legacyClock:5200)?.duration
            checks["powerIntegrationObservedDarkWakesCannotConsumeTime"] = engine.remaining == 1200 && remaining == 1200 && engine.isLoginCountdownPaused && !engine.canUserStop
            checks["powerIntegrationBackgroundWakeDoesNotRecordWork"] = engine.current?.blockedSeconds == 600
            let reloaded=LoginFocusController(storageURL:controller.storageURL)
            var restoredGate=LoginSleepGate(restoringPaused:try reloaded.isPaused(session:session))
            let restoredRemaining=try reloaded.begin(session:session,now:base.addingTimeInterval(4200),clock:awake,legacyClock:5200)
            checks["powerIntegrationRelaunchRemainsPausedWhileLidClosed"] = restoredGate.update(.poll,snapshot:closed) && restoredRemaining == 1200
            try apply(.screensDidWake,open,4200,awake)
            let persistedPause=try controller.isPaused(session:session)
            checks["powerIntegrationFullWakeResumesExactRemaining"] = !engine.isLoginCountdownPaused && engine.remaining == 1200 && !persistedPause
            try apply(.poll,open,4300,awake+100)
            let resumedRemaining=try controller.request(session:session,now:base.addingTimeInterval(4300),clock:awake+100,legacyClock:5300)?.duration
            checks["powerIntegrationPersistenceAndTimerStayAligned"] = engine.remaining == 1100 && resumedRemaining == 1100
            // A second sleep/wake cycle must not reset or double-subtract time.
            try apply(.willSleep,closed,4300,awake+100)
            try apply(.didWake,closed,4900,awake+400)
            try apply(.screensDidWake,open,5500,awake+500)
            checks["powerIntegrationRepeatedCyclePreservesRemaining"] = engine.remaining == 1100
            try apply(.poll,open,6600,awake+1600)
            let completed=try controller.completeIfExpired(session:session,now:base.addingTimeInterval(6600),clock:awake+1600,legacyClock:7600)
            // The transition helper may already persist expiry via setPaused.
            let settled=try controller.request(session:session,now:base.addingTimeInterval(6600),clock:awake+1600,legacyClock:7600) == nil
            checks["powerIntegrationExpiryAfterOnlyUserAwakeTime"] = engine.remaining == 0 && engine.canUserStop && (completed || settled)
            engine.stop(reason:"검증",now:base.addingTimeInterval(6600),clock:7600,awakeClock:awake+1600)
            engine.start(mode:.countdown,duration:120,allowsEarlyStop:false,now:base,clock:10000)
            engine.setLoginPaused(true,now:base,clock:10000,awakeClock:5000)
            let done=engine.tick(now:base.addingTimeInterval(120),clock:10120,awakeClock:5000)
            checks["powerIntegrationManualTimerUnaffected"] = done && engine.remaining == 0 && !engine.isLoginCountdownPaused
            engine.stop(reason:"검증",now:base.addingTimeInterval(120),clock:10120,awakeClock:5000)
        } catch { checks["powerIntegrationNoError"]=false }
        return checks
    }
}
