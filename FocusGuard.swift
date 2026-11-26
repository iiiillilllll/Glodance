import AppKit
import ApplicationServices

enum AppAccessPolicy {
    // System authentication and file panels must remain usable. These are
    // narrowly identified system processes, not a general Apple-app exception.
    static let systemPrompts: Set<String> = [
        "com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.authorizationhost",
        "com.apple.CoreServicesUIAgent", "com.apple.appkit.xpc.openAndSavePanelService"
    ]

    static func allows(bundleID: String?, ownID: String = "kr.personal.workmode",
                       targetAppID: String = "com.literatureandlatte.scrivener3") -> Bool {
        guard let bundleID else { return false }
        return bundleID == ownID || bundleID == targetAppID || bundleID == "com.apple.Notes" || systemPrompts.contains(bundleID)
    }
}

private final class GuardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    // A shield must not replace the real app window as NSApp.mainWindow.
    override var canBecomeMain: Bool { false }
}

private final class GuardToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class GuardOpenControlsButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class GuardActionButton: NSButton {
    // The cover and its nonactivating toolbar are often in an inactive app.
    // A user's first click must perform the action, not just activate the cover.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class GuardCoverContent: NSView {
    let timerLabel = NSTextField(labelWithString: "글로댄스")
    let goalLabel = NSTextField(labelWithString: "")
    var isThemedToolbar = false
    var themedButtons: [NSButton] = []
    var openControlsButton: NSButton?
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard let openControlsButton else { return hit }
        // Keep the three icon buttons independent. Labels and the spaces
        // between them share the toolbar's large open-controls target.
        var candidate: NSView? = hit
        while let view = candidate, view !== self {
            if view is NSButton { return hit }
            candidate = view.superview
        }
        return openControlsButton
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isThemedToolbar else { return }
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 26, yRadius: 26)
        HoloTheme.panel.setFill()
        outline.fill()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(0.18)
        HoloTheme.fill(outline, angle: -25)
        NSGraphicsContext.restoreGraphicsState()
        HoloTheme.line.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }

    func refreshTheme() {
        guard isThemedToolbar else { return }
        timerLabel.textColor = HoloTheme.ink
        goalLabel.textColor = HoloTheme.secondary
        themedButtons.forEach { $0.contentTintColor = HoloTheme.ink }
        needsDisplay = true
    }

    func update(timerText: String, goalText: String) {
        timerLabel.stringValue = timerText
        goalLabel.stringValue = goalText
        goalLabel.isHidden = goalText.isEmpty
    }
}

private final class GuardReturnAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
    }
}

/// A reversible foreground restriction, not an operating-system security boundary.
/// It never closes apps, reads document contents, or observes keyboard input.
final class FocusGuard: NSObject {
    var onFailure: ((String) -> Void)?
    var onShowControls: (() -> Void)?
    var onOpenTargetApp: (() -> Void)?
    var onOpenSearch: (() -> Void)?
    var onOpenDrawer: (() -> Void)?
    var onOpenNotes: (() -> Void)?
    var targetAppID = "com.literatureandlatte.scrivener3"
    var targetAppName = "스크리브너"
    let notesID = "com.apple.Notes"
    private(set) var isEnabled = false
    var hasPermission: Bool { !safeMode && AXIsProcessTrusted() }

    private enum ReturnTarget { case launcher, controls, targetApp, notes }
    private var returnTarget: ReturnTarget = .controls
    private var launcherRaised = false
    private var permittedAttemptStarted: TimeInterval?
    private var permittedWindowRestored = false
    private static let returnTimeout: TimeInterval = 4
    private var lastBackgroundSweep: TimeInterval = -.infinity
    private let safeMode: Bool
    private let auditURL: URL?
    private var auditLines = 0
    private var auditFingerprints: [String: String] = [:]
    private var timer: Timer?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var appTokens: [NSObjectProtocol] = []
    private var shields: [GuardWindow] = []
    private var toolbarPanels: [GuardToolbarPanel] = []
    private let displayViews = NSHashTable<GuardCoverContent>.weakObjects()
    private var displayTimerText = "글로댄스"
    private var displayGoalText = ""
    private var suspensionReasons = Set<String>()
    private var lastReturn: TimeInterval = -.infinity
    private var controlsGraceUntil: TimeInterval = 0
    private var isChecking = false
    private let returnQueue = DispatchQueue(label: "kr.personal.workmode.foreground-return", qos: .userInitiated)
    private var pendingReturn: GuardReturnAttempt?
    private var hiddenByGuard: [pid_t: NSRunningApplication] = [:]
    private var ownID: String { Bundle.main.bundleIdentifier ?? "kr.personal.workmode" }

