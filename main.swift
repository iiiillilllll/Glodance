import AppKit
import ApplicationServices
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    let qaDirectory: URL?
    let store: SessionStore
    let engine: SessionEngine
    let automatic: AutomaticRecordingEngine
    let goalStore: DailyGoalStore
    let focusGuard: FocusGuard
    let mainWindow: MainWindowController
    let loginLaunch: LoginLaunchController
    let loginFocus: LoginFocusController?
    let focusPreferences: FocusPreferences
    let powerLog: PowerEventLog
    private var loginSession: LoginSessionIdentity?
    private var loginSleepGate = LoginSleepGate()
    private var appliedLoginPause: Bool?
    private struct LoginPauseTransition {
        let paused: Bool
        let now: Date
        let clock: Double
        let awakeClock: Double
        let snapshot: LoginSleepSnapshot
    }
    private var pendingLoginPause: LoginPauseTransition?
    private var loginFocusSettled = false
    private var loginFocusRunning = false
    private var terminatingForSystem = false
    private var nextLoginAttemptClock = 0.0
    var research: ResearchWindowController!
    var drawer: DrawerWindowController!
    var stats: StatisticsWindowController!
    private var statusItem: NSStatusItem!
    private var terminationMenuItems: [NSMenuItem] = []
    private var stopMenuItem: NSMenuItem?
    private var automaticMenuItem: NSMenuItem?
    private static let automaticEnabledKey = "glodanceAutomaticRecordingV1"
    private static let idleMinutesKey = "glodanceAutomaticIdleMinutesV1"
    private var idleMinutes = 5
    var terminationControlsEnabled: Bool { engine.canUserStop && terminationMenuItems.allSatisfy { $0.isEnabled } }
    private var ticker: Timer?
    private var notifications: [NSObjectProtocol] = []
    private var suspensionReasons = Set<String>()
    private var starting = false
    private var lastStatsRefresh = 0.0
    private var observesRealActivity: Bool { qaDirectory == nil || CommandLine.arguments.contains("--qa-live-recording") }
    var qaRunner: QARunner?
    var menuBarTitle: String { statusItem?.button?.title ?? "" }
    init(qaDirectory: URL?) {
        self.qaDirectory=qaDirectory
        if let qaDirectory {
            try? FileManager.default.removeItem(at:qaDirectory.appendingPathComponent("test-state", isDirectory:true))
        }
        focusPreferences=FocusPreferences(storageURL:qaDirectory?.appendingPathComponent("test-state/focus-preferences.json"))
        store=SessionStore(storageURL:qaDirectory?.appendingPathComponent("test-state/sessions.json"))
        engine=SessionEngine(store:store)
        automatic=AutomaticRecordingEngine(store:store)
        if qaDirectory == nil {
            automatic.enabled = UserDefaults.standard.object(forKey: Self.automaticEnabledKey) as? Bool ?? true
            let saved = UserDefaults.standard.integer(forKey: Self.idleMinutesKey)
            idleMinutes = [3,5,10].contains(saved) ? saved : 5
        }
        automatic.idleLimit = Double(idleMinutes * 60)
        // A short threshold is available only in an explicitly isolated live
        // verification run, so real inactivity can be tested without altering
        // the user's preferences or history.
        if qaDirectory != nil, CommandLine.arguments.contains("--qa-live-recording"),
           let argument=CommandLine.arguments.first(where:{$0.hasPrefix("--qa-idle-seconds=")}),
           let seconds=Double(argument.dropFirst("--qa-idle-seconds=".count)), (1...10).contains(seconds) {
            automatic.idleLimit=seconds
        }
        goalStore=DailyGoalStore(storageURL:qaDirectory?.appendingPathComponent("test-state/preferences.json"))
        HoloTheme.configure(safeMode:qaDirectory != nil)
        focusGuard=FocusGuard(safeMode:qaDirectory != nil)
        loginLaunch=LoginLaunchController(safeMode:qaDirectory != nil)
        loginFocus=qaDirectory == nil ? LoginFocusController() : nil
        powerLog=PowerEventLog(url:qaDirectory?.appendingPathComponent("test-state/power-events.jsonl"))
        mainWindow=MainWindowController(safeMode:qaDirectory != nil,goalStore:goalStore,store:store)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(qaDirectory == nil ? .regular : .accessory)
        applyFocusPreferences()
        installMenus()
        research=ResearchWindowController(safeMode:qaDirectory != nil,onReturn:{ [weak self] in self?.goToWriting() })
        research.onShowDrawer={ [weak self] in self?.showDrawer() }
        drawer=DrawerWindowController(storageURL:qaDirectory?.appendingPathComponent("test-state/images"),onReturn:{ [weak self] in self?.goToWriting() })
        stats=StatisticsWindowController(store:store,goalStore:goalStore,onReturn:{ [weak self] in self?.showMain() })
        mainWindow.onStart={ [weak self] mode,duration,allowsEarlyStop in
            guard let self else { return }
            if self.loginSession != nil && !self.loginFocusSettled {
                self.nextLoginAttemptClock=0;self.attemptLoginFocus();return
            }
            self.start(mode:mode,duration:duration,allowsEarlyStop:allowsEarlyStop)
        }
        mainWindow.onStop={ [weak self] in self?.requestStop() }
        mainWindow.onPermission={ [weak self] in self?.permission() }
        mainWindow.onSearch={ [weak self] in self?.showSearch() }
        mainWindow.onDrawer={ [weak self] in self?.showDrawer() }
        mainWindow.onStats={ [weak self] in self?.showStats() }
        mainWindow.onTargetApp={ [weak self] in self?.goToWriting() }
        mainWindow.onChooseApplication={ [weak self] in self?.chooseApplication() }
        mainWindow.onLoginMinutesChanged={ [weak self] minutes in
            guard let self else { return nil }
            do {
                try self.focusPreferences.setLoginMinutes(minutes)
                self.applyFocusPreferences()
                return nil
            } catch { return error.localizedDescription }
        }
        mainWindow.onNotes={ [weak self] in self?.showNotes() }
        mainWindow.onGoalChanged={ [weak self] in self?.tick();self?.stats?.refresh() }
        mainWindow.onAutoEnabledChanged={ [weak self] enabled in self?.setAutomaticEnabled(enabled) }
        mainWindow.onIdleMinutesChanged={ [weak self] minutes in self?.setIdleMinutes(minutes) }
        mainWindow.onLoginToggle={ [weak self] enabled in
            guard let self else { return nil }
            let error=self.loginLaunch.setEnabled(enabled)
            self.mainWindow.updateLoginState(enabled:self.loginLaunch.isEnabled,status:error ?? self.loginLaunch.statusText)
            return error
        }
        mainWindow.onMinimize={ [weak self] in if self?.engine.isRunning == true && self?.qaDirectory == nil { self?.focusGuard.showLauncher() } }
        focusGuard.onShowControls={ [weak self] in self?.mainWindow.showMain() }
        focusGuard.onOpenTargetApp={ [weak self] in self?.goToWriting() }
        focusGuard.onOpenSearch={ [weak self] in self?.showSearch() }
        focusGuard.onOpenDrawer={ [weak self] in self?.showDrawer() }
        focusGuard.onOpenNotes={ [weak self] in self?.showNotes() }
        focusGuard.onFailure={ [weak self] text in self?.finish(reason:"차단 중단");self?.mainWindow.showMessage(text);self?.showMain() }
        if observesRealActivity {
            installSleepObservers()
            notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] _ in self?.tick() })
        }
        ticker=Timer(timeInterval:0.5,repeats:true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker!,forMode:.common)
        let loginError=loginLaunch.enableOnFirstInstalledLaunch()
        mainWindow.updateLoginState(enabled:loginLaunch.isEnabled,status:loginError ?? loginLaunch.statusText)
        tick();showMain()
        if let loginError { mainWindow.showMessage(loginError) }
        prepareLoginFocus()
        if let qaDirectory, !CommandLine.arguments.contains("--qa-live-recording") {
            qaRunner=QARunner(app:self,directory:qaDirectory)
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in self?.qaRunner?.run() }
        }
    }
    /// First launch after this update arms the current graphical login without
    /// blocking it. Subsequent new logins start automatically. QA never owns a
    /// controller and cannot register a login item or touch this state file.
    private func prepareLoginFocus() {
        guard let loginFocus, qaDirectory == nil else { return }
        do {
            let session=try LoginSessionIdentity.current()
            loginSession=session
            loginSleepGate=LoginSleepGate(restoringPaused:try loginFocus.isPaused(session:session))
            if try !loginFocus.isConfigured {
                try loginFocus.armForNextLogin(session:session)
                let error=loginLaunch.setEnabled(true)
                mainWindow.updateLoginState(enabled:loginLaunch.isEnabled,status:error ?? loginLaunch.statusText)
                mainWindow.showMessage(error ?? "설정 완료 · 다음 로그인부터 \(focusPreferences.loginMinutes)분 자동 차단을 시작합니다.")
            }
            refreshLoginSleep()
            powerLog.append("prepared",fields:["paused":String(loginSleepGate.isPaused)])
            attemptLoginFocus()
        } catch {
            loginFocusSettled=true
            mainWindow.showMessage(error.localizedDescription)
        }
    }
    private func attemptLoginFocus() {
        guard qaDirectory == nil, let loginFocus, let session=loginSession,
              !loginFocusSettled, !engine.isRunning, !starting, !terminatingForSystem,
              suspensionReasons.isEmpty, !loginSleepGate.isPaused, pendingLoginPause == nil else { return }
        let clock=continuousSeconds()
        guard clock >= nextLoginAttemptClock else { return }
        nextLoginAttemptClock=clock+2
        do {
            guard let request=try loginFocus.request(session:session,clock:awakeSeconds(),legacyClock:clock) else {
                loginFocusSettled=true;return
            }
            // Disabling the login setting applies to future sessions. It must
            // never cancel or bypass a countdown already active in this login.
            if request.kind == .fresh && !loginLaunch.isEnabled {
                loginFocusSettled=true;return
            }
            guard focusGuard.hasPermission else {
                mainWindow.showMessage("로그인 자동 차단을 시작하려면 손쉬운 사용 권한을 허용해 주세요.")
                return
            }
            start(mode:.countdown,duration:request.duration,allowsEarlyStop:false,loginSession:session)
        } catch {
            loginFocusSettled=true
            mainWindow.showMessage(error.localizedDescription)
        }
    }
    private func installMenus() {
        let main=NSMenu()
        let appItem=NSMenuItem();main.addItem(appItem)
        let appMenu=NSMenu();appMenu.autoenablesItems=false;appItem.submenu=appMenu
        appMenu.addItem(withTitle:"글로댄스 보기",action:#selector(showMain),keyEquivalent:"1").target=self
        appMenu.addItem(.separator())
        terminationMenuItems.append(appMenu.addItem(withTitle:"글로댄스 종료",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q"))
        let editItem=NSMenuItem();main.addItem(editItem)
        let edit=NSMenu(title:"편집");editItem.submenu=edit
        for (title,action,key) in [("실행 취소",Selector(("undo:")),"z"),("잘라내기",#selector(NSText.cut(_:)),"x"),("복사",#selector(NSText.copy(_:)),"c"),("붙여넣기",#selector(NSText.paste(_:)),"v"),("모두 선택",#selector(NSText.selectAll(_:)),"a")] { edit.addItem(withTitle:title,action:action,keyEquivalent:key) }
        let tools=NSMenuItem();main.addItem(tools);let toolsMenu=NSMenu(title:"보기");tools.submenu=toolsMenu
        for (title,action,key) in [("구글 검색",#selector(showSearch),"2"),("이미지 서랍",#selector(showDrawer),"3"),("통계",#selector(showStats),"4"),("메모",#selector(showNotes),"5")] { toolsMenu.addItem(withTitle:title,action:action,keyEquivalent:key).target=self }
        NSApp.mainMenu=main
        statusItem=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        statusItem.button?.title="글로댄스"
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        statusItem.button?.setAccessibilityLabel("글로댄스 메뉴")
        let menu=NSMenu();menu.autoenablesItems=false
        for (title,action) in [("글로댄스 보기",#selector(showMain)),("가림 화면",#selector(showCover)),("선택한 앱으로",#selector(goToWriting)),("구글 검색",#selector(showSearch)),("이미지 서랍",#selector(showDrawer)),("메모",#selector(showNotes)),("통계",#selector(showStats))] { menu.addItem(withTitle:title,action:action,keyEquivalent:"").target=self }
        menu.addItem(.separator());stopMenuItem=menu.addItem(withTitle:"차단 해제…",action:#selector(requestStop),keyEquivalent:"");stopMenuItem?.target=self
        automaticMenuItem=menu.addItem(withTitle:"자동 기록",action:#selector(toggleAutomaticRecording),keyEquivalent:"");automaticMenuItem?.target=self
        terminationMenuItems.append(menu.addItem(withTitle:"종료",action:#selector(NSApplication.terminate(_:)),keyEquivalent:""))
        statusItem.menu=menu
    }
    private func installSleepObservers() {
        let mappings:[(Notification.Name,String,Bool)]=[(NSWorkspace.willSleepNotification,"sleep",true),(NSWorkspace.didWakeNotification,"sleep",false),(NSWorkspace.screensDidSleepNotification,"display",true),(NSWorkspace.screensDidWakeNotification,"display",false),(NSWorkspace.sessionDidResignActiveNotification,"session",true),(NSWorkspace.sessionDidBecomeActiveNotification,"session",false)]
        for (name,reason,suspended) in mappings {
            notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                guard let self else { return }
                let event: LoginSleepGate.Event
                switch name {
                case NSWorkspace.willSleepNotification: event = .willSleep
                case NSWorkspace.didWakeNotification: event = .didWake
                case NSWorkspace.screensDidSleepNotification: event = .screensDidSleep
                case NSWorkspace.screensDidWakeNotification: event = .screensDidWake
                default: event = .poll
                }
                // Freeze before any tick can consume a DarkWake interval.
                self.refreshLoginSleep(event:event)
                if suspended { self.suspensionReasons.insert(reason);self.engine.suspend() }
                else { self.suspensionReasons.remove(reason);if self.suspensionReasons.isEmpty { self.engine.resume() } }
                self.tick()
            })
        }
    }
    private func refreshLoginSleep(event:LoginSleepGate.Event = .poll) {
        guard qaDirectory == nil, let controller=loginFocus, let session=loginSession,
              loginFocusRunning || !loginFocusSettled else { return }
        let snapshot=LoginSleepSnapshot.current()
        let paused=loginSleepGate.update(event,snapshot:snapshot)
        func apply(_ transition:LoginPauseTransition) throws {
            _ = try controller.setPaused(transition.paused,session:session,now:transition.now,clock:transition.awakeClock,legacyClock:transition.clock)
            engine.setLoginPaused(transition.paused,now:transition.now,clock:transition.clock,awakeClock:transition.awakeClock)
            appliedLoginPause=transition.paused
            powerLog.append(transition.paused ? "login-paused" : "login-resumed",fields:[
                "remaining":String(engine.remaining),"lidClosed":transition.snapshot.lidClosed.map { String($0) } ?? "unknown",
                "displayAwake":transition.snapshot.displayAwake.map { String($0) } ?? "unknown"])
        }
        // Retry the original transition at its captured clock, not at a later
        // DarkWake time. Persistence and the visible timer must share an anchor.
        if let pending=pendingLoginPause {
            do { try apply(pending);pendingLoginPause=nil }
            catch { mainWindow.showMessage(error.localizedDescription);return }
        }
        guard appliedLoginPause != paused else { return }
        let now=Date(),clock=continuousSeconds(),awakeClock=awakeSeconds()
        let transition=LoginPauseTransition(paused:paused,now:now,clock:clock,awakeClock:awakeClock,snapshot:snapshot)
        do {
            try apply(transition)
        } catch {
            pendingLoginPause=transition;appliedLoginPause=nil
            engine.setLoginPaused(true,now:now,clock:clock,awakeClock:awakeClock)
            mainWindow.showMessage(error.localizedDescription)
        }
    }
    func tick() {
        guard !terminatingForSystem else { return }
        refreshLoginSleep()
        if engine.tick() { finish(reason:"시간 완료");NSSound(named:"Glass")?.play();mainWindow.showMessage("설정한 시간이 끝났습니다. 차단을 해제했습니다.") }
        if engine.isRunning && !focusGuard.isEnabled && qaDirectory == nil { finish(reason:"차단 중단") }
        sampleAutomatic()
        mainWindow.update(engine:engine,permission:focusGuard.hasPermission,guardActive:focusGuard.isEnabled)
        stopMenuItem?.isEnabled=engine.isRunning && engine.canUserStop
        stopMenuItem?.title=engine.isRunning && !engine.canUserStop ? "시간 완료까지 해제 불가" : "차단 해제…"
        for item in terminationMenuItems { item.isEnabled=engine.canUserStop }
        let today=store.dailyTotals(days:1).first?.seconds ?? 0
        mainWindow.updateAutomatic(enabled:automatic.enabled,status:store.persistenceError == nil ? automatic.statusText : "기록을 저장하지 못했습니다",todaySeconds:today,segmentSeconds:automatic.currentSeconds,idleMinutes:idleMinutes,isRecording:automatic.isRecording,isFocusRunning:engine.isRunning)
        if let error=store.persistenceError { mainWindow.showMessage(error) }
        statusItem?.button?.title=engine.isRunning ? "\(engine.mode == .countdown ? "타이머" : "스톱워치") \(clockText(engine.mode == .countdown ? engine.remaining : engine.elapsed))" : (automatic.enabled ? "\(automatic.isRecording ? "기록" : "오늘") \(clockText(today))" : "글로댄스")
        automaticMenuItem?.state=automatic.enabled ? .on : .off
        let goalText=goalStore.progress(todaySeconds:today).caption
        focusGuard.updateDisplay(timerText:engine.isRunning ? menuBarTitle : "차단 꺼짐",goalText:goalText)
        if stats?.window?.isVisible == true, continuousSeconds() - lastStatsRefresh >= 5 { stats.refresh(); lastStatsRefresh = continuousSeconds() }
        attemptLoginFocus()
    }
    /// Only aggregate inactivity is queried. No event tap, key code, document
    /// title, typed content, or per-key history is collected.
    private func sampleAutomatic(now:Date=Date(),clock:Double=continuousSeconds(),focusRunning:Bool?=nil) {
        guard observesRealActivity else { return }
        let idle=CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:CGEventType(rawValue:UInt32.max)!)
        automatic.update(isTargetAppFrontmost:NSWorkspace.shared.frontmostApplication?.bundleIdentifier == focusPreferences.application.bundleID,idleSeconds:idle,isSuspended:!suspensionReasons.isEmpty,focusSessionRunning:focusRunning ?? engine.isRunning,now:now,clock:clock)
        if let qaDirectory, CommandLine.arguments.contains("--qa-live-recording") {
            let report:[String:Any]=["recording":automatic.isRecording,"status":automatic.statusText,"idleSeconds":idle,"idleLimit":automatic.idleLimit,"targetAppFrontmost":NSWorkspace.shared.frontmostApplication?.bundleIdentifier == focusPreferences.application.bundleID,"totalSeconds":store.records.reduce(0){$0+$1.blockedSeconds},"recordCount":store.records.count,"accessibility":focusGuard.hasPermission]
            if let data=try? JSONSerialization.data(withJSONObject:report,options:[.sortedKeys]) {
                try? FileManager.default.createDirectory(at:qaDirectory,withIntermediateDirectories:true)
                try? data.write(to:qaDirectory.appendingPathComponent("live-activity.json"),options:.atomic)
            }
        }
    }
    private func applyFocusPreferences() {
        focusGuard.targetAppID=focusPreferences.application.bundleID
        focusGuard.targetAppName=focusPreferences.application.name
        automatic.targetAppName=focusPreferences.application.name
        loginFocus?.configuredDuration=Double(focusPreferences.loginMinutes * 60)
        mainWindow.updateFocusPreferences(applicationName:focusPreferences.application.name,loginMinutes:focusPreferences.loginMinutes)
    }
    private func chooseApplication() {
        guard !engine.isRunning, !starting else { mainWindow.showMessage("차단이 끝난 뒤 작업 앱을 변경할 수 있습니다.");return }
        let panel=NSOpenPanel()
        panel.title="작업할 앱 하나 선택"
        panel.message="선택한 앱에 차단과 자동 작업 기록을 적용합니다."
        panel.prompt="이 앱 사용"
        panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[.applicationBundle]
        panel.directoryURL=URL(fileURLWithPath:"/Applications",isDirectory:true)
        guard let window=mainWindow.window else { return }
        panel.beginSheetModal(for:window) { [weak self] response in
            guard let self, response == .OK, let url=panel.url, !self.engine.isRunning, !self.starting else { return }
            do {
                try self.focusPreferences.selectApplication(at:url)
                self.automatic.stop(reason:"작업 앱 변경")
                self.applyFocusPreferences();self.tick()
                self.mainWindow.showMessage("작업 앱을 \(self.focusPreferences.application.name)(으)로 변경했습니다.")
            } catch { self.mainWindow.showMessage(error.localizedDescription) }
        }
    }
    private func setAutomaticEnabled(_ enabled:Bool) {
        sampleAutomatic()
        automatic.enabled=enabled
        if qaDirectory == nil { UserDefaults.standard.set(enabled,forKey:Self.automaticEnabledKey) }
        tick()
    }
    @objc private func toggleAutomaticRecording() { setAutomaticEnabled(!automatic.enabled) }
    private func setIdleMinutes(_ minutes:Int) {
        guard [3,5,10].contains(minutes) else { return }
        sampleAutomatic()
        idleMinutes=minutes;automatic.idleLimit=Double(minutes*60)
        if qaDirectory == nil { UserDefaults.standard.set(minutes,forKey:Self.idleMinutesKey) }
        tick()
    }
    private func start(mode:SessionMode,duration:Double,allowsEarlyStop:Bool,loginSession:LoginSessionIdentity?=nil) {
        guard !starting, !engine.isRunning, qaDirectory == nil else { return }
        guard focusPreferences.loadError == nil else { mainWindow.showMessage(focusPreferences.loadError!);return }
        guard focusGuard.hasPermission else { permission();return }
        starting=true
        mainWindow.setApplicationSelectionEnabled(false)
        openTargetApp { [weak self] success in
            guard let self else { return }
            // Window activation can re-enter tick(). Keep automatic retry and
            // manual start excluded until the guard and timer both exist.
            defer { self.starting=false;self.mainWindow.setApplicationSelectionEnabled(!self.engine.isRunning) }
            guard success else { self.mainWindow.showMessage("선택한 앱을 열지 못했습니다. 설정에서 앱을 다시 선택해 주세요.");return }
            if loginSession != nil {
                self.refreshLoginSleep()
                guard !self.loginSleepGate.isPaused, self.suspensionReasons.isEmpty, self.pendingLoginPause == nil else { return }
            }
            self.focusGuard.presentOwnWindow()
            guard self.focusGuard.start() else { self.mainWindow.showMessage("앱 차단을 시작하지 못했습니다. 권한과 맥의 잠금 상태를 확인해 주세요.");self.tick();return }
            let now=Date(),clock=continuousSeconds(),awakeClock=awakeSeconds()
            var loginRemaining:Double?
            if let loginSession, let controller=self.loginFocus {
                do {
                    let remaining=try controller.begin(session:loginSession,now:now,clock:awakeClock,legacyClock:clock)
                    guard remaining > 0 else {
                        self.focusGuard.stop();self.loginFocusSettled=true;self.tick();return
                    }
                    loginRemaining=remaining
                } catch {
                    self.focusGuard.stop();self.loginFocusSettled=true
                    self.mainWindow.showMessage(error.localizedDescription);self.showMain();return
                }
            }
            self.sampleAutomatic(now:now,clock:clock,focusRunning:true)
            if let remaining=loginRemaining {
                self.engine.startLoginCountdown(remaining:remaining,now:now,clock:clock,awakeClock:awakeClock)
                self.loginFocusRunning=true
                self.appliedLoginPause=nil
                self.refreshLoginSleep()
                self.powerLog.append("login-started",fields:["remaining":String(remaining)])
            } else {
                self.engine.start(mode:mode,duration:duration,allowsEarlyStop:allowsEarlyStop,now:now,clock:clock)
            }
            self.mainWindow.showMessage(self.loginFocusRunning ? "로그인 집중 · 잠자기 동안 남은 시간을 보존합니다. 중도 해제와 앱 종료는 불가하며, Mac 종료·재시동·로그아웃은 가능합니다." : (self.engine.canUserStop ? "선택한 앱·메모·글로댄스를 사용할 수 있습니다. 차단 중 사용 시간은 통계에 포함합니다." : "시간이 끝날 때까지 중도 해제와 글로댄스 종료를 할 수 없습니다."))
            self.focusGuard.showLauncher();self.tick()
        }
    }
    @objc func requestStop() {
        guard engine.isRunning else { return }
        guard engine.canUserStop else { mainWindow.showMessage("차단해제 가능을 끄고 시작한 타이머입니다. 시간이 끝나면 자동 해제됩니다.");return }
        if engine.mode == .stopwatch { finish(reason:"스톱워치 정지");return }
        let sessionID=engine.current?.id
        showMain()
        let alert=NSAlert();alert.messageText="타이머를 중도 해제할까요?";alert.informativeText="남은 시간은 \(clockText(engine.remaining))입니다. 지금까지의 차단 시간은 통계에 남습니다."
        alert.addButton(withTitle:"계속 작업");alert.addButton(withTitle:"차단 해제")
        alert.beginSheetModal(for:mainWindow.window!) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn, self.engine.isRunning, self.engine.canUserStop, self.engine.current?.id == sessionID else { return }
            self.finish(reason:"중도 해제")
        }
    }
    func finish(reason:String) {
        let wasRunning=engine.isRunning
        let now=Date(),clock=continuousSeconds(),awakeClock=awakeSeconds()
        engine.stop(reason:reason,now:now,clock:clock,awakeClock:awakeClock)
        if loginFocusRunning, let controller=loginFocus, let session=loginSession {
            do { loginFocusSettled=try controller.completeIfExpired(session:session,now:now,clock:awakeClock,legacyClock:clock) }
            catch { loginFocusSettled=true;mainWindow.showMessage(error.localizedDescription) }
            loginFocusRunning=false
            nextLoginAttemptClock=clock+2
        }
        sampleAutomatic(now:now,clock:clock,focusRunning:false)
        focusGuard.stop();mainWindow.setApplicationSelectionEnabled(true);tick()
        if wasRunning && qaDirectory == nil { mainWindow.showMain() }
    }
    @objc func showCover() { if engine.isRunning { focusGuard.showLauncher() } else { showMain() } }
    @objc func showMain() { focusGuard.presentOwnWindow();mainWindow.showMain() }
    @objc func showSearch() { focusGuard.presentOwnWindow();research?.showSearch() }
    @objc func showDrawer() { focusGuard.presentOwnWindow();drawer?.showDrawer() }
    @objc func showStats() { focusGuard.presentOwnWindow();mainWindow.showStatistics() }
    @objc func showNotes() {
        guard qaDirectory == nil else { showMain();return }
        openApplication(bundleID:"com.apple.Notes",activate:true) { [weak self] success in
            if success { self?.focusGuard.returnToNotes() }
            else { self?.showMain();self?.mainWindow.showMessage("메모 앱을 열지 못했습니다.") }
        }
    }
    @objc func goToWriting() {
        guard qaDirectory == nil else { showMain();return }
        openTargetApp(activate:true) { [weak self] success in
            if success { self?.focusGuard.returnToTargetApp() }
            else { self?.showMain();self?.mainWindow.showMessage("선택한 앱을 열지 못했습니다. 설정에서 앱을 다시 선택해 주세요.") }
        }
    }
    private func openTargetApp(activate:Bool=false,completion:@escaping (Bool)->Void) {
        guard let url=focusPreferences.application.resolvedURL else { completion(false);return }
        let config=NSWorkspace.OpenConfiguration();config.activates=activate
        NSWorkspace.shared.openApplication(at:url,configuration:config) { app,error in
            DispatchQueue.main.async { completion(app?.bundleIdentifier == self.focusPreferences.application.bundleID && error == nil) }
        }
    }
    private func openApplication(bundleID:String,activate:Bool=false,completion:@escaping (Bool)->Void) {
        guard let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) else { completion(false);return }
        // Reopening an already-running application also brings back its project
        // chooser when it has no document window, unlike an activate-only path.
        let config=NSWorkspace.OpenConfiguration();config.activates=activate
        NSWorkspace.shared.openApplication(at:url,configuration:config) { app,error in DispatchQueue.main.async { completion(app != nil && error == nil) } }
    }
    private func permission() {
        guard qaDirectory == nil, !engine.isRunning else { return }
        focusGuard.requestPermission()
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        let event=NSAppleEventManager.shared().currentAppleEvent
        powerLog.append("quit-request",fields:["summary":LoginTerminationPolicy.diagnosticSummary(loginFocusRunning:loginFocusRunning,event:event)])
        if let reason=LoginTerminationPolicy.systemReason(loginFocusRunning:loginFocusRunning,event:event) {
            // A real system quit is distinct from quitting this app. Keep the
            // active login deadline persisted: a new login uses the configured duration,
            // while reopening after a cancelled shutdown resumes this login.
            terminatingForSystem=true
            let now=Date(),clock=continuousSeconds(),awakeClock=awakeSeconds()
            sampleAutomatic(now:now,clock:clock,focusRunning:true)
            engine.stop(reason:reason.recordReason,now:now,clock:clock,awakeClock:awakeClock)
            automatic.stop(reason:reason.recordReason,now:now,clock:clock)
            focusGuard.stop();store.save()
            return .terminateNow
        }
        guard engine.canUserStop else {
            mainWindow.showMessage("시간이 끝날 때까지 글로댄스를 종료할 수 없습니다.")
            return .terminateCancel
        }
        if engine.isRunning {
            showMain();let alert=NSAlert();alert.messageText="차단을 해제하고 글로댄스를 종료할까요?";alert.informativeText="지금까지의 차단 시간은 통계에 저장됩니다."
            alert.addButton(withTitle:"계속 작업");alert.addButton(withTitle:"해제하고 종료")
            if alert.runModal() != .alertSecondButtonReturn { return .terminateCancel }
            engine.stop(reason:"앱 종료")
        }
        sampleAutomatic();automatic.stop(reason:"앱 종료")
        focusGuard.stop();return .terminateNow
    }
    func applicationWillTerminate(_ notification:Notification) { automatic.stop(reason:"앱 종료");focusGuard.stop();store.save() }
    func applicationDidBecomeActive(_ notification:Notification) {
        mainWindow.updateLoginState(enabled:loginLaunch.isEnabled,status:loginLaunch.statusText)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { false }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool { showMain();return true }
}

let arguments=CommandLine.arguments
// Headless regression suite: explicit fixture folder, no application lifecycle,
// accessibility request, login-item registration, or real user-data access.
if let index=arguments.firstIndex(of:"--core-tests-dir") {
    guard arguments.count > index+1, arguments[index+1].hasPrefix("/"), arguments[index+1] != "/" else { exit(2) }
    let directory=URL(fileURLWithPath:arguments[index+1],isDirectory:true)
    do { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) } catch { fputs("Cannot create test directory.\n",stderr);exit(2) }
    var checks=FlexibleFocusTests.run(directory:directory.appendingPathComponent("flex"))
    checks.merge(AutomaticRecordingTests.run(directory:directory.appendingPathComponent("automatic"))) { _,new in new }
    checks.merge(LoginFocusTests.run(directory:directory.appendingPathComponent("login"))) { _,new in new }
    checks.merge(LoginTerminationTests.run()) { _,new in new }
    checks.merge(LoginSleepGateTests.run()) { _,new in new }
    checks.merge(LoginPowerIntegrationTests.run(directory:directory.appendingPathComponent("power"))) { _,new in new }
    checks["research_policy"]=ResearchPolicyTests.run().isEmpty
    let report:[String:Any]=["checks":checks,"allPassed":checks.values.allSatisfy{$0},"realBlockingTested":false]
    let data=try! JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
    try! data.write(to:directory.appendingPathComponent("core-report.json"))
    print("Checks: \(checks.count), failed: \(checks.filter{!$0.value}.keys.sorted())")
    exit(checks.values.allSatisfy{$0} ? 0 : 1)
}
if arguments.contains("--diagnostics") {
    let login=LoginLaunchController(safeMode:false)
    let report:[String:Any]=["bundle":Bundle.main.bundleIdentifier ?? "","path":Bundle.main.bundleURL.path,"accessibility":AXIsProcessTrusted(),"version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") ?? "","loginEnabled":login.isEnabled,"loginStatus":login.statusText,"theme":UserDefaults.standard.string(forKey:HoloTheme.preferenceKey) ?? "hologram"]
    let data=try! JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]);print(String(data:data,encoding:.utf8)!);exit(0)
}
var qaURL:URL?
let qaArguments=arguments.enumerated().filter { $0.element == "--qa-dir" || $0.element.hasPrefix("--qa-dir=") }
if !qaArguments.isEmpty {
    guard qaArguments.count == 1, let argument=qaArguments.first else {
        fputs("Provide exactly one QA directory.\n",stderr);exit(2)
    }
    let path: String
    if argument.element.hasPrefix("--qa-dir=") { path=String(argument.element.dropFirst("--qa-dir=".count)) }
    else if arguments.count > argument.offset+1 { path=arguments[argument.offset+1] }
    else { path="" }
    guard path.hasPrefix("/"), path != "/" else {
        fputs("QA requires an explicit absolute directory; production launch refused.\n",stderr);exit(2)
    }
    qaURL=URL(fileURLWithPath:path,isDirectory:true)
}
if arguments.contains(where:{$0 == "--qa-live-recording" || $0 == "--qa-offline" || $0 == "--qa-hold" || $0.hasPrefix("--qa-idle-seconds=")}), qaURL == nil {
    fputs("QA options require an explicit --qa-dir; production launch refused.\n",stderr);exit(2)
}
let application=NSApplication.shared
if qaURL != nil { application.setActivationPolicy(.accessory) }
// Production launches share one instance and never create a second writer for
// the same local history. QA uses isolated storage and no Dock icon.
if qaURL == nil {
    let current=NSRunningApplication.current
    let earlier=NSRunningApplication.runningApplications(withBundleIdentifier:Bundle.main.bundleIdentifier ?? "kr.personal.workmode").filter {
        $0.processIdentifier != current.processIdentifier && !$0.isTerminated && $0.activationPolicy != .accessory &&
        (($0.launchDate ?? .distantPast) < (current.launchDate ?? .distantFuture) ||
         ($0.launchDate == current.launchDate && $0.processIdentifier < current.processIdentifier))
    }.first
    if let earlier {
        earlier.activate(options:[.activateAllWindows,.activateIgnoringOtherApps])
        exit(0)
    }
}
let delegate=AppDelegate(qaDirectory:qaURL)
application.delegate=delegate
application.run()
