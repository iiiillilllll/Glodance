import AppKit
import QuartzCore

final class QARunner {
    unowned let app: AppDelegate
    let directory: URL
    var checks:[String:Bool]=[:]
    var details:[String:Any]=[:]
    var finished=false
    init(app:AppDelegate,directory:URL) { self.app=app;self.directory=directory }
    func run() {
        let qaState=directory.appendingPathComponent("test-state",isDirectory:true)
        guard CommandLine.arguments.contains("--qa-dir"),
              app.qaDirectory?.standardizedFileURL == directory.standardizedFileURL,
              app.store.storageURL.standardizedFileURL == qaState.appendingPathComponent("sessions.json").standardizedFileURL,
              app.goalStore.storageURL.standardizedFileURL == qaState.appendingPathComponent("preferences.json").standardizedFileURL else {
            print("QA refused: session and goal storage must use the explicit QA directory.")
            exit(2)
        }
        checks["qaStorageIsolated"]=true
        do { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) } catch { print(error);exit(2) }
        checks.merge(FlexibleFocusTests.run(directory:directory.appendingPathComponent("flex-tests"))) { _,new in new }
        coreTests()
        loginTimingTests()
        checks.merge(AutomaticRecordingTests.run(directory:directory.appendingPathComponent("automatic-tests"))) { _,new in new }
        checks.merge(LoginFocusTests.run(directory:directory.appendingPathComponent("login-focus-tests"))) { _,new in new }
        checks.merge(LoginTerminationTests.run()) { _,new in new }
        checks.merge(LoginTerminationDispatchTests.run()) { _,new in new }
        checks.merge(LoginSleepGateTests.run()) { _,new in new }
        checks.merge(LoginPowerIntegrationTests.run(directory:directory.appendingPathComponent("power-integration"))) { _,new in new }
        let powerSnapshot=LoginSleepSnapshot.current()
        checks["powerSnapshotReadsLidAndDisplayInGUI"] = powerSnapshot.lidClosed != nil && powerSnapshot.displayAwake != nil
        checks["qaLoginFocusDisabled"] = app.loginFocus == nil
        let policyFailures=ResearchPolicyTests.run()
        checks["researchPolicy"]=policyFailures.isEmpty;details["researchPolicyFailures"]=policyFailures
        checks["qaCannotStartBlocking"] = !app.focusGuard.start() && !app.focusGuard.isEnabled
        checks["appAccessPolicy"] = AppAccessPolicy.allows(bundleID:"com.literatureandlatte.scrivener3") && AppAccessPolicy.allows(bundleID:"kr.personal.workmode") && !AppAccessPolicy.allows(bundleID:"com.apple.Safari") && !AppAccessPolicy.allows(bundleID:nil)
        checks["appleNotesAllowed"] = AppAccessPolicy.allows(bundleID:"com.apple.Notes") && !AppAccessPolicy.allows(bundleID:"com.apple.Safari")
        earlyStopTests()
        app.engine.start(mode:.countdown,duration:60);app.tick()
        app.mainWindow.window?.miniaturize(nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in self?.continueAfterMinimize() }
    }
    func continueAfterMinimize() {
        app.tick()
        details["menuBarMinimized"] = ["title":app.menuBarTitle,"miniaturized":app.mainWindow.window?.isMiniaturized ?? false,"running":app.engine.isRunning]
        checks["minimizedCountdownInMenuBar"]=app.menuBarTitle == "타이머 \(clockText(app.engine.remaining))" && app.engine.isRunning && app.mainWindow.window?.isMiniaturized == true
        app.engine.stop(reason:"검증");app.tick()
        app.engine.start(mode:.stopwatch,duration:60);app.tick()
        checks["stopwatchInMenuBar"]=app.menuBarTitle.hasPrefix("스톱워치 00:") && app.engine.isRunning
        app.engine.stop(reason:"검증");app.tick();app.mainWindow.showMain()
        seedGoalThroughMainUI()
        flexibleInterfaceTests()
        compactInterfaceTests()
        timerLayoutTests()
        automaticInterfaceTests()
        appearanceTests()
        coverPreviewTests()
        drawerTests()
        balancedNeonVisuals()
        app.stats.showStatistics();capture(app.stats.window!,name:"statistics")
        app.drawer.showDrawer();capture(app.drawer.window!,name:"drawer")
        if CommandLine.arguments.contains("--qa-offline") {
            details["webScope"]="Network unchanged; offline research-policy tests only."
            finish();return
        }
        app.research.onNavigationCompleted={ [weak self] state in
            guard let self,!self.finished else { return }
            if state.lastBlockedURL == "https://example.com/" {
                self.checks["externalNavigationBlocked"] = state.blockedNavigationCount > 0 && state.url?.contains("google.com/search") == true
                self.details["externalNavigation"]=self.json(state)
                self.app.research.snapshotWebView { image,error in
                    if let image { self.save(image,name:"google-results") }
                    self.finish()
                }
            } else if !state.isLoading, let url=state.url,url.contains("google.com/search"),state.lastError == nil {
                self.checks["liveGoogleLoaded"] = true
                self.details["google"]=self.json(state)
                self.app.research.onNavigationCompleted=nil
                DispatchQueue.main.asyncAfter(deadline:.now()+1) {
                    self.app.research.onNavigationCompleted={ [weak self] blocked in
                        guard let self,!self.finished else {return}
                        guard blocked.lastBlockedURL == "https://example.com/" else {return}
                        self.checks["externalNavigationBlocked"] = blocked.blockedNavigationCount > 0 && blocked.url?.contains("google.com/search") == true
                        self.details["externalNavigation"]=self.json(blocked)
                        self.app.research.snapshotWebView { image,error in if let image {self.save(image,name:"google-results")};self.finish() }
                    }
                    _ = self.app.research.qaAttemptNavigation(to:URL(string:"https://example.com/")!)
                }
            }
        }
        app.research.showSearch(query:"고딕 건축 아치",images:false)
        DispatchQueue.main.asyncAfter(deadline:.now()+35) { [weak self] in
            guard let self,!self.finished else{return}
            self.details["googleTimeoutState"]=self.json(self.app.research.inspectLoadState())
            self.checks["liveGoogleLoaded"]=self.checks["liveGoogleLoaded"] ?? false
            self.finish()
        }
    }
    func coreTests() {
        let base=Date(timeIntervalSince1970:1_800_000_000)
        let url=directory.appendingPathComponent("engine-test.json")
        try? FileManager.default.removeItem(at:url)
        let store=SessionStore(storageURL:url);let engine=SessionEngine(store:store)
        engine.start(mode:.countdown,duration:120,now:base,clock:100)
        checks["countdownStarts"] = engine.remaining == 120 && engine.isRunning
        _ = engine.tick(now:base.addingTimeInterval(20),clock:120)
        engine.suspend(now:base.addingTimeInterval(30),clock:130)
        engine.resume(now:base.addingTimeInterval(90),clock:190)
        _ = engine.tick(now:base.addingTimeInterval(110),clock:210)
        checks["sleepExcludedFromStats"] = abs((engine.current?.blockedSeconds ?? -1)-50)<0.01
        let ended=engine.tick(now:base.addingTimeInterval(150),clock:250)
        checks["countdownCapsAtDeadline"] = ended && engine.remaining == 0 && abs((engine.current?.blockedSeconds ?? -1)-60)<0.01
        engine.stop(reason:"시간 완료",now:base.addingTimeInterval(150),clock:250)
        let reloaded=SessionStore(storageURL:url)
        checks["historyDiskRoundTrip"] = reloaded.records.count == 1 && reloaded.records[0].blockedSeconds == 60 && reloaded.records[0].end != nil
        engine.startLoginCountdown(remaining:12.5,now:base,clock:200,awakeClock:100)
        checks["loginResumeKeepsSubMinuteDeadline"] = engine.remaining == 12.5 && !engine.canUserStop && engine.mode == .countdown
        checks["loginResumeExpiresAtSavedDeadline"] = engine.tick(now:base.addingTimeInterval(12.5),clock:212.5,awakeClock:112.5) && engine.canUserStop
        engine.stop(reason:"시간 완료",now:base.addingTimeInterval(12.5),clock:212.5,awakeClock:112.5)
        engine.start(mode:.stopwatch,duration:60,now:base,clock:300)
        _ = engine.tick(now:base.addingTimeInterval(3700),clock:4000)
        checks["stopwatchUnbounded"] = engine.isRunning && engine.elapsed == 3700
        engine.stop(reason:"정지",now:base.addingTimeInterval(3700),clock:4000)
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(identifier:"Asia/Seoul")!
        let crossing=calendar.date(from:DateComponents(year:2026,month:10,day:9,hour:23,minute:30))!
        let bucketsURL=directory.appendingPathComponent("buckets-test.json")
        try? FileManager.default.removeItem(at:bucketsURL)
        let statsStore=SessionStore(storageURL:bucketsURL)
        let record=SessionRecord(mode:.stopwatch,start:crossing,end:crossing.addingTimeInterval(3600),plannedSeconds:60,intervals:[BlockInterval(start:crossing,end:crossing.addingTimeInterval(3600),seconds:3600)],reason:"정지")
        statsStore.upsert(record)
        let daily=statsStore.dailyTotals(days:2,now:crossing.addingTimeInterval(3600),calendar:calendar)
        let hourly=statsStore.hourlyTotals(days:2,now:crossing.addingTimeInterval(3600),calendar:calendar)
        checks["midnightDaySplit"] = daily.count == 2 && daily.allSatisfy{abs($0.seconds-1800)<0.01}
        checks["hourOfDaySplit"] = hourly[23].seconds == 1800 && hourly[0].seconds == 1800
        dailyGoalTests(todaySeconds:daily.last?.seconds ?? 0)
        let crashURL=directory.appendingPathComponent("crash-test.json")
        try? FileManager.default.removeItem(at:crashURL)
        let crashStore=SessionStore(storageURL:crashURL);let crashEngine=SessionEngine(store:crashStore)
        crashEngine.start(mode:.stopwatch,duration:60,now:base,clock:0)
        _ = crashEngine.tick(now:base.addingTimeInterval(10),clock:10)
        let recovered=SessionStore(storageURL:crashURL)
        checks["crashDoesNotInventTime"] = recovered.records.count == 1 && recovered.records.first?.blockedSeconds == 10 && recovered.records.first?.end == base.addingTimeInterval(10)
        // QA chart data is kept under the explicit QA directory only.
        for offset in 0..<7 {
            let day=calendar.date(byAdding:.day,value:-offset,to:calendar.startOfDay(for:Date()))!
            let start=calendar.date(byAdding:.hour,value:9+offset%4,to:day)!
            let seconds=Double(1800+offset*700)
            app.store.upsert(SessionRecord(mode:.countdown,start:start,end:start.addingTimeInterval(seconds),plannedSeconds:seconds,intervals:[BlockInterval(start:start,end:start.addingTimeInterval(seconds),seconds:seconds)],reason:"시간 완료"))
        }
    }
    func loginTimingTests() {
        let base=Date(timeIntervalSince1970:1_800_000_000)
        let store=SessionStore(storageURL:directory.appendingPathComponent("login-timing-\(UUID().uuidString).json"))
        let engine=SessionEngine(store:store)
        engine.startLoginCountdown(remaining:1800,now:base,clock:1000,awakeClock:100)
        engine.suspend(now:base.addingTimeInterval(600),clock:1600,awakeClock:700)
        let beforeSleep=engine.remaining
        engine.resume(now:base.addingTimeInterval(4200),clock:5200,awakeClock:700)
        checks["loginSleepPreservesTwentyMinutes"] = beforeSleep == 1200 && engine.remaining == 1200 && !engine.canUserStop
        checks["loginSleepDoesNotRecordSleepingTime"] = engine.current?.blockedSeconds == 600
        _ = engine.tick(now:base.addingTimeInterval(4500),clock:5500,awakeClock:1000)
        checks["loginAwakeTimeContinuesWithoutInput"] = engine.remaining == 900 && engine.current?.blockedSeconds == 900
        // Display sleep/session inactivity stops statistics as before, but the
        // automatic countdown keeps advancing while the computer is awake.
        engine.suspend(now:base.addingTimeInterval(4500),clock:5500,awakeClock:1000)
        _ = engine.tick(now:base.addingTimeInterval(4600),clock:5600,awakeClock:1100)
        checks["loginDisplaySuspensionDoesNotPauseCountdown"] = engine.remaining == 800 && engine.current?.blockedSeconds == 900
        engine.resume(now:base.addingTimeInterval(4600),clock:5600,awakeClock:1100)
        _ = engine.tick(now:base.addingTimeInterval(-86400),clock:5601,awakeClock:1101)
        checks["loginCalendarChangeDoesNotChangeCountdown"] = engine.remaining == 799
        let expired=engine.tick(now:base.addingTimeInterval(5400),clock:6400,awakeClock:1900)
        checks["loginExpiresAfterThirtyAwakeMinutes"] = expired && engine.remaining == 0 && engine.canUserStop && engine.current?.blockedSeconds == 1700
        engine.stop(reason:"검증",now:base.addingTimeInterval(5400),clock:6400,awakeClock:1900)
        // No sleep observer is needed for the deadline itself, including when
        // the OS delivers a timer callback before the wake notification.
        engine.startLoginCountdown(remaining:1200,now:base,clock:10000,awakeClock:2000)
        let sleepExpired=engine.tick(now:base.addingTimeInterval(3600),clock:13600,awakeClock:2000)
        checks["loginDelayedSleepNotificationCannotExpireOrRecordSleep"] = !sleepExpired && engine.remaining == 1200 && engine.current?.blockedSeconds == 0
        let lateWake=base.addingTimeInterval(7205)
        _ = engine.tick(now:lateWake,clock:17205,awakeClock:2005)
        checks["loginDelayedWakePlacesObservedWorkAfterSleep"] = engine.remaining == 1195 && engine.current?.blockedSeconds == 5 && engine.current?.intervals.last?.end == lateWake
        engine.stop(reason:"검증",now:lateWake,clock:17205,awakeClock:2005)
        engine.start(mode:.countdown,duration:120,allowsEarlyStop:false,now:base,clock:20000)
        engine.suspend(now:base.addingTimeInterval(10),clock:20010,awakeClock:3000)
        engine.resume(now:base.addingTimeInterval(130),clock:20130,awakeClock:3000)
        checks["manualCountdownStillCountsSleepAfterLoginCountdown"] = engine.remaining == 0 && engine.canUserStop && engine.current?.blockedSeconds == 10
        engine.stop(reason:"검증",now:base.addingTimeInterval(130),clock:20130,awakeClock:3000)
    }
    func dailyGoalTests(todaySeconds:Double) {
        let url=directory.appendingPathComponent("daily-goal-test.json")
        try? FileManager.default.removeItem(at:url)
        let goal=DailyGoalStore(storageURL:url)
        let unconfigured=goal.progress(todaySeconds:todaySeconds)
        checks["dailyGoalInitiallyUnset"] = goal.dailyGoalMinutes == 0 && !unconfigured.isConfigured && !unconfigured.isReached
        let stored=goal.setDailyGoal(minutes:90)
        checks["dailyGoalDiskRoundTrip"] = stored && DailyGoalStore(storageURL:url).dailyGoalMinutes == 90
        let before=try? Data(contentsOf:url)
        let rejected=[-1,0,1441].map { !goal.setDailyGoal(minutes:$0) }.allSatisfy{$0}
        checks["dailyGoalValidationPreservesValue"] = rejected && goal.dailyGoalMinutes == 90 && before != nil && (try? Data(contentsOf:url)) == before
        let minimumAccepted=goal.setDailyGoal(minutes:1)
        let maximumAccepted=goal.setDailyGoal(minutes:1440)
        checks["dailyGoalBoundsAccepted"] = minimumAccepted && maximumAccepted && DailyGoalStore(storageURL:url).dailyGoalMinutes == 1440
        _ = goal.setDailyGoal(minutes:60)
        // The fixture crosses midnight: only today's 30 minutes count toward
        // today's one-hour goal, not the full session's one-hour duration.
        let halfway=goal.progress(todaySeconds:todaySeconds)
        let surpassed=goal.progress(todaySeconds:4500)
        checks["dailyGoalUsesTodayAndCapsProgress"] = halfway.isConfigured && !halfway.isReached && abs(halfway.fraction-0.5)<0.001 && halfway.percent == 50 && abs(halfway.remainingSeconds-1800)<0.01 && surpassed.isReached && surpassed.fraction == 1 && surpassed.percent == 100 && surpassed.todaySeconds == 4500 && surpassed.remainingSeconds == 0
        let cleared=goal.clearDailyGoal()
        let reloaded=DailyGoalStore(storageURL:url)
        checks["dailyGoalClearPersists"] = cleared && reloaded.dailyGoalMinutes == 0 && !reloaded.progress(todaySeconds:4500).isConfigured
        let corruptURL=directory.appendingPathComponent("daily-goal-corrupt.json")
        let invalid=Data("invalid daily goal fixture".utf8)
        do {
            try invalid.write(to:corruptURL,options:.atomic)
            let corrupt=DailyGoalStore(storageURL:corruptURL)
            let rejected=corrupt.setDailyGoal(minutes:60) == false
            let after=try Data(contentsOf:corruptURL)
            checks["dailyGoalCorruptFilePreserved"] = corrupt.persistenceError != nil && rejected && after == invalid
        } catch { checks["dailyGoalCorruptFilePreserved"]=false;details["dailyGoalFixtureError"]=error.localizedDescription }
    }
    func flexibleInterfaceTests() {
        guard let content=app.mainWindow.window?.contentView,
              let settingsButton=identified("main.settings",in:content) as? NSButton else { checks["flex_ui_controls"]=false;return }
        settingsButton.performClick(nil)
        guard let settings=app.mainWindow.settingsContentView,
              let name=identified("main.selectedApp",in:settings) as? NSTextField,
              let choose=identified("main.chooseApplication",in:settings) as? NSButton,
              let minutes=identified("main.loginMinutes",in:settings) as? NSTextField,
              let save=identified("main.applyLoginMinutes",in:settings) as? NSButton,
              let close=identified("main.closeSettings",in:settings) as? NSButton else { checks["flex_ui_controls"]=false;return }
        checks["flex_ui_controls"]=name.stringValue == "스크리브너" && minutes.stringValue == "30" && choose.isEnabled
        minutes.stringValue="90";save.performClick(nil)
        checks["flex_ui_duration_saved"]=app.focusPreferences.loginMinutes == 90 && FocusPreferences(storageURL:app.focusPreferences.storageURL).loginMinutes == 90
        for invalid in ["0","721","1.5","abc",""] { minutes.stringValue=invalid;save.performClick(nil) }
        checks["flex_ui_invalid_duration_preserved"]=app.focusPreferences.loginMinutes == 90
        minutes.stringValue="45";save.performClick(nil)
        app.mainWindow.updateFocusPreferences(applicationName:"TextEdit",loginMinutes:45)
        checks["flex_ui_target_name_updates"]=name.stringValue == "TextEdit"
        app.engine.start(mode:.countdown,duration:60);app.tick()
        checks["flex_ui_target_locked_during_session"] = !choose.isEnabled
        // Duration changes are allowed but cannot shorten an active timer.
        let allocated=app.engine.current?.plannedSeconds
        minutes.stringValue="60";save.performClick(nil)
        checks["flex_ui_duration_change_keeps_active_timer"]=app.engine.current?.plannedSeconds == allocated && app.focusPreferences.loginMinutes == 60
        app.finish(reason:"검증")
        checks["flex_ui_target_unlocks_after_session"]=choose.isEnabled
        app.mainWindow.updateFocusPreferences(applicationName:"스크리브너",loginMinutes:60)
        settings.layoutSubtreeIfNeeded()
        if let window=settings.window { capture(window,name:"flex-settings") }
        if let scroll=descendants(settings).compactMap({$0 as? NSScrollView}).first,
           let document=scroll.documentView {
            checks["flex_ui_settings_scrollable"]=document.bounds.height > scroll.contentView.bounds.height && document.bounds.width <= scroll.contentView.bounds.width+1
        }
        close.performClick(nil)
        settingsButton.performClick(nil)
        if let reopened=app.mainWindow.settingsContentView,
           let field=identified("main.loginMinutes",in:reopened) as? NSTextField,
           let closeAgain=identified("main.closeSettings",in:reopened) as? NSButton {
            checks["flex_ui_reopen_keeps_duration"]=field.stringValue == "60"
            field.stringValue="30"
            (identified("main.applyLoginMinutes",in:reopened) as? NSButton)?.performClick(nil)
            closeAgain.performClick(nil)
        }
    }
    func earlyStopTests() {
        guard let content=app.mainWindow.window?.contentView else { checks["earlyStopControlsExist"]=false;return }
        let views=descendants(content)
        guard let checkbox=views.first(where:{$0.identifier?.rawValue == "main.allowEarlyStop"}) as? NSButton,
              let startStop=views.first(where:{$0.identifier?.rawValue == "main.startStop"}) as? NSButton,
              let mode=views.compactMap({$0 as? NSSegmentedControl}).first(where:{$0.accessibilityLabel() == "시간 측정 방식"}),
              let startAction=startStop.action else { checks["earlyStopControlsExist"]=false;return }
        let domain=Bundle.main.bundleIdentifier ?? "kr.personal.workmode"
        let preferencesBefore=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        mode.selectedSegment=0
        if let action=mode.action { _ = NSApp.sendAction(action,to:mode.target,from:mode) }
        let originalStart=app.mainWindow.onStart
        var capturedStart:(SessionMode,Double,Bool)?
        app.mainWindow.onStart={capturedStart=($0,$1,$2)}
        app.mainWindow.update(engine:app.engine,permission:true,guardActive:false)
        if checkbox.state != .on { checkbox.performClick(nil) }
        checkbox.performClick(nil)
        _ = NSApp.sendAction(startAction,to:startStop.target,from:startStop)
        app.mainWindow.onStart=originalStart
        let preferencesAfter=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        checks["earlyStopCheckboxFeedsStart"] = capturedStart?.0 == .countdown && capturedStart?.2 == false && !app.engine.isRunning && checkbox.state == .off
        checks["earlyStopQADoesNotWritePreferences"] = NSDictionary(dictionary:preferencesBefore).isEqual(to:preferencesAfter)

        let clock=continuousSeconds(),now=Date()
        app.engine.start(mode:.countdown,duration:60,allowsEarlyStop:false,now:now,clock:clock)
        app.tick()
        let sessionID=app.engine.current?.id
        let originalStop=app.mainWindow.onStop
        var unexpectedStops=0
        app.mainWindow.onStop={unexpectedStops += 1}
        app.requestStop()
        _ = NSApp.sendAction(startAction,to:startStop.target,from:startStop)
        app.mainWindow.onStop=originalStop
        checks["strictCountdownRefusesManualStop"] = app.engine.isRunning && !app.engine.canUserStop && app.engine.current?.id == sessionID && unexpectedStops == 0 && app.mainWindow.window?.sheets.isEmpty == true
        checks["strictCountdownDisablesControls"] = !checkbox.isEnabled && !startStop.isEnabled && !app.terminationControlsEnabled
        let reply=app.applicationShouldTerminate(NSApp)
        checks["strictCountdownRefusesNormalQuit"] = reply == .terminateCancel && app.engine.isRunning && app.engine.current?.id == sessionID && app.mainWindow.window?.sheets.isEmpty == true

        let expired=app.engine.tick(now:now.addingTimeInterval(61),clock:clock+61)
        app.tick()
        checks["strictCountdownExpiryUnlocks"] = expired && !app.engine.isRunning && app.engine.canUserStop && checkbox.isEnabled && app.terminationControlsEnabled && app.engine.current?.reason == "시간 완료"
        app.engine.start(mode:.stopwatch,duration:60,allowsEarlyStop:false)
        app.tick()
        let stopwatchCanStop=app.engine.canUserStop && startStop.isEnabled && app.terminationControlsEnabled
        app.requestStop()
        checks["stopwatchAlwaysAllowsManualStop"] = stopwatchCanStop && !app.engine.isRunning && app.engine.canUserStop
        if checkbox.state != .on { checkbox.performClick(nil) }
        app.tick()
    }
    func seedGoalThroughMainUI() {
        let expectedURL=directory.appendingPathComponent("test-state/preferences.json").standardizedFileURL
        guard app.goalStore.storageURL.standardizedFileURL == expectedURL,
              let content=app.mainWindow.window?.contentView else {
            checks["dailyGoalMainUISaves"]=false;return
        }
        let views=descendants(content)
        guard let input=views.first(where:{$0.identifier?.rawValue == "main.dailyGoalMinutes"}) as? NSTextField,
              let save=views.first(where:{$0.identifier?.rawValue == "main.saveDailyGoal"}) as? NSButton else {
            checks["dailyGoalMainUISaves"]=false;return
        }
        let toggle=views.first(where:{$0.identifier?.rawValue == "main.goalToggle"}) as? NSButton
        if input.isHiddenOrHasHiddenAncestor { toggle?.performClick(nil) }
        content.layoutSubtreeIfNeeded()
        let editorVisible = !input.isHiddenOrHasHiddenAncestor && !save.isHiddenOrHasHiddenAncestor
        input.stringValue="120"
        save.performClick(nil)
        app.tick()
        checks["dailyGoalMainUISaves"] = editorVisible && app.goalStore.dailyGoalMinutes == 120 && DailyGoalStore(storageURL:expectedURL).dailyGoalMinutes == 120
        if !input.isHiddenOrHasHiddenAncestor { toggle?.performClick(nil) }
        content.layoutSubtreeIfNeeded()
        checks["dailyGoalVisibleWhenEditorCollapsed"] = input.isHiddenOrHasHiddenAncestor && mainGoalIsVisible()
    }
    func compactInterfaceTests() {
        guard let window=app.mainWindow.window,let content=window.contentView else {
            checks["compactInterfaceExists"]=false;return
        }
        let originalTheme=HoloTheme.current
        let domain=Bundle.main.bundleIdentifier ?? "kr.personal.workmode"
        let preferencesBefore=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        defer { HoloTheme.setTheme(originalTheme,persist:false) }

        window.setContentSize(NSSize(width:350,height:600))
        content.layoutSubtreeIfNeeded()
        // AppKit may grow the fitted content a few points to retain all controls.
        checks["compactDefaultSize"] = abs(content.bounds.width-350)<1 && (600...620).contains(content.bounds.height)
        checks["dailyGoalVisibleInCompactMain"] = mainGoalIsVisible()
        capture(window,name:"main")

        guard let settingsButton=identified("main.settings",in:content) as? NSButton,
              let statisticsButton=identified("main.statisticsToggle",in:content) as? NSButton else {
            checks["compactNavigationExists"]=false;return
        }
        var themeSelections=true,themeGoalsVisible=true,themeSettingsVisible=true
        var themeImages=Set<Data>()
        for theme in ShutterTheme.allCases {
            settingsButton.performClick(nil)
            guard let settings=app.mainWindow.settingsContentView,
                  let choice=identified("main.theme.\(theme.rawValue)",in:settings) as? NSButton,
                  let close=identified("main.closeSettings",in:settings) as? NSButton else {
                themeSelections=false;themeSettingsVisible=false;continue
            }
            themeSettingsVisible = themeSettingsVisible && settings.window?.isVisible == true
            choice.performClick(nil)
            themeSelections = themeSelections && HoloTheme.current == theme
            settings.layoutSubtreeIfNeeded()
            if let settingsWindow=settings.window { capture(settingsWindow,name:"settings-\(theme.rawValue)") }
            close.performClick(nil)
            content.layoutSubtreeIfNeeded()
            themeGoalsVisible = themeGoalsVisible && mainGoalIsVisible()
            let name="main-\(theme.rawValue)"
            capture(window,name:name)
            if let data=try? Data(contentsOf:directory.appendingPathComponent(name+".png")) { themeImages.insert(data) }

            statisticsButton.performClick(nil)
            content.layoutSubtreeIfNeeded()
            let panel=identified("main.compactStatistics",in:content)
            let closeStatistics=identified("main.closeCompactStatistics",in:content) as? NSButton
            let open=app.mainWindow.statisticsVisible && panel.map { fullyVisible($0,in:content) } == true
            themeSelections = themeSelections && open && abs(content.bounds.width-662)<1
            themeGoalsVisible = themeGoalsVisible && mainGoalIsVisible()
            capture(window,name:"main-statistics-\(theme.rawValue)")
            closeStatistics?.performClick(nil)
            content.layoutSubtreeIfNeeded()
            themeSelections = themeSelections && !app.mainWindow.statisticsVisible && abs(content.bounds.width-350)<1
        }
        checks["settingsSelectAllFiveThemes"] = themeSelections && Set(ShutterTheme.allCases.map{$0.rawValue}) == Set(["hologram","pink","spring","sky","neon"])
        checks["settingsPopoverVisible"] = themeSettingsVisible
        checks["fiveThemeRendersDiffer"] = themeImages.count == ShutterTheme.allCases.count
        checks["dailyGoalVisibleAcrossThemesAndStatistics"] = themeGoalsVisible

        let previousAppearance=window.appearance
        let selectedTheme=HoloTheme.current
        HoloTheme.setTheme(.hologram,persist:false)
        window.appearance=NSAppearance(named:.aqua)
        capture(window,name:"main-hologram-light")
        window.appearance=NSAppearance(named:.darkAqua)
        capture(window,name:"main-hologram-dark")
        let lightImage=try? Data(contentsOf:directory.appendingPathComponent("main-hologram-light.png"))
        let darkImage=try? Data(contentsOf:directory.appendingPathComponent("main-hologram-dark.png"))
        checks["hologramLightAndDarkRenderDiffer"] = lightImage != nil && darkImage != nil && lightImage != darkImage
        window.appearance=previousAppearance
        HoloTheme.setTheme(selectedTheme,persist:false)

        settingsButton.performClick(nil)
        if let settings=app.mainWindow.settingsContentView,
           let login=identified("main.loginAtLaunch",in:settings) as? NSButton {
            let originalCallback=app.mainWindow.onLoginToggle
            var requested:[Bool]=[]
            app.mainWindow.onLoginToggle={ [weak self] enabled in
                requested.append(enabled)
                self?.app.mainWindow.updateLoginState(enabled:enabled,status:enabled ? "검증용 자동 실행 켜짐" : "검증용 자동 실행 꺼짐")
                return nil
            }
            app.mainWindow.updateLoginState(enabled:false,status:"검증용 자동 실행 꺼짐")
            login.performClick(nil)
            let enabledShown=login.state == .on
            login.performClick(nil)
            checks["loginSettingCallbackAndDisplay"] = requested == [true,false] && enabledShown && login.state == .off
            app.mainWindow.onLoginToggle=originalCallback
            (identified("main.closeSettings",in:settings) as? NSButton)?.performClick(nil)
        } else { checks["loginSettingCallbackAndDisplay"]=false }

        let safeLogin=LoginLaunchController(safeMode:true)
        let qaLogin=LoginLaunchController(safeMode:false)
        checks["qaCannotRegisterLoginItem"] = [safeLogin,qaLogin].allSatisfy {
            !$0.isEnabled && $0.enableOnFirstInstalledLaunch() == nil && $0.setEnabled(true) != nil && $0.setEnabled(false) != nil
        }
        let preferencesAfter=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        checks["themeAndLoginQADoNotWritePreferences"] = NSDictionary(dictionary:preferencesBefore).isEqual(to:preferencesAfter)

        compactWindowSizeTests()
        app.mainWindow.showStatistics()
        content.layoutSubtreeIfNeeded()
        let period=identified("main.compactStatisticsPeriod",in:content) as? NSSegmentedControl
        period?.selectedSegment=1
        if let period,let action=period.action { _ = NSApp.sendAction(action,to:period.target,from:period) }
        let statisticsText=identified("main.compactStatistics",in:content).map { descendants($0).compactMap{($0 as? NSTextField)?.stringValue}.joined(separator:"\n") } ?? ""
        checks["compactStatisticsThirtyDaySelection"] = period?.selectedSegment == 1 && statisticsText.contains("최근 30일") && statisticsText.contains("하루 평균")
        capture(window,name:"statistics-compact-30-days")
        period?.selectedSegment=0
        if let period,let action=period.action { _ = NSApp.sendAction(action,to:period.target,from:period) }
        (identified("main.closeCompactStatistics",in:content) as? NSButton)?.performClick(nil)
        content.layoutSubtreeIfNeeded()
        checks["compactStatisticsCloses"] = !app.mainWindow.statisticsVisible && abs(content.bounds.width-350)<1 && mainGoalIsVisible()
        window.setContentSize(NSSize(width:350,height:600))
        HoloTheme.setTheme(originalTheme,persist:false)
        app.tick()
        capture(window,name:"main")
        details["compactInterfaceScope"]="QA 저장소에서 목표·통계·테마·설정 화면을 검증했습니다. 로그인 토글은 임시 콜백만 실행했으며, 시스템 로그인 등록과 실제 앱 차단은 실행하지 않았습니다."
    }

    private func timerLayoutTests() {
        guard let window=app.mainWindow.window,let content=window.contentView,
              let mode=descendants(content).compactMap({$0 as? NSSegmentedControl}).first(where:{$0.accessibilityLabel() == "시간 측정 방식"}),
              let modeAction=mode.action,
              let start=identified("main.startStop",in:content) as? NSButton,let startAction=start.action else {
            checks["timerLayoutControlsExist"]=false;return
        }
        let originalMode=mode.selectedSegment
        let originalStart=app.mainWindow.onStart
        defer {
            app.mainWindow.onStart=originalStart
            mode.selectedSegment=originalMode
            _ = NSApp.sendAction(modeAction,to:mode.target,from:mode)
        }
        mode.selectedSegment=0
        _ = NSApp.sendAction(modeAction,to:mode.target,from:mode)
        content.layoutSubtreeIfNeeded()
        let anchorIDs=["main.startStop","main.allowEarlyStop","main.goalSection","main.search","main.drawer","main.notes"]
        let frames=anchorIDs.compactMap{identified($0,in:content).map{content.convert($0.bounds,from:$0)}}
        var capturedDuration=0.0,presetsWork=true,presetsFit=true
        var lastMaxX:CGFloat = -1
        app.mainWindow.onStart={ _,duration,_ in capturedDuration=duration }
        for value in [3,10,25,50,90] {
            guard let preset=identified("main.preset.\(value)",in:content) as? NSButton else { presetsWork=false;presetsFit=false;continue }
            let rect=content.convert(preset.bounds,from:preset)
            presetsFit = presetsFit && fullyVisible(preset,in:content) && rect.minX>=lastMaxX && preset.title == "\(value)분"
            lastMaxX=rect.maxX
            preset.performClick(nil)
            _ = NSApp.sendAction(startAction,to:start.target,from:start)
            presetsWork = presetsWork && capturedDuration == Double(value*60)
        }
        capture(window,name:"timer-five-presets")
        mode.selectedSegment=1
        _ = NSApp.sendAction(modeAction,to:mode.target,from:mode)
        content.layoutSubtreeIfNeeded()
        let stopwatchFrames=anchorIDs.compactMap{identified($0,in:content).map{content.convert($0.bounds,from:$0)}}
        let hiddenIDs=[3,10,25,50,90].map{"main.preset.\($0)"}+["main.duration"]
        checks["stopwatchKeepsTimerSectionPositions"]=frames.count == anchorIDs.count && frames == stopwatchFrames
        checks["stopwatchPresetControlsHidden"]=hiddenIDs.allSatisfy{identified($0,in:content)?.isHiddenOrHasHiddenAncestor == true}
        checks["fiveTimerPresetsFitAndStartCorrectDurations"]=presetsWork && presetsFit && !app.engine.isRunning
        capture(window,name:"stopwatch-matching-spacing")
    }

    private func automaticInterfaceTests() {
        guard let window=app.mainWindow.window,let content=window.contentView,
              let toggle=identified("main.automaticEnabled",in:content) as? NSButton,
              let today=identified("main.automaticToday",in:content) as? NSTextField,
              let state=identified("main.automaticStatus",in:content) as? NSTextField,
              let settingsButton=identified("main.settings",in:content) as? NSButton else {
            checks["automaticControlsExist"]=false;return
        }
        let domain=Bundle.main.bundleIdentifier ?? "kr.personal.workmode"
        let before=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        app.tick()
        let initial=app.automatic.enabled
        toggle.performClick(nil)
        let changed=app.automatic.enabled != initial && (toggle.state == .on) == app.automatic.enabled
        toggle.performClick(nil)
        checks["automaticToggleChangesEngine"]=changed && app.automatic.enabled == initial
        settingsButton.performClick(nil)
        if let settings=app.mainWindow.settingsContentView,
           let idle=identified("main.automaticIdleMinutes",in:settings) as? NSSegmentedControl,
           let action=idle.action {
            var values=true
            for (index,minutes) in [3,5,10].enumerated() {
                idle.selectedSegment=index
                _=NSApp.sendAction(action,to:idle.target,from:idle)
                values=values && app.automatic.idleLimit == Double(minutes*60)
            }
            idle.selectedSegment=1;_=NSApp.sendAction(action,to:idle.target,from:idle)
            checks["automaticIdleSettingsChangeEngine"]=values && app.automatic.idleLimit == 300
            (identified("main.closeSettings",in:settings) as? NSButton)?.performClick(nil)
        } else { checks["automaticIdleSettingsChangeEngine"]=false }
        app.mainWindow.updateAutomatic(enabled:true,status:"자동 기록 중",todaySeconds:754,segmentSeconds:214,idleMinutes:5,isRecording:true,isFocusRunning:false)
        content.layoutSubtreeIfNeeded()
        checks["automaticTotalAndStatusVisible"]=today.stringValue == "12분" && state.stringValue == "자동 기록 중" && fullyVisible(today,in:content) && fullyVisible(toggle,in:content) && fullyVisible(state,in:content)
        let goal=identified("main.goalSection",in:content)
        let totalRect=content.convert(today.bounds,from:today)
        let startControl=identified("main.startStop",in:content)
        let startRect=startControl.map{content.convert($0.bounds,from:$0)} ?? .zero
        checks["automaticIntegratedBelowTimer"]=goal.map{fullyVisible($0,in:content) && $0.isDescendant(of:content)} == true && totalRect.maxY < startRect.minY
        app.mainWindow.updateAutomatic(enabled:true,status:"스크리브너 작업 기록 중",todaySeconds:45240,segmentSeconds:754,idleMinutes:5,isRecording:true,isFocusRunning:false)
        content.layoutSubtreeIfNeeded()
        checks["automaticLongTotalFits"]=fullyVisible(today,in:content) && fullyVisible(toggle,in:content) && !content.convert(today.bounds,from:today).intersects(content.convert(toggle.bounds,from:toggle))
        app.tick()
        let original=HoloTheme.current,appearance=HoloTheme.appearance
        HoloTheme.setTheme(.hologram,persist:false)
        capture(window,name:"automatic-hologram")
        HoloTheme.setTheme(.neon,persist:false)
        var alwaysDark=true
        for mode in GlodanceAppearance.allCases {
            HoloTheme.setAppearance(mode,persist:false)
            alwaysDark=alwaysDark && window.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        }
        checks["neonAlwaysUsesDarkNativeControls"]=alwaysDark
        capture(window,name:"automatic-neon")
        HoloTheme.setTheme(.hologram,persist:false)
        checks["neonRestoresChosenAppearance"]=HoloTheme.appearance == .dark && NSApp.appearance?.name == .darkAqua
        HoloTheme.setAppearance(.system,persist:false)
        checks["leavingNeonRestoresSystemAppearance"]=NSApp.appearance == nil
        HoloTheme.setAppearance(appearance,persist:false);HoloTheme.setTheme(original,persist:false)
        app.tick()
        checks["automaticQADoesNotWriteUserPreferences"]=NSDictionary(dictionary:before).isEqual(to:UserDefaults.standard.persistentDomain(forName:domain) ?? [:])
    }

    private func appearanceTests() {
        guard let window=app.mainWindow.window,let content=window.contentView,
              let settingsButton=identified("main.settings",in:content) as? NSButton else {
            checks["appAppearanceControlsExist"]=false;return
        }
        let original=HoloTheme.appearance
        let originalTheme=HoloTheme.current
        let domain=Bundle.main.bundleIdentifier ?? "kr.personal.workmode"
        let preferencesBefore=UserDefaults.standard.persistentDomain(forName:domain) ?? [:]
        let globalBefore=UserDefaults.standard.persistentDomain(forName:UserDefaults.globalDomain) ?? [:]
        defer { HoloTheme.setAppearance(original,persist:false) }
        settingsButton.performClick(nil)
        guard let settings=app.mainWindow.settingsContentView,
              let control=identified("main.appearance",in:settings) as? NSSegmentedControl,
              let action=control.action else {
            checks["appAppearanceControlsExist"]=false;return
        }
        var inherits=true,selection=true
        for mode in [GlodanceAppearance.dark,.light,.system] {
            control.selectedSegment=GlodanceAppearance.allCases.firstIndex(of:mode)!
            _ = NSApp.sendAction(action,to:control.target,from:control)
            settings.layoutSubtreeIfNeeded()
            let expected: NSAppearance.Name = mode == .dark ? .darkAqua : .aqua
            selection = selection && HoloTheme.appearance == mode && HoloTheme.current == originalTheme
            if mode == .system { selection = selection && NSApp.appearance == nil }
            else {
                let windows=[window,settings.window,app.stats.window,app.drawer.window,app.research.window].compactMap{$0}
                inherits = inherits && windows.count == 5 && windows.allSatisfy {
                    $0.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == expected
                }
                let laterWindow=NSWindow(contentRect:NSRect(x:0,y:0,width:100,height:100),styleMask:.titled,backing:.buffered,defer:false)
                laterWindow.isReleasedWhenClosed=false
                inherits = inherits && laterWindow.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == expected
                laterWindow.close()
                if mode == .dark {
                    capture(window,name:"app-only-dark-main")
                    if let popover=settings.window { capture(popover,name:"app-only-dark-settings") }
                    capture(app.drawer.window!,name:"app-only-dark-drawer")
                    capture(app.stats.window!,name:"app-only-dark-statistics")
                }
            }
        }
        checks["appAppearanceSelectionPreservesColorTheme"]=selection
        checks["appAppearancePropagatesToAllWindows"]=inherits
        checks["appAppearanceSettingsFit"]=fullyVisible(control,in:settings) && settings.bounds.height <= 660
        (identified("main.closeSettings",in:settings) as? NSButton)?.performClick(nil)
        checks["appAppearanceDoesNotChangeMacSettings"]=NSDictionary(dictionary:globalBefore).isEqual(to:UserDefaults.standard.persistentDomain(forName:UserDefaults.globalDomain) ?? [:])
        checks["appAppearanceQADoesNotWritePreferences"]=NSDictionary(dictionary:preferencesBefore).isEqual(to:UserDefaults.standard.persistentDomain(forName:domain) ?? [:])
    }

    private func compactWindowSizeTests() {
        guard let window=app.mainWindow.window,let content=window.contentView else {
            checks["compactWindowHeightBounds"]=false;return
        }
        let minimum=max(1,window.contentMinSize.height)
        let maximum=window.contentMaxSize.height
        let boundedMaximum=maximum.isFinite && maximum<1400 ? maximum : max(minimum,900)
        var layouts=true
        var sizes:[[String:Any]]=[]
        for (name,height) in [("main-small",minimum),("main-tall",boundedMaximum)] {
            window.setContentSize(NSSize(width:350,height:height))
            content.layoutSubtreeIfNeeded()
            let start=identified("main.startStop",in:content)
            let settings=identified("main.settings",in:content)
            layouts = layouts && mainGoalIsVisible() && start.map{fullyVisible($0,in:content)} == true && settings.map{fullyVisible($0,in:content)} == true
            sizes.append(["name":name,"width":content.bounds.width,"height":content.bounds.height])
            capture(window,name:name)
            app.mainWindow.showStatistics()
            content.layoutSubtreeIfNeeded()
            let panel=identified("main.compactStatistics",in:content)
            let close=identified("main.closeCompactStatistics",in:content) as? NSButton
            layouts = layouts && app.mainWindow.statisticsVisible && panel.map{fullyVisible($0,in:content)} == true && close.map{fullyVisible($0,in:content)} == true && mainGoalIsVisible()
            capture(window,name:name+"-statistics")
            close?.performClick(nil)
        }
        checks["compactWindowHeightBounds"] = layouts && minimum>1 && boundedMaximum>=minimum
        details["compactWindowCaptureSizes"]=sizes
        window.setContentSize(NSSize(width:350,height:600))
    }

    private func mainGoalIsVisible()->Bool {
        guard let content=app.mainWindow.window?.contentView,
              let goal=identified("main.goalSection",in:content),
              let progress=identified("main.dailyGoalProgress",in:content) else { return false }
        return fullyVisible(goal,in:content) && fullyVisible(progress,in:content)
    }

    private func identified(_ id:String,in view:NSView)->NSView? {
        ([view]+descendants(view)).first{$0.identifier?.rawValue == id}
    }

    private func fullyVisible(_ view:NSView,in content:NSView)->Bool {
        let rect=content.convert(view.bounds,from:view)
        guard !view.isHiddenOrHasHiddenAncestor,view.alphaValue>0.01,rect.width>0,rect.height>0,
              content.bounds.insetBy(dx:-1,dy:-1).contains(rect) else { return false }
        var ancestor=view.superview
        while let parent=ancestor,parent !== content {
            if parent is NSClipView,!parent.bounds.insetBy(dx:-1,dy:-1).contains(parent.convert(view.bounds,from:view)) { return false }
            ancestor=parent.superview
        }
        return true
    }

    func coverPreviewTests() {
        // Regression: transparent native menu bars must retain their original
        // backdrop while the Dock, side margins and negative-origin displays stay covered.
        let displayCases: [(NSRect, NSRect, CGFloat, CGFloat, CGFloat)] = [
            (NSRect(x:0,y:0,width:1440,height:900), NSRect(x:0,y:68,width:1440,height:808), 0, 24, 876),
            (NSRect(x:0,y:0,width:1512,height:982), NSRect(x:0,y:70,width:1512,height:874), 38, 24, 944),
            (NSRect(x:-1920,y:-200,width:1920,height:1080), NSRect(x:-1852,y:-200,width:1852,height:1056), 0, 24, 856),
            (NSRect(x:0,y:0,width:1440,height:900), NSRect(x:0,y:0,width:1440,height:900), 0, 24, 876)
        ]
        checks["coverLeavesNativeMenuBarVisible"] = displayCases.allSatisfy { screen, visible, safeTop, menuHeight, expectedTop in
            let cover = FocusGuard.coverFrame(screenFrame:screen,visibleFrame:visible,safeTopInset:safeTop,menuBarHeight:menuHeight)
            return cover.maxY == expectedTop && cover.minY == screen.minY && cover.minX == screen.minX && cover.width == screen.width
        }
        let previewGuard=FocusGuard(safeMode:true)
        var actions:[String:Int]=[:]
        previewGuard.onOpenTargetApp={actions["cover-scrivener",default:0] += 1}
        previewGuard.onOpenSearch={actions["cover-search",default:0] += 1}
        previewGuard.onOpenDrawer={actions["cover-drawer",default:0] += 1}
        previewGuard.onOpenNotes={actions["cover-notes",default:0] += 1}
        var controlsOpened=0
        previewGuard.onShowControls={controlsOpened += 1}
        previewGuard.updateDisplay(timerText:"타이머 12:34",goalText:"오늘 30분 / 목표 1시간 · 50%")
        let sizes:[(String,NSSize)]=[("cover",NSSize(width:960,height:640)),("cover-small",NSSize(width:530,height:470))]
        let ids=Set(["cover-scrivener","cover-search","cover-drawer","cover-notes"])
        var windows:[NSWindow]=[]
        var allVisible=true,allAccessible=true,rendered=true
        var toolbarTargets=true,toolbarAccessible=true,iconsAcceptFirstClick=true
        for (name,size) in sizes {
            guard let window=previewGuard.makeCoverPreview(size:size),let content=window.contentView else {
                allVisible=false;rendered=false;continue
            }
            windows.append(window)
            content.layoutSubtreeIfNeeded()
            let buttons=descendants(content).compactMap{$0 as? NSButton}.filter{ids.contains($0.identifier?.rawValue ?? "")}
            iconsAcceptFirstClick = iconsAcceptFirstClick && buttons.count == ids.count && buttons.allSatisfy { $0.acceptsFirstMouse(for:nil) && !$0.mouseDownCanMoveWindow }
            if let open=identified("cover-open-controls",in:content) as? NSButton,
               let bar=open.superview,let parent=bar.superview,
               let timer=identified("cover-timer",in:bar),let goal=identified("cover-goal",in:bar) {
                let timerRect=bar.convert(timer.bounds,from:timer)
                let goalRect=bar.convert(goal.bounds,from:goal)
                let searchButtons=buttons.filter{$0.identifier?.rawValue != "cover-scrivener"}
                let iconsRight=searchButtons.map{bar.convert($0.bounds,from:$0).maxX}.max() ?? 0
                let points=[NSPoint(x:timerRect.midX,y:timerRect.midY),
                            NSPoint(x:goalRect.midX,y:goalRect.midY),
                            NSPoint(x:(iconsRight+timerRect.minX)/2,y:bar.bounds.midY),
                            NSPoint(x:5,y:bar.bounds.midY)]
                toolbarTargets = toolbarTargets && points.allSatisfy { bar.hitTest(parent.convert($0,from:bar)) === open }
                toolbarTargets = toolbarTargets && searchButtons.count == 3 && searchButtons.allSatisfy {
                    let point=parent.convert(NSPoint(x:$0.bounds.midX,y:$0.bounds.midY),from:$0)
                    return bar.hitTest(point) === $0
                }
                toolbarAccessible = toolbarAccessible && open.accessibilityLabel() == "글로댄스 열기" && open.acceptsFirstMouse(for:nil) && !open.mouseDownCanMoveWindow
                open.performClick(nil)
            } else { toolbarTargets=false;toolbarAccessible=false }
            var rects:[NSRect]=[]
            allVisible = allVisible && buttons.count == ids.count && !window.isVisible
            for button in buttons {
                let rect=content.convert(button.bounds,from:button)
                allVisible = allVisible && !button.isHiddenOrHasHiddenAncestor && content.bounds.insetBy(dx:-1,dy:-1).contains(rect) && rect.width>=30 && rect.height>=30 && !rects.contains(where:{$0.intersects(rect)})
                allAccessible = allAccessible && !(button.accessibilityLabel() ?? "").isEmpty
                rects.append(rect)
                if name == "cover" { button.performClick(nil) }
            }
            let imageURL=directory.appendingPathComponent(name+".png")
            try? FileManager.default.removeItem(at:imageURL)
            capture(window,name:name)
            if let data=try? Data(contentsOf:imageURL),let image=NSBitmapImageRep(data:data) {
                rendered = rendered && image.pixelsWide>0 && image.pixelsHigh>0
            } else { rendered=false }
        }
        checks["coverPreviewLayout"] = allVisible && allAccessible && rendered
        checks["coverPreviewIconActions"] = ids.allSatisfy{actions[$0] == 1} && actions.count == ids.count && !previewGuard.isEnabled
        checks["miniBarLabelsAndEmptySpaceOpenControls"] = toolbarTargets
        checks["miniBarAccessibleFirstClick"] = toolbarAccessible
        checks["coverIconFirstClick"] = iconsAcceptFirstClick
        checks["miniBarOpenActionKeepsGuardPreviewSafe"] = controlsOpened == sizes.count && !previewGuard.isEnabled
        previewGuard.updateDisplay(timerText:"스톱워치 01:23",goalText:"오늘 1시간 15분 / 목표 1시간 · 달성")
        checks["coverPreviewDisplayUpdates"] = windows.count == sizes.count && windows.allSatisfy { window in
            guard let content=window.contentView else{return false}
            let fields=descendants(content).compactMap{$0 as? NSTextField}
            return fields.first(where:{$0.identifier?.rawValue == "cover-timer"})?.stringValue == "스톱워치 01:23" && fields.first(where:{$0.identifier?.rawValue == "cover-goal"})?.stringValue == "오늘 1시간 15분 / 목표 1시간 · 달성"
        }
        let originalTheme=HoloTheme.current
        var blackAcrossThemes=true
        if let cover=windows.first {
            for theme in ShutterTheme.allCases {
                HoloTheme.setTheme(theme,persist:false)
                let name="cover-\(theme.rawValue)"
                capture(cover,name:name)
                guard let data=try? Data(contentsOf:directory.appendingPathComponent(name+".png")),
                      let bitmap=NSBitmapImageRep(data:data),bitmap.pixelsWide>20,bitmap.pixelsHigh>20 else {
                    blackAcrossThemes=false;continue
                }
                for point in [(8,8),(bitmap.pixelsWide-9,8),(8,bitmap.pixelsHigh-9),(bitmap.pixelsWide-9,bitmap.pixelsHigh-9)] {
                    guard let color=bitmap.colorAt(x:point.0,y:point.1)?.usingColorSpace(.deviceRGB) else {
                        blackAcrossThemes=false;continue
                    }
                    blackAcrossThemes = blackAcrossThemes && color.redComponent<0.01 && color.greenComponent<0.01 && color.blueComponent<0.01 && color.alphaComponent>0.99
                }
            }
        } else { blackAcrossThemes=false }
        HoloTheme.setTheme(originalTheme,persist:false)
        checks["coverRemainsBlackAcrossAllThemes"] = blackAcrossThemes && !previewGuard.isEnabled
        details["coverPreviewScope"]="동일한 가림 화면 구성요소를 일반 창에 그려 검증했습니다. 실제 앱 차단과 다른 앱 위의 화면 배치는 실행하지 않았습니다."
        windows.forEach{$0.close()}
    }
    private func balancedNeonVisuals() {
        let originalTheme = HoloTheme.current
        HoloTheme.setTheme(.neon, persist:false)
        app.stats.showStatistics()
        if let window = app.stats.window { capture(window, name:"statistics-neon") }
        let previewStore = SessionStore(storageURL:directory.appendingPathComponent("neon-visual/sessions.json"))
        let engine = SessionEngine(store:previewStore)
        let start = Date().addingTimeInterval(-1530)
        engine.start(mode:.countdown, duration:3000, now:start, clock:0)
        engine.tick(now:start.addingTimeInterval(1530), clock:1530)
        let preview = MainWindowController(safeMode:true, goalStore:app.goalStore, store:app.store)
        preview.update(engine:engine, permission:true, guardActive:true)
        preview.updateAutomatic(enabled:true, status:"스크리브너를 기다려요", todaySeconds:app.store.dailyTotals(days:1).last?.seconds ?? 0, segmentSeconds:0, idleMinutes:5, isRecording:false, isFocusRunning:true)
        preview.showStatistics()
        if let window = preview.window { capture(window,name:"neon-partial-ring"); window.close() }
        HoloTheme.setTheme(originalTheme, persist:false)
    }
    private func descendants(_ view:NSView)->[NSView] { view.subviews.flatMap{[$0]+descendants($0)} }
    func drawerTests() {
        do {
            let dir=directory.appendingPathComponent("drawer-test")
            try? FileManager.default.removeItem(at:dir)
            let store=try ImageDrawerStore(storageURL:dir)
            let image=NSImage(size:NSSize(width:480,height:320),flipped:false) { rect in
                NSColor(calibratedRed:0.82,green:0.87,blue:0.90,alpha:1).setFill();rect.fill()
                NSColor(calibratedRed:0.20,green:0.36,blue:0.44,alpha:1).setFill();NSBezierPath(ovalIn:rect.insetBy(dx:95,dy:40)).fill();return true
            }
            let data=NSBitmapImageRep(data:image.tiffRepresentation!)!.representation(using:.png,properties:[:])!
            let source=directory.appendingPathComponent("temporary-source.png");try data.write(to:source)
            let item=try store.importImage(from:source)
            try FileManager.default.removeItem(at:source)
            let loaded=try ImageDrawerStore(storageURL:dir)
            checks["drawerSurvivesOriginalRemoval"] = loaded.items.count == 1 && NSImage(contentsOf:loaded.imageURL(for:item)) != nil
            do { _ = try loaded.importImage(data:Data("not an image".utf8));checks["drawerRejectsInvalidImage"]=false } catch { checks["drawerRejectsInvalidImage"]=true }
            try loaded.delete(id:item.id)
            checks["drawerDeletePersists"] = try ImageDrawerStore(storageURL:dir).items.isEmpty
            let visibleURL=directory.appendingPathComponent("test-state/images")
            app.drawer.window?.close()
            try? FileManager.default.removeItem(at:visibleURL)
            let visible=try ImageDrawerStore(storageURL:visibleURL)
            _ = try visible.importImage(data:data,title:"검증용 이미지")
            // Recreate only the QA drawer to verify a reopened controller reads disk.
            app.drawer=DrawerWindowController(storageURL:visible.storageURL,onReturn:{ [weak app] in app?.showMain() })
        } catch { details["drawerError"]=error.localizedDescription;checks["drawerDiskRoundTrip"]=false }
    }
    func capture(_ window:NSWindow,name:String) {
        let imageURL=directory.appendingPathComponent(name+".png")
        try? FileManager.default.removeItem(at:imageURL)
        guard let view=window.contentView else { checks["capture.\(name).hasPixels"]=false;return }
        // Native caching of this transparent root can otherwise clear the full
        // bitmap when an unclipped scroll-view descendant draws. Snapshot each
        // native view inside its own bounds, then restore every original flag.
        // Layout and visibility are checked separately before taking the image.
        let clipping=([view]+descendants(view)).map{($0,$0.clipsToBounds)}
        clipping.forEach{$0.0.clipsToBounds=true}
        defer {
            clipping.forEach { item in item.0.clipsToBounds=item.1;item.0.needsDisplay=true }
            let restored=clipping.allSatisfy{$0.0.clipsToBounds == $0.1}
            checks["captureClippingFlagsRestored"]=(checks["captureClippingFlagsRestored"] ?? true) && restored
        }
        // Enlarging a layer-backed window can temporarily leave its backing
        // store empty. Let AppKit commit that resize before caching its pixels.
        // This only runs against QA windows and never captures another app.
        var lastBitmap:NSBitmapImageRep?
        var valid=false
        var attempts=0
        for attempt in 0..<3 {
            attempts=attempt+1
            view.layoutSubtreeIfNeeded()
            ([view]+descendants(view)).forEach{$0.needsDisplay=true}
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until:Date().addingTimeInterval(attempt == 0 ? 0.025 : 0.05))
            view.layoutSubtreeIfNeeded();window.displayIfNeeded();CATransaction.flush()
            guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {continue}
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in:view.bounds,to:rep)
            }
            lastBitmap=rep
            valid=hasVisiblePixels(rep)
            if valid {break}
        }
        if let rep=lastBitmap,let data=rep.representation(using:.png,properties:[:]) {
            do {try data.write(to:imageURL)} catch {valid=false}
            details["capture.\(name)"]=["width":rep.pixelsWide,"height":rep.pixelsHigh,"attempts":attempts,"hasPixels":valid,"method":"native-cache-bounded-clipping"]
        } else {valid=false}
        checks["capture.\(name).hasPixels"]=valid
    }
    private func hasVisiblePixels(_ bitmap:NSBitmapImageRep)->Bool {
        guard bitmap.pixelsWide>0,bitmap.pixelsHigh>0 else {return false}
        var visible=0,total=0
        for y in stride(from:0,to:bitmap.pixelsHigh,by:max(1,bitmap.pixelsHigh/32)) {
            for x in stride(from:0,to:bitmap.pixelsWide,by:max(1,bitmap.pixelsWide/32)) {
                total += 1
                if let color=bitmap.colorAt(x:x,y:y),color.alphaComponent>0.1 {visible += 1}
            }
        }
        return visible>0 && Double(visible)/Double(max(1,total))>0.1
    }
    func save(_ image:NSImage,name:String) { if let tiff=image.tiffRepresentation,let rep=NSBitmapImageRep(data:tiff),let data=rep.representation(using:.png,properties:[:]) {try? data.write(to:directory.appendingPathComponent(name+".png"))} }
    func json<T:Encodable>(_ object:T)->Any { (try? JSONSerialization.jsonObject(with:JSONEncoder().encode(object))) ?? "encoding error" }
    func finish() {
        guard !finished else{return};finished=true
        details["checks"]=checks;details["allPassed"]=checks.values.allSatisfy{$0};details["realBlockingTested"]=false
        details["accessibilityGranted"]=app.focusGuard.hasPermission
        if let data=try? JSONSerialization.data(withJSONObject:details,options:[.prettyPrinted,.sortedKeys]) {try? data.write(to:directory.appendingPathComponent("qa-report.json"));print(String(data:data,encoding:.utf8)!)}
        if CommandLine.arguments.contains("--qa-hold") { app.showMain() } else { NSApp.terminate(nil) }
    }
}