    init(safeMode: Bool) {
        self.safeMode = safeMode
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex", isDirectory: true)
        let audit = support.appendingPathComponent("guard-audit.jsonl")
        auditURL = !safeMode && FileManager.default.fileExists(atPath: support.appendingPathComponent("diagnostics-enabled").path) ? audit : nil
        if auditURL != nil, let data = try? Data(contentsOf: audit) {
            auditLines = data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        }
        super.init()
        appTokens.append(NotificationCenter.default.addObserver(forName: .shutterThemeChanged,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.displayViews.allObjects.forEach { $0.refreshTheme() }
        })
        guard !safeMode else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.check() })
        }
        observeSuspension(NSWorkspace.willSleepNotification, reason: "sleep", suspended: true)
        observeSuspension(NSWorkspace.didWakeNotification, reason: "sleep", suspended: false)
        observeSuspension(NSWorkspace.screensDidSleepNotification, reason: "display", suspended: true)
        observeSuspension(NSWorkspace.screensDidWakeNotification, reason: "display", suspended: false)
        observeSuspension(NSWorkspace.sessionDidResignActiveNotification, reason: "session", suspended: true)
        observeSuspension(NSWorkspace.sessionDidBecomeActiveNotification, reason: "session", suspended: false)
        appTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let raised = self.launcherRaised
            self.clearShields()
            if self.isEnabled && self.suspensionReasons.isEmpty {
                self.ensureShields()
                if raised { self.showLauncher() } else { self.lowerShields() }
            }
            self.check()
        })
    }

    deinit {
        pendingReturn?.cancel()
        timer?.invalidate()
        workspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func requestPermission() {
        guard !safeMode else { return }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    @discardableResult
    func start() -> Bool {
        guard !safeMode, hasPermission, suspensionReasons.isEmpty else { return false }
        stop()
        isEnabled = true
        returnTarget = .launcher
        lastBackgroundSweep = -.infinity
        audit("start")
        suppressOtherApps()
        showLauncher()
        timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.check() }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        return true
    }

    func stop() {
        if isEnabled { audit("stop") }
        isEnabled = false
        timer?.invalidate(); timer = nil
        cancelPendingReturn()
        permittedAttemptStarted = nil
        permittedWindowRestored = false
        controlsGraceUntil = 0
        launcherRaised = false
        clearShields()
        let hidden = Array(hiddenByGuard.values)
        hiddenByGuard.removeAll()
        for app in hidden where !app.isTerminated { _ = app.unhide() }
    }

    /// A persistent cover stays behind each permitted window.
    func presentOwnWindow() {
        cancelPendingReturn()
        permittedAttemptStarted = nil
        permittedWindowRestored = false
        returnTarget = .controls
        controlsGraceUntil = ProcessInfo.processInfo.systemUptime + 0.5
        if isEnabled { lowerShields() }
    }

    /// The launcher is a borderless cover, not a separate full-screen Space.
    @objc func showLauncher() {
        guard !safeMode, isEnabled, suspensionReasons.isEmpty else { return }
        cancelPendingReturn()
        permittedAttemptStarted = nil
        permittedWindowRestored = false
        returnTarget = .launcher
        controlsGraceUntil = 0
        ensureShields()
        for window in NSApp.windows where !(window is GuardWindow) && !(window is GuardToolbarPanel) { window.orderOut(nil) }
        launcherRaised = true
        for shield in shields {
            shield.level = .modalPanel
            shield.orderFrontRegardless()
        }
        showToolbars()
        if !ownShieldIsKey {
            let point = NSEvent.mouseLocation
            let chosen = shields.first { $0.frame.contains(point) } ?? shields.first
            chosen?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        audit("launcher")
    }

    @objc func returnToTargetApp() {
        returnToPermittedApp(bundleID: targetAppID, target: .targetApp)
    }

    @objc func returnToNotes() {
        returnToPermittedApp(bundleID: notesID, target: .notes)
    }

    private func returnToPermittedApp(bundleID: String, target: ReturnTarget) {
        guard !safeMode, suspensionReasons.isEmpty else { return }
        guard let app = runningApplication(bundleID) else { showControls(); return }
        cancelPendingReturn()
        returnTarget = target
        permittedAttemptStarted = ProcessInfo.processInfo.systemUptime
        permittedWindowRestored = false
        requestReturn(to: app)
    }

    private func runningApplication(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }

    private var requestedApplicationID: String? {
        switch returnTarget {
        case .targetApp: return targetAppID
        case .notes: return notesID
        default: return nil
        }
    }

    private func observeSuspension(_ name: Notification.Name, reason: String, suspended: Bool) {
        workspaceTokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if suspended {
                self.suspensionReasons.insert(reason)
                self.cancelPendingReturn()
                self.permittedAttemptStarted = nil
                self.permittedWindowRestored = false
                self.shields.forEach { $0.orderOut(nil) }
                self.toolbarPanels.forEach { $0.orderOut(nil) }
            } else {
                self.suspensionReasons.remove(reason)
                if self.suspensionReasons.isEmpty && self.isEnabled { self.showLauncher() }
            }
        })
    }

    private func check() {
        guard !isChecking, isEnabled, !safeMode, suspensionReasons.isEmpty else { return }
        isChecking = true; defer { isChecking = false }
        guard hasPermission else {
            fail("손쉬운 사용 권한이 해제되어 차단을 종료했습니다.")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastBackgroundSweep >= 1 {
            lastBackgroundSweep = now
            suppressOtherApps()
        }
        guard now >= controlsGraceUntil else { return }
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let bundleID = app.bundleIdentifier
        audit("foreground")
        if let bundleID, AppAccessPolicy.systemPrompts.contains(bundleID) {
            // Authentication and OS file panels remain usable over the backdrop.
            cancelPendingReturn()
            permittedAttemptStarted = nil
            permittedWindowRestored = false
            lowerShields()
            return
        }
        // Activation is asynchronous. Keep the cover below normal windows while
        // waiting, including when the target is still opening/restoring a window.
        // Re-activating our modal-level cover here would race the requested app.
        if let started = permittedAttemptStarted, let requestedID = requestedApplicationID {
            if !AppAccessPolicy.allows(bundleID: bundleID, ownID: ownID, targetAppID: targetAppID) {
                hideForSession(app)
            }
            lowerShields()
            let timedOut = now - started >= Self.returnTimeout
            if bundleID == requestedID, pendingReturn == nil, permittedWindowRestored || timedOut {
                permittedAttemptStarted = nil
                audit("return-complete", details: ["bundle": requestedID, "windowRestored": permittedWindowRestored])
                return
            }
            if !timedOut, let requested = runningApplication(requestedID) {
                if now - lastReturn >= 0.6, pendingReturn == nil { requestReturn(to: requested) }
                return
            }
            // An active app may legitimately have no document window. Keep its
            // menu available after the bounded retry period; do not cover it up.
            if bundleID == requestedID {
                cancelPendingReturn()
                permittedAttemptStarted = nil
                audit("return-complete", details: ["bundle": requestedID, "windowRestored": permittedWindowRestored])
                return
            }
            audit("return-timeout", details: ["bundle": requestedID])
            showLauncher()
            return
        }
        if bundleID == targetAppID || bundleID == notesID {
            returnTarget = bundleID == notesID ? .notes : .targetApp
            cancelPendingReturn()
            lowerShields()
            return
        }
        if bundleID == ownID, ownControlsAreKey {
            returnTarget = .controls
            cancelPendingReturn()
            lowerShields()
            return
        }
        if bundleID != ownID { hideForSession(app) }
        if !launcherRaised || !ownShieldIsKey { showLauncher() }
    }

    private func suppressOtherApps() {
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !AppAccessPolicy.allows(bundleID: app.bundleIdentifier, ownID: ownID, targetAppID: targetAppID) {
            hideForSession(app)
        }
    }

    private func hideForSession(_ app: NSRunningApplication) {
        guard !app.isTerminated, !app.isHidden,
              !AppAccessPolicy.allows(bundleID: app.bundleIdentifier, ownID: ownID, targetAppID: targetAppID) else { return }
        // Remember restore intent before requesting hide. State is a snapshot
        // until a subsequent run-loop turn, so immediate results cannot gate it.
        hiddenByGuard[app.processIdentifier] = app
        let hidden = app.hide()
        audit("hide", details: ["bundle": app.bundleIdentifier ?? "", "result": hidden, "hiddenAfter": app.isHidden])
    }

    private var ownControlsAreKey: Bool {
        guard NSApp.isActive, let key = NSApp.keyWindow else { return false }
        return !(key is GuardWindow) && key.isVisible
    }

    private var ownShieldIsKey: Bool {
        guard NSApp.isActive, let key = NSApp.keyWindow else { return false }
        return key is GuardWindow && key.isVisible
    }

    private func lowerShields() {
        guard isEnabled, suspensionReasons.isEmpty else { return }
        ensureShields()
        launcherRaised = false
        for shield in shields {
            shield.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            if !shield.isVisible { shield.orderFrontRegardless() }
        }
        showToolbars()
        audit("backdrop")
    }

    private func requestReturn(to app: NSRunningApplication) {
        guard !safeMode, !app.isTerminated, suspensionReasons.isEmpty, pendingReturn == nil else { return }
        lastReturn = ProcessInfo.processInfo.systemUptime
        controlsGraceUntil = 0
        let attempt = GuardReturnAttempt()
        // Set the pending attempt before unhide/activation can synchronously
        // deliver a workspace notification and re-enter check().
        pendingReturn = attempt
        let processID = app.processIdentifier
        lowerShields()
        let unhidden = app.unhide()
        let activated = activatePermittedApplication(app)
        audit("activate", details: ["bundle": app.bundleIdentifier ?? "", "result": activated, "unhidden": unhidden])
        let deadline = min(lastReturn + 1.4, (permittedAttemptStarted ?? lastReturn) + Self.returnTimeout)
        returnQueue.async { [weak self] in
            // Every cross-process AX operation is bounded and off the UI thread.
            // No text, document paths, window titles, clipboard, or keys are read.
            var axResults: [String: Int32] = [:]
            func mayContinue() -> Bool {
                !attempt.isCancelled && ProcessInfo.processInfo.systemUptime < deadline
            }
            if !attempt.isCancelled, AXIsProcessTrusted() {
                let target = AXUIElementCreateApplication(processID)
                let timeout = AXUIElementSetMessagingTimeout(target, 0.12)
                axResults["timeout"] = timeout.rawValue
                if timeout == .success, mayContinue() {
                    axResults["unhide"] = AXUIElementSetAttributeValue(target, kAXHiddenAttribute as CFString, kCFBooleanFalse).rawValue
                    if mayContinue() {
                        axResults["frontmost"] = AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue).rawValue
                    }
                    func readWindow(_ attribute: CFString, key: String) -> AXUIElement? {
                        guard mayContinue() else { return nil }
                        var value: CFTypeRef?
                        let result = AXUIElementCopyAttributeValue(target, attribute, &value)
                        axResults[key] = result.rawValue
                        guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                        return unsafeBitCast(value, to: AXUIElement.self)
                    }
                    var windows: [AXUIElement] = []
                    if let focused = readWindow(kAXFocusedWindowAttribute as CFString, key: "focusedWindow") {
                        windows = [focused]
                    } else if let main = readWindow(kAXMainWindowAttribute as CFString, key: "mainWindow") {
                        windows = [main]
                    } else if mayContinue() {
                        var value: CFTypeRef?
                        let result = AXUIElementCopyAttributeValue(target, kAXWindowsAttribute as CFString, &value)
                        axResults["windows"] = result.rawValue
                        if result == .success, let available = value as? [AXUIElement] {
                            var minimized: [AXUIElement] = []
                            // A bounded fallback restores the first minimized window when
                            // the app does not expose a focused or main window.
                            for window in available.prefix(12) where mayContinue() {
                                guard AXUIElementSetMessagingTimeout(window, 0.12) == .success else { continue }
                                var hidden: CFTypeRef?
                                if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &hidden) == .success,
                                   (hidden as? Bool) == true {
                                    minimized.append(window)
                                    break
                                }
                            }
                            windows = minimized.isEmpty ? Array(available.prefix(1)) : minimized
                        }
                    }
                    var restored: Int32 = 0
                    var restoredMinimized: Int32 = 0
                    var raisedWindow: AXUIElement?
                    for window in windows where mayContinue() {
                        guard AXUIElementSetMessagingTimeout(window, 0.12) == .success, mayContinue() else { continue }
                        var minimizedValue: CFTypeRef?
                        let minimizedResult = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedValue)
                        let wasMinimized = minimizedResult == .success ? minimizedValue as? Bool : nil
                        axResults["minimizedBefore"] = wasMinimized.map { $0 ? 1 : 0 } ?? -1
                        guard mayContinue() else { break }
                        let result = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        axResults["unminimize"] = result.rawValue
                        if result == .success {
                            restored += 1
                            if wasMinimized == true { restoredMinimized += 1 }
                        }
                        if raisedWindow == nil { raisedWindow = window }
                    }
                    axResults["restoredWindows"] = restored
                    axResults["restoredMinimizedWindows"] = restoredMinimized
                    if let window = raisedWindow, mayContinue() {
                        axResults["raise"] = AXUIElementPerformAction(window, kAXRaiseAction as CFString).rawValue
                        if mayContinue() {
                            axResults["main"] = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue).rawValue
                        }
                        if mayContinue() {
                            axResults["focusedWindowSet"] = AXUIElementSetAttributeValue(target, kAXFocusedWindowAttribute as CFString, window).rawValue
                        }
                        if mayContinue() {
                            var minimized: CFTypeRef?
                            let result = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                            let isRestored = result == AXError.success && (minimized as? Bool) == false
                            let raiseSucceeded = axResults["raise"] == AXError.success.rawValue
                            axResults["windowReady"] = isRestored && raiseSucceeded ? Int32(1) : Int32(0)
                        }
                    }
                }
            }
            DispatchQueue.main.async { [weak self, axResults] in
                self?.audit("ax-return", details: ["pid": processID, "results": axResults, "cancelled": attempt.isCancelled])
                guard let self, self.pendingReturn === attempt, !attempt.isCancelled else { return }
                self.pendingReturn = nil
                let windowReady = axResults["windowReady"] == Int32(1)
                self.permittedWindowRestored = self.permittedWindowRestored || windowReady
                // Restoring a minimized window can finish after the first
                // activation request. Hand focus over again without raising us.
                if self.suspensionReasons.isEmpty,
                   self.requestedApplicationID == app.bundleIdentifier,
                   !app.isTerminated {
                    self.lowerShields()
                    _ = self.activatePermittedApplication(app)
                }
                self.check()
            }
        }
    }

    @discardableResult
    private func activatePermittedApplication(_ app: NSRunningApplication) -> Bool {
        if #available(macOS 14.0, *) {
            // On Sonoma and later, ignoringOtherApps has no effect. Explicitly
            // yield our activation before requesting the user's chosen app.
            NSApp.yieldActivation(to: app)
            return app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        }
        return app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }

    @objc private func showControls() {
        if !safeMode { presentOwnWindow() }
        onShowControls?()
    }

    /// Opt-in, bounded diagnostics contain only process and guard state.
    /// They never read window titles, paths, document contents, or input.
    private func audit(_ event: String, details: [String: Any] = [:]) {
        guard let auditURL, auditLines < 1000 else { return }
        let front = NSWorkspace.shared.frontmostApplication
        var item: [String: Any] = [
            "event": event, "frontBundle": front?.bundleIdentifier ?? "",
            "isHidden": front?.isHidden ?? false, "isActive": front?.isActive ?? false,
            "ownActive": NSApp.isActive,
            "keyWindowClass": NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "",
            "target": String(describing: returnTarget),
            "launcherRaised": launcherRaised, "coverCount": shields.count,
            "visibleCovers": shields.filter { $0.isVisible }.count,
            "coverLevels": shields.map { $0.level.rawValue },
            "toolbarCount": toolbarPanels.count,
            "visibleToolbars": toolbarPanels.filter { $0.isVisible }.count,
            "toolbarLevels": toolbarPanels.map { $0.level.rawValue }
        ]
        for (key, value) in details { item[key] = value }
        guard let fingerprintData = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]),
              let fingerprint = String(data: fingerprintData, encoding: .utf8),
              auditFingerprints[event] != fingerprint else { return }
        auditFingerprints[event] = fingerprint
        item["time"] = ISO8601DateFormatter().string(from: Date())
        item["uptime"] = ProcessInfo.processInfo.systemUptime
        guard var data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) else { return }
        data.append(10)
        do {
            if !FileManager.default.fileExists(atPath: auditURL.path) {
                try Data().write(to: auditURL, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: auditURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            auditLines += 1
        } catch { /* Diagnostics must never alter blocking behavior. */ }
    }

    /// Leave the native menu bar's backdrop visible. A full-screen black window
    /// also turns a translucent light menu bar black without changing its ink.
    /// Keep the bottom and side edges covered, including the Dock's area.
    static func coverFrame(screenFrame: NSRect, visibleFrame: NSRect,
                           safeTopInset: CGFloat, menuBarHeight: CGFloat) -> NSRect {
        let topInset = min(max(0, screenFrame.height - 1),
                           max(0, screenFrame.maxY - visibleFrame.maxY, safeTopInset, menuBarHeight))
        return NSRect(x: screenFrame.minX, y: screenFrame.minY,
                      width: screenFrame.width, height: screenFrame.height - topInset)
    }

    private func ensureShields() {
        guard !safeMode, isEnabled, shields.isEmpty else { return }
        for screen in NSScreen.screens {
            let coverFrame = Self.coverFrame(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                            safeTopInset: screen.safeAreaInsets.top,
                                            menuBarHeight: NSStatusBar.system.thickness)
            let window = GuardWindow(contentRect: coverFrame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            window.setFrame(coverFrame, display: false)
            window.level = .modalPanel
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isReleasedWhenClosed = false
            window.isOpaque = true
            window.hasShadow = false
            window.backgroundColor = NSColor.black
            window.setAccessibilityTitle("글로댄스 가림 화면")
            let menuInset = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
            window.contentView = makeCoverContent(topInset: max(24, menuInset + 14), includeToolbar: false)
            shields.append(window)
            window.orderFrontRegardless()
            let width = min(470, max(240, screen.visibleFrame.width - 32))
            let safeTop = coverFrame.maxY
            let frame = NSRect(x: screen.visibleFrame.midX - width / 2,
                               y: safeTop - 66 - 12, width: width, height: 66)
            let panel = GuardToolbarPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false, screen: screen)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.setAccessibilityTitle("글로댄스 도구 막대")
            panel.contentView = makeToolbarContent()
            // isFloatingPanel sets the standard floating level. Apply our
            // higher level after panel configuration so the cover stays below.
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue + 1)
            toolbarPanels.append(panel)
        }
        showToolbars()
    }

    private func showToolbars() {
        guard isEnabled, suspensionReasons.isEmpty else { return }
        for panel in toolbarPanels where !panel.isVisible { panel.orderFrontRegardless() }
    }

    func updateDisplay(timerText: String, goalText: String) {
        displayTimerText = timerText
        displayGoalText = goalText
        for view in displayViews.allObjects { view.update(timerText: timerText, goalText: goalText) }
    }

    /// A normal, closable window for visual/action QA. It never enables the
    /// guard, changes another app, or orders itself onscreen.
    func makeCoverPreview(size: NSSize) -> NSWindow? {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "글로댄스 가림 화면 미리보기"
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor.black
        window.contentView = makeCoverContent(topInset: 24)
        return window
    }

    private func makeCoverContent(topInset: CGFloat, includeToolbar: Bool = true) -> GuardCoverContent {
        let content = GuardCoverContent()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        let writing = iconButton(image: appIcon(targetAppID, fallback: "doc.text"), label: "\(targetAppName) 열기",
                                 identifier: "cover-scrivener", action: #selector(openWriting), size: 112)
        writing.keyEquivalent = "\r"
        content.addSubview(writing)
        NSLayoutConstraint.activate([
            writing.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            writing.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        if includeToolbar {
            let bar = makeToolbarContent()
            bar.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(bar)
            let preferredWidth = bar.widthAnchor.constraint(equalToConstant: 470)
            preferredWidth.priority = .defaultHigh
            NSLayoutConstraint.activate([
                bar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                bar.topAnchor.constraint(equalTo: content.topAnchor, constant: topInset),
                bar.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -32),
                preferredWidth,
                bar.heightAnchor.constraint(equalToConstant: 66)
            ])
        }
        return content
    }

    private func makeToolbarContent() -> GuardCoverContent {
        let content = GuardCoverContent()
        content.isThemedToolbar = true
        content.wantsLayer = true
        content.layer?.cornerRadius = 26
        content.layer?.backgroundColor = NSColor.clear.cgColor

        let open = GuardOpenControlsButton(title: "", target: self, action: #selector(showControls))
        open.isBordered = false
        open.setButtonType(.momentaryChange)
        open.identifier = NSUserInterfaceItemIdentifier("cover-open-controls")
        open.setAccessibilityLabel("글로댄스 열기")
        open.toolTip = "클릭하여 글로댄스 열기"
        open.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(open)
        content.openControlsButton = open
        NSLayoutConstraint.activate([
            open.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            open.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            open.topAnchor.constraint(equalTo: content.topAnchor),
            open.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        let search = iconButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!,
                                label: "구글 검색", identifier: "cover-search", action: #selector(openSearch), size: 34)
        let drawer = iconButton(image: NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)!,
                                label: "이미지 서랍", identifier: "cover-drawer", action: #selector(openDrawer), size: 34)
        let notes = iconButton(image: appIcon(notesID, fallback: "note.text"), label: "메모 열기",
                               identifier: "cover-notes", action: #selector(openNotes), size: 34)
        content.themedButtons = [search, drawer]
        let buttons = NSStackView(views: [search, drawer, notes])
        buttons.orientation = .horizontal
        buttons.spacing = 16
        buttons.alignment = .centerY

        content.timerLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .medium)
        content.timerLabel.identifier = NSUserInterfaceItemIdentifier("cover-timer")
        content.timerLabel.setAccessibilityLabel("차단 시간")
        content.goalLabel.font = .systemFont(ofSize: 11)
        content.goalLabel.identifier = NSUserInterfaceItemIdentifier("cover-goal")
        content.goalLabel.setAccessibilityLabel("오늘 목표 진행")
        content.goalLabel.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [content.timerLabel, content.goalLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        let gap = NSView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [buttons, gap, labels])
        row.orientation = .horizontal
        row.spacing = 24
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: content.topAnchor, constant: 11),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -11)
        ])
        content.refreshTheme()
        content.update(timerText: displayTimerText, goalText: displayGoalText)
        displayViews.add(content)
        return content
    }

    private func appIcon(_ bundleID: String, fallback: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: fallback, accessibilityDescription: nil)!
    }

    private func iconButton(image: NSImage, label: String, identifier: String, action: Selector, size: CGFloat) -> NSButton {
        let button = GuardActionButton(image: image, target: self, action: action)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyUpOrDown
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.focusRingType = .none
        button.toolTip = label
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size)
        ])
        return button
    }

    @objc private func openWriting() { onOpenTargetApp?() }
    @objc private func openSearch() { onOpenSearch?() }
    @objc private func openDrawer() { onOpenDrawer?() }
    @objc private func openNotes() { onOpenNotes?() }
    private func cancelPendingReturn() { pendingReturn?.cancel(); pendingReturn = nil }
    private func clearShields() {
        shields.forEach { $0.orderOut(nil) }; shields.removeAll()
        toolbarPanels.forEach { $0.close() }; toolbarPanels.removeAll()
    }
    private func fail(_ message: String) {
        stop()
        showControls()
        onFailure?(message)
    }
}
