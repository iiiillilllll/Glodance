import AppKit

private enum MainInk { case primary, secondary, accent }
private final class MainLabel: NSTextField {
    let ink: MainInk
    var neonBadge = false
    init(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, ink: MainInk = .primary) {
        self.ink = ink
        super.init(frame: .zero)
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        stringValue = text; font = .systemFont(ofSize: size, weight: weight)
        lineBreakMode = .byTruncatingTail
        refreshColor()
    }
    required init?(coder: NSCoder) { fatalError() }
    func refreshColor() {
        switch ink { case .primary: textColor = HoloTheme.ink; case .secondary: textColor = HoloTheme.secondary; case .accent: textColor = HoloTheme.accent }
        invalidateIntrinsicContentSize()
    }
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return neonBadge && HoloTheme.current == .neon ? NSSize(width: size.width + 18, height: size.height + 8) : size
    }
    override func draw(_ dirtyRect: NSRect) {
        guard neonBadge && HoloTheme.current == .neon else { super.draw(dirtyRect); return }
        HoloTheme.secondaryAccent.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 10), .foregroundColor: HoloTheme.secondaryAccent]
        let textSize = (stringValue as NSString).size(withAttributes: attributes)
        (stringValue as NSString).draw(at: NSPoint(x: (bounds.width - textSize.width) / 2, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
    }
}
private func mainStack(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
    let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = alignment; stack.spacing = spacing
    return stack
}
private func mainInset(_ inner: NSView, top: CGFloat = 0, left: CGFloat = 23, bottom: CGFloat = 0, right: CGFloat = 23) -> NSView {
    let outer = NSView(); inner.translatesAutoresizingMaskIntoConstraints = false; outer.addSubview(inner)
    NSLayoutConstraint.activate([inner.topAnchor.constraint(equalTo: outer.topAnchor, constant: top), inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: left), inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor, constant: -right), inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor, constant: -bottom)])
    return outer
}
private final class ShutterMainSurface: NSView {
    var panel = false
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: panel ? 15 : 25, yRadius: panel ? 15 : 25)
        if panel { HoloTheme.panel.setFill(); path.fill() } else { HoloTheme.fillBackground(path) }
        HoloTheme.line.setStroke(); path.lineWidth = 1; path.stroke()
    }
}
private final class ShutterLine: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
    override func draw(_ dirtyRect: NSRect) { HoloTheme.line.setFill(); bounds.fill() }
}
private final class ShutterButton: NSButton {
    enum NeonRole { case standard, time, statistics, search, drawer, notes }
    var neonRole: NeonRole = .standard
    var filled = false
    var showsFlowingLight = false { didSet { needsDisplay = true; HologramMotion.shared.refresh() } }
    var selected = false { didSet { needsDisplay = true } }
    var symbol: String?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in self?.showsFlowingLight == true && self?.isEnabled == true }
    }
    override var intrinsicContentSize: NSSize {
        let textWidth = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 12)]).width
        return NSSize(width: max(28, textWidth + (symbol == nil ? 20 : (title.isEmpty ? 28 : 40))), height: filled ? 39 : 28)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.48) }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: filled ? 11 : 8, yRadius: filled ? 11 : 8)
        if filled {
            if HoloTheme.current == .hologram && showsFlowingLight {
                HoloTheme.fillHologram(path, field: bounds, phase: HologramMotion.shared.phase)
            } else { HoloTheme.fillButton(path) }
            if HoloTheme.current == .neon { HoloTheme.buttonOutline.setStroke(); path.lineWidth = 1; path.stroke() }
        }
        else if selected || isHighlighted {
            let selection = HoloTheme.current == .neon ? neonColor.withAlphaComponent(0.14) : HoloTheme.track
            selection.setFill(); path.fill()
        }
        if isHighlighted && filled { HoloTheme.accent.withAlphaComponent(0.08).setFill(); path.fill() }
        let color = filled ? HoloTheme.onButton : (selected ? (HoloTheme.current == .neon ? neonColor : HoloTheme.accent) : HoloTheme.secondary)
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: color]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let iconWidth: CGFloat = symbol == nil ? 0 : 15
        let gap: CGFloat = symbol == nil || title.isEmpty ? 0 : 6
        let total = textSize.width + iconWidth + gap
        var x = (bounds.width - total) / 2
        let iconColor = HoloTheme.current == .neon && (filled || neonRole != .standard) ? neonColor : color
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [iconColor])) {
            image.draw(in: NSRect(x: x, y: (bounds.height - 15) / 2, width: 15, height: 15), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += iconWidth + gap
        }
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }
    private var neonColor: NSColor {
        switch neonRole {
        case .time: return HoloTheme.valueAccent
        case .statistics, .drawer: return HoloTheme.statisticsAccent
        case .search: return HoloTheme.secondaryAccent
        case .standard, .notes: return HoloTheme.accent
        }
    }
}
private final class ShutterDialView: NSView {
    var fraction = 1.0 { didSet { needsDisplay = true; if (oldValue > 0) != (fraction > 0) { HologramMotion.shared.refresh() } } }
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in (self?.fraction ?? 0) > 0 }
    }
    override func draw(_ dirtyRect: NSRect) {
        let neon = HoloTheme.current == .neon
        let lineWidth: CGFloat = neon ? 3.5 : 8
        let rect = bounds.insetBy(dx: neon ? 9 : 5, dy: neon ? 9 : 5)
        let track = NSBezierPath(ovalIn: rect); track.lineWidth = neon ? 1.5 : lineWidth
        HoloTheme.track.setStroke(); track.stroke()
        if neon {
            for index in 0..<60 {
                let major = index % 5 == 0
                let angle = CGFloat(index) * .pi / 30 - .pi / 2
                let outer = rect.width / 2 - 6
                let inner = outer - (major ? 6 : 3)
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: bounds.midX + inner * cos(angle), y: bounds.midY + inner * sin(angle)))
                tick.line(to: NSPoint(x: bounds.midX + outer * cos(angle), y: bounds.midY + outer * sin(angle)))
                (major ? HoloTheme.dialMajorTick : HoloTheme.dialTick).setStroke()
                tick.lineWidth = major ? 1.3 : 1; tick.stroke()
            }
        }
        let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
        guard value > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setLineWidth(lineWidth); context.setLineCap(.round)
        context.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: rect.width / 2, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * value, clockwise: false)
        context.replacePathWithStrokedPath(); context.clip()
        if HoloTheme.current == .hologram {
            HoloTheme.fillHologramDial(in: bounds, phase: HologramMotion.shared.phase)
        } else { HoloTheme.fill(NSBezierPath(rect: bounds), angle: 45) }
        context.restoreGState()
        if neon {
            let angle = -.pi / 2 + 2 * .pi * value
            let point = NSPoint(x: bounds.midX + rect.width / 2 * cos(angle), y: bounds.midY + rect.height / 2 * sin(angle))
            HoloTheme.valueAccent.setFill()
            NSBezierPath(ovalIn: NSRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)).fill()
        }
    }
}
private final class ShutterGoalMeter: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true; if (oldValue > 0) != (fraction > 0) { HologramMotion.shared.refresh() } } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: HoloTheme.current == .neon ? 4 : 10) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in (self?.fraction ?? 0) > 0 }
    }
    override func draw(_ dirtyRect: NSRect) {
        HoloTheme.track.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
        if value > 0 {
            let path = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width * value, height: bounds.height), xRadius: 5, yRadius: 5)
            if HoloTheme.current == .hologram { HoloTheme.fillHologram(path, field: path.bounds, phase: HologramMotion.shared.phase) }
            else if HoloTheme.current == .neon { HoloTheme.valueAccent.setFill(); path.fill() }
            else { HoloTheme.fill(path, angle: 0) }
        }
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate {
    var onStart: ((SessionMode, Double, Bool) -> Void)?
    var onStop: (() -> Void)?
    var onPermission: (() -> Void)?
    var onSearch: (() -> Void)?
    var onDrawer: (() -> Void)?
    var onStats: (() -> Void)?
    var onTargetApp: (() -> Void)?
    var onChooseApplication: (() -> Void)?
    var onLoginMinutesChanged: ((Int) -> String?)?
    private var targetAppName = "스크리브너"
    private var configuredLoginMinutes = 30
    private let selectedAppLabel = MainLabel("스크리브너", size: 12, weight: .medium)
    private var chooseAppButton: NSButton?
    private let loginMinutesField = NSTextField(string: "30")
    private let focusSettingsMessage = MainLabel("변경한 시간은 다음 로그인부터 적용됩니다.", size: 10, ink: .secondary)
    private var applicationSelectionEnabled = true

    var onNotes: (() -> Void)?
    var onMinimize: (() -> Void)?
    var onGoalChanged: (() -> Void)?
    var onAutoEnabledChanged: ((Bool) -> Void)?
    var onIdleMinutesChanged: ((Int) -> Void)?
    var onLoginToggle: ((Bool) -> String?)? { didSet { loginCheckbox.isEnabled = onLoginToggle != nil } }
    let safeMode: Bool
    private let goalStore: DailyGoalStore
    private let store: SessionStore
    private let automaticToggle = NSButton(checkboxWithTitle: "자동 기록", target: nil, action: nil)
    private let automaticToday = MainLabel("0초", size: 22, weight: .medium)
    private let automaticStatus = MainLabel("선택한 앱을 기다리는 중", size: 10, ink: .secondary)
    private let automaticSegment = MainLabel("", size: 10, ink: .accent)
    private var automaticIdleMinutes = 5
    private var automaticIsRecording = false
    private var automaticIdleControl: ShutterSegmentedControl?
    private let minimumContentHeight: CGFloat = 600
    private let mode = ShutterSegmentedControl(labels: ["타이머", "스톱워치"], trackingMode: .selectOne, target: nil, action: nil)
    private let minutes = NSTextField(string: "50")
    private let countdown = MainLabel("50:00", size: 47, weight: .medium)
    private let timerCaption = MainLabel("차단할 시간", size: 11, ink: .secondary)
    private let status = MainLabel("차단 꺼짐", size: 10, ink: .secondary)
    private let dial = ShutterDialView()
    private let startButton = ShutterButton(title: "차단 시작", target: nil, action: nil)
    private let earlyStopCheckbox = NSButton(checkboxWithTitle: "차단해제 가능", target: nil, action: nil)
    private let earlyStopDetail = MainLabel("시작 전에 선택", size: 10, ink: .secondary)
    private let goalMinutes = NSTextField(string: "")
    private let todayLabel = MainLabel("오늘 모인 시간", size: 11, weight: .medium, ink: .secondary)
    private let goalPercent = MainLabel("미설정", size: 12, weight: .semibold, ink: .accent)
    private let goalCaption = MainLabel("하루 목표를 정해 보세요", size: 10, ink: .secondary)
    private let goalProgress = ShutterGoalMeter()
    private let goalToggle = ShutterButton(title: "목표 설정", target: nil, action: nil)
    private let goalClearButton = ShutterButton(title: "해제", target: nil, action: nil)
    private let settingsButton = ShutterButton(title: "", target: nil, action: nil)
    private let statisticsButton = ShutterButton(title: "", target: nil, action: nil)
    private let durationButton = ShutterButton(title: "", target: nil, action: nil)
    private let permissionButton = ShutterButton(title: "권한 설정", target: nil, action: nil)
    private let message = MainLabel("선택한 앱 · 메모 · 글로댄스만 허용", size: 10, ink: .secondary)
    private let loginCheckbox = NSButton(checkboxWithTitle: "로그인할 때 자동 차단", target: nil, action: nil)
    private let loginStatus = MainLabel("", size: 10, ink: .secondary)
    private let settingsPermission = MainLabel("", size: 11, ink: .secondary)
    private var loginEnabled = false
    private var settingsPopover: NSPopover?
    private var durationPopover: NSPopover?
    private var themeButtons: [ShutterTheme: ShutterButton] = [:]
    private var appearanceControl: ShutterSegmentedControl?
    private var presetButtons: [ShutterButton] = []
    private var presetsRow: NSStackView!
    private var goalEditor: NSStackView!
    private var mainColumn: NSStackView!
    private var mainSurface: ShutterMainSurface!
    private var compactStatistics: CompactStatisticsView!
    private(set) var statisticsVisible = false
    var settingsContentView: NSView? { settingsPopover?.contentViewController?.view }
    private var todaySeconds = 0.0
    private var running = false
    private var runningCanStop = true
    private var runningAllowsEarlyStop = true
    private var preferredAllowsEarlyStop = true
    private var hasPermission = false
    private var themeObserver: NSObjectProtocol?

    init(safeMode: Bool, goalStore: DailyGoalStore, store: SessionStore) {
        self.safeMode = safeMode; self.goalStore = goalStore; self.store = store
        if !safeMode { preferredAllowsEarlyStop = UserDefaults.standard.object(forKey: "allowsEarlyTimerStop") as? Bool ?? true }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "글로댄스-사본"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false; window.isOpaque = false; window.backgroundColor = .clear
        window.minSize = NSSize(width: 350, height: 600); window.maxSize = NSSize(width: 350, height: 920)
        window.isMovableByWindowBackground = true
        super.init(window: window); window.delegate = self
        build(); window.center()
        themeObserver = NotificationCenter.default.addObserver(forName: .shutterThemeChanged, object: nil, queue: .main) { [weak self] _ in self?.refreshTheme() }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) } }

    private func button(_ title: String, symbol: String? = nil, action: Selector, identifier: String? = nil) -> ShutterButton {
        let button = ShutterButton(title: title, target: self, action: action)
        button.isBordered = false; button.symbol = symbol; button.font = .systemFont(ofSize: 11)
        if let identifier { button.identifier = NSUserInterfaceItemIdentifier(identifier) }
        button.setAccessibilityLabel(title.isEmpty ? (button.toolTip ?? "") : title)
        return button
    }
    private func fullWidth(_ view: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    private func build() {
        guard let window else { return }
        let root = NSView(); window.contentView = root
        mainSurface = ShutterMainSurface(); mainSurface.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(mainSurface)
        NSLayoutConstraint.activate([mainSurface.leadingAnchor.constraint(equalTo: root.leadingAnchor), mainSurface.topAnchor.constraint(equalTo: root.topAnchor), mainSurface.bottomAnchor.constraint(equalTo: root.bottomAnchor), mainSurface.widthAnchor.constraint(equalToConstant: 350)])
        compactStatistics = CompactStatisticsView(store: store, goalStore: goalStore)
        compactStatistics.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(compactStatistics)
        compactStatistics.isHidden = true
        compactStatistics.onClose = { [weak self] in self?.setStatisticsVisible(false) }
        NSLayoutConstraint.activate([compactStatistics.leadingAnchor.constraint(equalTo: mainSurface.trailingAnchor, constant: 12), compactStatistics.topAnchor.constraint(equalTo: root.topAnchor, constant: 24), compactStatistics.widthAnchor.constraint(equalToConstant: 300), compactStatistics.heightAnchor.constraint(equalToConstant: 536)])

        settingsButton.target = self; settingsButton.action = #selector(openSettings); settingsButton.symbol = "slider.horizontal.3"
        settingsButton.isBordered = false; settingsButton.identifier = NSUserInterfaceItemIdentifier("main.settings")
        settingsButton.setAccessibilityLabel("설정"); settingsButton.toolTip = "설정"
        statisticsButton.target = self; statisticsButton.action = #selector(toggleStatistics); statisticsButton.symbol = "sidebar.right"
        statisticsButton.isBordered = false; statisticsButton.identifier = NSUserInterfaceItemIdentifier("main.statisticsToggle")
        statisticsButton.neonRole = .statistics
        statisticsButton.setAccessibilityLabel("작업 기록 열기"); statisticsButton.toolTip = "작업 기록 여닫기"
        let title = MainLabel("글로댄스", size: 13, weight: .semibold)
        let headerSpacer = NSView(); headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [title, headerSpacer, statisticsButton, settingsButton]); header.spacing = 4
        header.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let chrome = mainInset(header, top: 7, left: 82, bottom: 3, right: 12)

        automaticToggle.target = self; automaticToggle.action = #selector(toggleAutomatic)
        automaticToggle.font = .systemFont(ofSize: 10)
        automaticToggle.identifier = NSUserInterfaceItemIdentifier("main.automaticEnabled")
        automaticToggle.setAccessibilityLabel("선택한 앱 작업 자동 기록")
        automaticToggle.toolTip = "선택한 앱에서 작업하는 짧은 시간도 모읍니다. 차단과는 별도로 켜고 끌 수 있습니다."
        automaticToggle.setContentHuggingPriority(.required, for: .horizontal)
        automaticToday.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
        automaticToday.identifier = NSUserInterfaceItemIdentifier("main.automaticToday")
        automaticToday.setAccessibilityLabel("오늘 모인 작업 시간")
        automaticToday.setContentCompressionResistancePriority(.required, for: .horizontal)
        automaticToday.setContentHuggingPriority(.required, for: .horizontal)
        todayLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        automaticStatus.identifier = NSUserInterfaceItemIdentifier("main.automaticStatus")
        automaticStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        automaticSegment.identifier = NSUserInterfaceItemIdentifier("main.automaticSegment")
        // The selected layout keeps this detail in the status tooltip instead of
        // adding another visible row beside the daily total and goal.
        automaticSegment.isHidden = true

        mode.selectedSegment = !safeMode && UserDefaults.standard.string(forKey: "timerMode") == "stopwatch" ? 1 : 0
        mode.neonStyle = .timer
        mode.target = self; mode.action = #selector(selectTimerMode); mode.controlSize = .regular; mode.segmentStyle = .rounded
        mode.setWidth(85, forSegment: 0); mode.setWidth(85, forSegment: 1)
        mode.setAccessibilityLabel("시간 측정 방식")
        minutes.alignment = .center; minutes.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        minutes.widthAnchor.constraint(equalToConstant: 76).isActive = true
        minutes.target = self; minutes.action = #selector(changeMinutes); minutes.setAccessibilityLabel("차단 시간 분")
        if !safeMode {
            let stored = UserDefaults.standard.integer(forKey: "minutes")
            if (1...720).contains(stored) { minutes.integerValue = stored }
        }
        let formatter = NumberFormatter(); formatter.minimum = 1; formatter.maximum = 720; formatter.allowsFloats = false; minutes.formatter = formatter
        countdown.font = .monospacedDigitSystemFont(ofSize: 47, weight: .medium)
        countdown.setAccessibilityLabel("타이머 시간")
        countdown.alignment = .center; timerCaption.alignment = .center; status.alignment = .center
        status.neonBadge = true
        let timeGroup = mainStack([timerCaption, countdown, status], spacing: 5, alignment: .centerX)
        timeGroup.translatesAutoresizingMaskIntoConstraints = false; dial.addSubview(timeGroup)
        NSLayoutConstraint.activate([dial.widthAnchor.constraint(equalToConstant: 198), dial.heightAnchor.constraint(equalToConstant: 198), timeGroup.centerXAnchor.constraint(equalTo: dial.centerXAnchor), timeGroup.centerYAnchor.constraint(equalTo: dial.centerYAnchor), timeGroup.widthAnchor.constraint(lessThanOrEqualTo: dial.widthAnchor, constant: -20)])
        for value in [3, 10, 25, 50, 90] {
            let preset = button("\(value)분", action: #selector(selectPreset(_:)), identifier: "main.preset.\(value)"); preset.tag = value
            preset.neonRole = .time
            presetButtons.append(preset)
        }
        durationButton.target = self; durationButton.action = #selector(openDuration); durationButton.symbol = "slider.horizontal.3"
        durationButton.isBordered = false; durationButton.identifier = NSUserInterfaceItemIdentifier("main.duration")
        durationButton.setAccessibilityLabel("시간 직접 입력"); durationButton.toolTip = "시간 직접 입력"
        presetsRow = NSStackView(views: presetButtons + [durationButton]); presetsRow.spacing = 2
        // Hide the controls in stopwatch mode without collapsing their place
        // in the vertical stack and moving every section below the clock.
        let presetSlot = NSView()
        presetSlot.identifier = NSUserInterfaceItemIdentifier("main.presetSlot")
        presetsRow.translatesAutoresizingMaskIntoConstraints = false
        presetSlot.addSubview(presetsRow)
        NSLayoutConstraint.activate([
            presetSlot.heightAnchor.constraint(equalToConstant: 28),
            presetsRow.centerXAnchor.constraint(equalTo: presetSlot.centerXAnchor),
            presetsRow.centerYAnchor.constraint(equalTo: presetSlot.centerYAnchor),
            presetsRow.leadingAnchor.constraint(greaterThanOrEqualTo: presetSlot.leadingAnchor),
            presetsRow.trailingAnchor.constraint(lessThanOrEqualTo: presetSlot.trailingAnchor)
        ])
        startButton.target = self; startButton.action = #selector(startOrStop); startButton.filled = true
        startButton.symbol = "play.fill"; startButton.isBordered = false; startButton.font = .systemFont(ofSize: 13, weight: .semibold)
        startButton.identifier = NSUserInterfaceItemIdentifier("main.startStop"); startButton.keyEquivalent = "\r"
        startButton.heightAnchor.constraint(equalToConstant: 39).isActive = true
        earlyStopCheckbox.target = self; earlyStopCheckbox.action = #selector(changeEarlyStop)
        earlyStopCheckbox.font = .systemFont(ofSize: 11); earlyStopCheckbox.identifier = NSUserInterfaceItemIdentifier("main.allowEarlyStop")
        earlyStopCheckbox.toolTip = "체크를 끄고 타이머를 시작하면 시간이 끝날 때까지 앱에서 해제할 수 없습니다."
        let face = mainStack([mode, dial, presetSlot, startButton, earlyStopCheckbox, earlyStopDetail], spacing: 8, alignment: .centerX)
        presetSlot.widthAnchor.constraint(equalTo: face.widthAnchor).isActive = true
        startButton.widthAnchor.constraint(equalTo: face.widthAnchor).isActive = true
        let faceInset = mainInset(face, top: 8, bottom: 13)

        goalProgress.identifier = NSUserInterfaceItemIdentifier("main.dailyGoalProgress")
        goalProgress.setAccessibilityElement(true); goalProgress.setAccessibilityRole(.progressIndicator); goalProgress.setAccessibilityLabel("오늘 하루 목표 달성률")
        let goalSpacer = NSView(); goalSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let goalTop = NSStackView(views: [todayLabel, automaticToday, goalSpacer, automaticToggle]); goalTop.spacing = 7
        goalTop.alignment = .centerY; goalTop.heightAnchor.constraint(equalToConstant: 29).isActive = true
        let statusSpacer = NSView(); statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let goalStatus = NSStackView(views: [automaticStatus, statusSpacer, goalPercent]); goalStatus.spacing = 6
        goalPercent.setContentCompressionResistancePriority(.required, for: .horizontal)
        let automaticContent = mainStack([goalTop, goalStatus], spacing: 3)
        automaticContent.identifier = NSUserInterfaceItemIdentifier("main.automaticSection")
        automaticContent.addSubview(automaticSegment)
        goalTop.widthAnchor.constraint(equalTo: automaticContent.widthAnchor).isActive = true
        goalStatus.widthAnchor.constraint(equalTo: automaticContent.widthAnchor).isActive = true
        goalToggle.target = self; goalToggle.action = #selector(toggleGoal); goalToggle.symbol = "chevron.down"
        goalToggle.font = .systemFont(ofSize: 10); goalToggle.isBordered = false; goalToggle.identifier = NSUserInterfaceItemIdentifier("main.goalToggle")
        goalToggle.setAccessibilityLabel("하루 목표 수정")
        let goalBottom = NSStackView(views: [goalCaption, NSView(), goalToggle]); goalBottom.spacing = 4
        goalCaption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        goalMinutes.placeholderString = "미설정"; goalMinutes.alignment = .center
        goalMinutes.stringValue = goalStore.dailyGoalMinutes == 0 ? "" : String(goalStore.dailyGoalMinutes)
        goalMinutes.widthAnchor.constraint(equalToConstant: 62).isActive = true
        goalMinutes.target = self; goalMinutes.action = #selector(saveGoal)
        goalMinutes.identifier = NSUserInterfaceItemIdentifier("main.dailyGoalMinutes"); goalMinutes.setAccessibilityLabel("하루 목표 분")
        let saveGoal = button("저장", action: #selector(saveGoal), identifier: "main.saveDailyGoal")
        goalClearButton.target = self; goalClearButton.action = #selector(clearGoal); goalClearButton.isBordered = false
        goalClearButton.font = .systemFont(ofSize: 11); goalClearButton.identifier = NSUserInterfaceItemIdentifier("main.clearDailyGoal")
        goalEditor = NSStackView(views: [MainLabel("매일", size: 10, ink: .secondary), goalMinutes, MainLabel("분", size: 10, ink: .secondary), saveGoal, goalClearButton]); goalEditor.spacing = 5; goalEditor.isHidden = true
        let goal = mainStack([automaticContent, goalProgress, goalBottom, goalEditor], spacing: 7)
        for child in [automaticContent, goalProgress, goalBottom] { child.widthAnchor.constraint(equalTo: goal.widthAnchor).isActive = true }
        let goalInset = mainInset(goal, top: 13, bottom: 11); goalInset.identifier = NSUserInterfaceItemIdentifier("main.goalSection")

        let search = button("검색", symbol: "magnifyingglass", action: #selector(openSearch), identifier: "main.search")
        let drawer = button("서랍", symbol: "photo.on.rectangle.angled", action: #selector(openDrawer), identifier: "main.drawer")
        let notes = button("메모", symbol: "note.text", action: #selector(openNotes), identifier: "main.notes")
        search.neonRole = .search; drawer.neonRole = .drawer; notes.neonRole = .notes
        let footer = NSStackView(views: [search, drawer, notes]); footer.distribution = .fillEqually; footer.spacing = 8
        let footerInset = mainInset(footer, top: 6, left: 18, bottom: 5, right: 18)
        permissionButton.target = self; permissionButton.action = #selector(openPermission); permissionButton.isBordered = false; permissionButton.font = .systemFont(ofSize: 10)
        permissionButton.identifier = NSUserInterfaceItemIdentifier("main.permission")
        message.lineBreakMode = .byTruncatingTail; message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let notice = NSStackView(views: [message, permissionButton]); notice.spacing = 2
        let noticeInset = mainInset(notice, top: 0, left: 19, bottom: 7, right: 19)
        mainColumn = mainStack([], spacing: 0)
        for child in [chrome, faceInset, ShutterLine(), goalInset, ShutterLine(), footerInset, noticeInset] { fullWidth(child, in: mainColumn) }
        mainColumn.translatesAutoresizingMaskIntoConstraints = false; mainSurface.addSubview(mainColumn)
        NSLayoutConstraint.activate([mainColumn.leadingAnchor.constraint(equalTo: mainSurface.leadingAnchor), mainColumn.trailingAnchor.constraint(equalTo: mainSurface.trailingAnchor), mainColumn.topAnchor.constraint(equalTo: mainSurface.topAnchor), mainColumn.bottomAnchor.constraint(lessThanOrEqualTo: mainSurface.bottomAnchor, constant: -3)])
        selectTimerMode(); refreshGoalProgress(); refreshTheme()
    }

    @objc private func selectTimerMode() {
        guard !running else { return }
        let stopwatch = mode.selectedSegment == 1
        presetsRow.isHidden = stopwatch
        timerCaption.stringValue = stopwatch ? "정지할 때까지 차단" : "차단할 시간"
        countdown.stringValue = stopwatch ? "00:00" : clockText(Double(max(1, minutes.integerValue)) * 60)
        countdown.font = .monospacedDigitSystemFont(ofSize: countdown.stringValue.count > 5 ? 34 : 47, weight: HoloTheme.current == .neon ? .regular : .medium)
        dial.fraction = 1
        presetButtons.forEach { $0.selected = $0.tag == minutes.integerValue }
        refreshEarlyStopControls(mode: stopwatch ? .stopwatch : .countdown)
        if !safeMode { UserDefaults.standard.set(stopwatch ? "stopwatch" : "countdown", forKey: "timerMode") }
    }
    private func refreshEarlyStopControls(mode: SessionMode) {
        let stopwatch = mode == .stopwatch
        earlyStopCheckbox.isEnabled = !running && !stopwatch
        earlyStopCheckbox.state = (stopwatch || (running ? runningAllowsEarlyStop : preferredAllowsEarlyStop)) ? .on : .off
        earlyStopDetail.stringValue = stopwatch ? "스톱워치는 언제든 정지할 수 있습니다" : (running ? (runningAllowsEarlyStop ? "중도 해제 가능" : "타이머 종료까지 유지") : "시작 후에는 이 설정을 바꿀 수 없습니다")
    }
    @objc private func changeEarlyStop() {
        guard !running, mode.selectedSegment == 0 else { refreshEarlyStopControls(mode: mode.selectedSegment == 1 ? .stopwatch : .countdown); return }
        preferredAllowsEarlyStop = earlyStopCheckbox.state == .on
        if !safeMode { UserDefaults.standard.set(preferredAllowsEarlyStop, forKey: "allowsEarlyTimerStop") }
    }
    @objc private func changeMinutes() {
        minutes.integerValue = min(720, max(1, minutes.integerValue)); selectTimerMode()
        if !safeMode { UserDefaults.standard.set(minutes.integerValue, forKey: "minutes") }
    }
    @objc private func selectPreset(_ sender: NSButton) { guard !running else { return }; minutes.integerValue = sender.tag; changeMinutes() }
    @objc private func startOrStop() {
        if running { if runningCanStop { onStop?() } }
        else {
            window?.makeFirstResponder(nil); changeMinutes()
            let selectedMode: SessionMode = mode.selectedSegment == 1 ? .stopwatch : .countdown
            onStart?(selectedMode, Double(minutes.integerValue) * 60, selectedMode == .stopwatch || preferredAllowsEarlyStop)
        }
    }
    @objc private func openPermission() { settingsPopover?.close(); onPermission?() }
    @objc private func openSearch() { onSearch?() }
    @objc private func openDrawer() { onDrawer?() }
    @objc private func openNotes() { onNotes?() }
    @objc private func openTargetApp() { settingsPopover?.close(); onTargetApp?() }
    @objc private func toggleAutomatic() { onAutoEnabledChanged?(automaticToggle.state == .on) }
    @objc private func changeAutomaticIdle(_ sender: NSSegmentedControl) {
        let choices = [3, 5, 10]
        guard choices.indices.contains(sender.selectedSegment) else { return }
        automaticIdleMinutes = choices[sender.selectedSegment]
        onIdleMinutesChanged?(automaticIdleMinutes)
    }

    @objc private func toggleGoal() {
        goalEditor.isHidden.toggle(); goalToggle.symbol = goalEditor.isHidden ? "chevron.down" : "chevron.up"
        mainSurface.layoutSubtreeIfNeeded(); fitContentHeight()
    }
    @objc private func saveGoal() {
        guard let value = Int(goalMinutes.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), (1...1440).contains(value) else { showGoalError("하루 목표는 1~1,440분 사이의 정수로 입력해 주세요."); return }
        guard goalStore.setDailyGoal(minutes: value) else { showGoalError(goalStore.persistenceError ?? "하루 목표를 저장하지 못했습니다."); return }
        goalMinutes.stringValue = String(value); refreshGoalProgress(); compactStatistics.refresh(); onGoalChanged?()
    }
    @objc private func clearGoal() {
        guard goalStore.clearDailyGoal() else { showGoalError(goalStore.persistenceError ?? "하루 목표를 해제하지 못했습니다."); return }
        goalMinutes.stringValue = ""; refreshGoalProgress(); compactStatistics.refresh(); onGoalChanged?()
    }
    private func refreshGoalProgress() {
        let progress = goalStore.progress(todaySeconds: todaySeconds)
        goalPercent.stringValue = progress.isConfigured ? "\(progress.percent)%" : "미설정"
        goalCaption.stringValue = goalStore.persistenceError ?? (progress.isConfigured ? (progress.isReached ? "오늘 목표 달성" : "\(durationText(progress.remainingSeconds)) 더 하면 달성") : "하루 목표를 정해 보세요")
        goalCaption.toolTip = goalStore.persistenceError ?? progress.caption
        goalToggle.title = progress.isConfigured ? "목표 \(durationText(Double(progress.goalMinutes) * 60))" : "목표 설정"
        goalToggle.invalidateIntrinsicContentSize(); goalToggle.needsDisplay = true
        goalProgress.fraction = progress.fraction; goalProgress.setAccessibilityValue(progress.isConfigured ? "\(progress.percent)%" : "미설정")
        goalClearButton.isEnabled = progress.isConfigured
    }
    private func showGoalError(_ text: String) {
        guard let window else { return }
        let alert = NSAlert(); alert.messageText = "하루 목표"; alert.informativeText = text; alert.addButton(withTitle: "확인"); alert.beginSheetModal(for: window)
    }

    func showStatistics() { showMain(); setStatisticsVisible(true) }
    @objc private func toggleStatistics() { setStatisticsVisible(!statisticsVisible) }
    private func setStatisticsVisible(_ visible: Bool) {
        statisticsVisible = visible; compactStatistics.isHidden = !visible
        statisticsButton.selected = visible; statisticsButton.setAccessibilityLabel(visible ? "작업 기록 닫기" : "작업 기록 열기")
        if visible { compactStatistics.refresh() }
        resizeWindow(width: visible ? 662 : 350, height: max(minimumContentHeight, window?.contentView?.bounds.height ?? minimumContentHeight))
        window?.contentView?.layoutSubtreeIfNeeded()
        HologramMotion.shared.refresh()
    }
    private func fitContentHeight() {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let wanted = max(minimumContentHeight, mainColumn.fittingSize.height + 8)
        resizeWindow(width: statisticsVisible ? 662 : 350, height: wanted)
    }
    private func resizeWindow(width: CGFloat, height: CGFloat) {
        guard let window else { return }
        let target = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height)).size
        let minimum = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: minimumContentHeight)).size
        window.minSize = minimum; window.maxSize = NSSize(width: target.width, height: 940)
        var frame = window.frame; let top = frame.maxY
        frame.size = target; frame.origin.y = top - target.height
        if let screen = window.screen ?? NSScreen.main { frame.origin.x = min(frame.origin.x, screen.visibleFrame.maxX - frame.width); frame.origin.x = max(frame.origin.x, screen.visibleFrame.minX) }
        window.setFrame(frame, display: true, animate: !safeMode)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    @objc private func openDuration() {
        guard !running else { return }
        let body = mainStack([MainLabel("차단 시간", size: 14, weight: .semibold), MainLabel("1~720분", size: 11, ink: .secondary), NSStackView(views: [minutes, MainLabel("분")]), button("적용", action: #selector(applyDuration))], spacing: 12)
        let controller = NSViewController(); controller.view = mainInset(body, top: 18, left: 18, bottom: 18, right: 18)
        let popover = NSPopover(); popover.behavior = .transient; popover.animates = !safeMode; popover.contentViewController = controller; popover.contentSize = NSSize(width: 210, height: 160)
        durationPopover = popover; popover.show(relativeTo: durationButton.bounds, of: durationButton, preferredEdge: .maxY)
    }
    @objc private func applyDuration() { window?.makeFirstResponder(nil); changeMinutes(); durationPopover?.close() }

    @objc private func openSettings() {
        if settingsPopover?.isShown == true { settingsPopover?.close(); return }
        let controller = NSViewController(); let background = ShutterMainSurface(); background.panel = true; controller.view = background
        let close = button("", symbol: "xmark", action: #selector(closeSettings), identifier: "main.closeSettings"); close.setAccessibilityLabel("설정 닫기")
        let header = NSStackView(views: [MainLabel("설정", size: 15, weight: .semibold), NSView(), close])
        let targetTitle = MainLabel("작업 앱 · 하나만 선택", size: 11, weight: .medium, ink: .secondary)
        selectedAppLabel.lineBreakMode = .byTruncatingMiddle
        selectedAppLabel.identifier = NSUserInterfaceItemIdentifier("main.selectedApp")
        let choose = button("앱 선택…", symbol: "app.dashed", action: #selector(chooseApplication), identifier: "main.chooseApplication")
        choose.isEnabled = applicationSelectionEnabled && !running
        chooseAppButton = choose
        let targetRow = NSStackView(views: [selectedAppLabel, NSView(), choose])
        targetRow.spacing = 8
        selectedAppLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let targetHint = MainLabel("차단·자동 기록에 적용 · 차단 중에는 변경 불가", size: 10, ink: .secondary)
        let automaticTitle = MainLabel("자동 기록 · 활동이 없을 때 멈춤", size: 11, weight: .medium, ink: .secondary)
        let idleChoice = ShutterSegmentedControl(labels: ["3분", "5분", "10분"], trackingMode: .selectOne, target: self, action: #selector(changeAutomaticIdle(_:)))
        idleChoice.identifier = NSUserInterfaceItemIdentifier("main.automaticIdleMinutes")
        idleChoice.setAccessibilityLabel("자동 기록을 잠시 멈추는 비활동 시간")
        idleChoice.segmentDistribution = .fillEqually
        idleChoice.selectedSegment = [3, 5, 10].firstIndex(of: automaticIdleMinutes) ?? 1
        idleChoice.heightAnchor.constraint(equalToConstant: 28).isActive = true
        automaticIdleControl = idleChoice
        let automaticHint = MainLabel("키보드·마우스 활동이 없으면 잠시 쉬어요.\n입력한 내용은 읽거나 저장하지 않습니다.", size: 10, ink: .secondary)
        automaticHint.lineBreakMode = .byWordWrapping; automaticHint.maximumNumberOfLines = 2
        let appearanceTitle = MainLabel("화면 모드", size: 11, weight: .medium, ink: .secondary)
        let appearanceChoice = ShutterSegmentedControl(labels: GlodanceAppearance.allCases.map { $0.title }, trackingMode: .selectOne, target: self, action: #selector(selectAppearance(_:)))
        appearanceChoice.identifier = NSUserInterfaceItemIdentifier("main.appearance")
        appearanceChoice.setAccessibilityLabel("글로댄스 화면 모드")
        appearanceChoice.segmentDistribution = .fillEqually
        appearanceChoice.heightAnchor.constraint(equalToConstant: 30).isActive = true
        appearanceControl = appearanceChoice
        let appearanceHint = MainLabel("글로댄스에만 적용 · 네온은 어두운 화면", size: 10, ink: .secondary)
        let themeTitle = MainLabel("화면 색상", size: 11, weight: .medium, ink: .secondary)
        themeButtons.removeAll()
        var themeRows: [NSView] = []
        let themes = ShutterTheme.allCases
        for index in stride(from: 0, to: themes.count, by: 2) {
            let row = NSStackView(); row.distribution = .fillEqually; row.spacing = 7
            for theme in themes[index..<min(index + 2, themes.count)] {
                let choice = button(theme.title, symbol: theme == HoloTheme.current ? "checkmark.circle.fill" : "circle", action: #selector(selectTheme(_:)), identifier: "main.theme.\(theme.rawValue)")
                choice.tag = themes.firstIndex(of: theme)!; choice.selected = theme == HoloTheme.current
                choice.heightAnchor.constraint(equalToConstant: 33).isActive = true
                themeButtons[theme] = choice; row.addArrangedSubview(choice)
            }
            themeRows.append(row)
        }
        loginCheckbox.target = self; loginCheckbox.action = #selector(toggleLogin)
        loginCheckbox.font = .systemFont(ofSize: 12); loginCheckbox.identifier = NSUserInterfaceItemIdentifier("main.loginAtLaunch")
        loginCheckbox.state = loginEnabled ? .on : .off; loginCheckbox.isEnabled = onLoginToggle != nil
        loginStatus.lineBreakMode = .byWordWrapping; loginStatus.maximumNumberOfLines = 3
        settingsPermission.lineBreakMode = .byWordWrapping; settingsPermission.maximumNumberOfLines = 3
        let permission = button("손쉬운 사용 권한 설정", symbol: "hand.raised", action: #selector(openPermission), identifier: "main.settingsPermission")
        let writing = button("선택한 앱 열기", symbol: "square.and.pencil", action: #selector(openTargetApp), identifier: "main.openTargetApp")
        loginMinutesField.stringValue = String(configuredLoginMinutes)
        loginMinutesField.identifier = NSUserInterfaceItemIdentifier("main.loginMinutes")
        loginMinutesField.setAccessibilityLabel("로그인 자동 차단 시간 (분)")
        loginMinutesField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        loginMinutesField.widthAnchor.constraint(equalToConstant: 62).isActive = true
        loginMinutesField.target = self; loginMinutesField.action = #selector(saveLoginMinutes)
        let apply = button("적용", action: #selector(saveLoginMinutes), identifier: "main.applyLoginMinutes")
        let loginTimeRow = NSStackView(views: [loginMinutesField, MainLabel("분 · 1~720", size: 11, ink: .secondary), NSView(), apply])
        loginTimeRow.spacing = 8
        focusSettingsMessage.lineBreakMode = .byWordWrapping; focusSettingsMessage.maximumNumberOfLines = 3
        var settingsRows: [NSView] = [header, targetTitle, targetRow, targetHint, ShutterLine(), loginCheckbox, loginTimeRow, focusSettingsMessage, loginStatus]
        settingsRows += [ShutterLine(), automaticTitle, idleChoice, automaticHint, ShutterLine(), appearanceTitle, appearanceChoice, appearanceHint, ShutterLine(), themeTitle]
        settingsRows += themeRows
        settingsRows += [ShutterLine(), settingsPermission, permission, writing]
        let content = mainStack(settingsRows, spacing: 9)
        let fullWidthRows: [NSView] = [header, targetRow, targetHint, loginTimeRow, focusSettingsMessage, idleChoice, automaticHint, appearanceChoice, loginStatus, settingsPermission]
        for view in fullWidthRows + themeRows { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        let document = NSView(); document.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        background.addSubview(scroll); scroll.documentView = document
        content.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: background.topAnchor), scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 16), content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18), content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16)
        ])
        let popover = NSPopover(); popover.behavior = .transient; popover.animates = !safeMode
        popover.contentViewController = controller
        let viewportHeight = min(650, (window?.screen?.visibleFrame.height ?? 800) - 80)
        background.widthAnchor.constraint(equalToConstant: 330).isActive = true
        background.heightAnchor.constraint(equalToConstant: viewportHeight).isActive = true
        popover.contentSize = NSSize(width: 330, height: viewportHeight)
        settingsPopover = popover; refreshTheme()
        popover.show(relativeTo: settingsButton.bounds, of: settingsButton, preferredEdge: .maxY)
        background.layoutSubtreeIfNeeded()
        document.scroll(NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
    }
    func updateFocusPreferences(applicationName: String, loginMinutes: Int) {
        targetAppName = applicationName; configuredLoginMinutes = loginMinutes
        selectedAppLabel.stringValue = applicationName; selectedAppLabel.toolTip = applicationName
        loginMinutesField.stringValue = String(loginMinutes)
        loginCheckbox.title = "로그인할 때 자동 차단"
        automaticToggle.setAccessibilityLabel("\(applicationName) 작업 자동 기록")
    }
    func setApplicationSelectionEnabled(_ enabled: Bool) {
        applicationSelectionEnabled = enabled
        chooseAppButton?.isEnabled = enabled && !running
    }
    @objc private func chooseApplication() {
        guard applicationSelectionEnabled && !running else { return }
        settingsPopover?.close(); onChooseApplication?()
    }
    @objc private func saveLoginMinutes() {
        guard let value = Int(loginMinutesField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), (1...720).contains(value) else {
            focusSettingsMessage.stringValue = FocusPreferencesError.invalidMinutes.localizedDescription; return
        }
        guard let save = onLoginMinutesChanged else { return }
        if let error = save(value) { focusSettingsMessage.stringValue = error; return }
        configuredLoginMinutes = value; loginMinutesField.stringValue = String(value)
        focusSettingsMessage.stringValue = "저장됨 · 다음 로그인부터 \(value)분 자동 차단"
    }
    @objc private func closeSettings() { settingsPopover?.close() }
    @objc private func selectAppearance(_ sender: NSSegmentedControl) {
        guard GlodanceAppearance.allCases.indices.contains(sender.selectedSegment) else { return }
        HoloTheme.setAppearance(GlodanceAppearance.allCases[sender.selectedSegment], persist: !safeMode)
    }
    @objc private func selectTheme(_ sender: NSButton) {
        guard ShutterTheme.allCases.indices.contains(sender.tag) else { return }
        HoloTheme.setTheme(ShutterTheme.allCases[sender.tag], persist: !safeMode)
    }
    @objc private func toggleLogin() {
        let requested = loginCheckbox.state == .on
        guard let onLoginToggle else { loginCheckbox.state = loginEnabled ? .on : .off; return }
        if let result = onLoginToggle(requested) { loginStatus.stringValue = result }
        loginCheckbox.state = loginEnabled ? .on : .off
    }
    func updateLoginState(enabled: Bool, status: String) {
        loginEnabled = enabled; loginCheckbox.state = enabled ? .on : .off; loginStatus.stringValue = status
        loginStatus.toolTip = status
    }
    private func refreshTheme() {
        func update(_ view: NSView) {
            if view === compactStatistics { return }
            if let field = view as? MainLabel { field.refreshColor() }
            if let field = view as? NSTextField, !(field is MainLabel) { field.textColor = HoloTheme.ink; field.backgroundColor = HoloTheme.panel }
            view.needsDisplay = true; view.subviews.forEach(update)
        }
        if let content = window?.contentView { update(content) }
        if let settingsContentView { update(settingsContentView) }
        if let content = durationPopover?.contentViewController?.view { update(content) }
        earlyStopCheckbox.contentTintColor = HoloTheme.statisticsAccent; loginCheckbox.contentTintColor = HoloTheme.accent; automaticToggle.contentTintColor = HoloTheme.secondaryAccent
        automaticToday.textColor = HoloTheme.current == .neon ? HoloTheme.valueAccent : HoloTheme.ink
        countdown.textColor = HoloTheme.ink
        countdown.font = .monospacedDigitSystemFont(ofSize: countdown.stringValue.count > 5 ? 34 : 47, weight: HoloTheme.current == .neon ? .regular : .medium)
        goalPercent.textColor = HoloTheme.valueAccent
        goalProgress.invalidateIntrinsicContentSize()
        automaticStatus.textColor = automaticIsRecording ? HoloTheme.secondaryAccent : HoloTheme.secondary
        automaticSegment.textColor = HoloTheme.secondaryAccent
        appearanceControl?.selectedSegment = GlodanceAppearance.allCases.firstIndex(of: HoloTheme.appearance) ?? 0
        for (theme, button) in themeButtons { button.selected = theme == HoloTheme.current; button.symbol = theme == HoloTheme.current ? "checkmark.circle.fill" : "circle" }
        window?.displayIfNeeded()
    }
    func showMain() { showWindow(nil); window?.deminiaturize(nil); window?.makeKeyAndOrderFront(nil); window?.contentView?.layoutSubtreeIfNeeded(); NSApp.activate(ignoringOtherApps: true) }
    func windowDidMiniaturize(_ notification: Notification) { onMinimize?() }
    func windowWillClose(_ notification: Notification) { settingsPopover?.close(); durationPopover?.close(); onMinimize?() }
    func showMessage(_ text: String) { message.stringValue = text; message.toolTip = text }
    func updateAutomatic(enabled: Bool, status: String, todaySeconds: Double, segmentSeconds: Double, idleMinutes: Int, isRecording: Bool, isFocusRunning: Bool) {
        automaticToggle.state = enabled ? .on : .off
        automaticIsRecording = isRecording
        automaticIdleMinutes = [3, 5, 10].contains(idleMinutes) ? idleMinutes : 5
        automaticIdleControl?.selectedSegment = [3, 5, 10].firstIndex(of: automaticIdleMinutes) ?? 1
        self.todaySeconds = max(0, todaySeconds)
        automaticToday.stringValue = durationText(self.todaySeconds)
        automaticToday.font = .monospacedDigitSystemFont(ofSize: self.todaySeconds >= 3600 ? 16 : 22, weight: .medium)
        automaticToday.setAccessibilityValue(automaticToday.stringValue)
        automaticStatus.stringValue = status
        automaticStatus.textColor = isRecording ? HoloTheme.secondaryAccent : HoloTheme.secondary
        automaticSegment.stringValue = isRecording && !isFocusRunning && segmentSeconds > 0 ? "이번 \(clockText(segmentSeconds))" : ""
        automaticSegment.setAccessibilityLabel(automaticSegment.stringValue.isEmpty ? "" : "이번 작업 \(durationText(segmentSeconds))")
        automaticStatus.toolTip = automaticSegment.stringValue.isEmpty ? status : "\(status) · \(automaticSegment.stringValue)"
        automaticToday.toolTip = "자동 기록과 차단 시간을 합친 오늘의 작업 시간입니다. 같은 시간은 한 번만 더합니다."
        refreshGoalProgress()
    }
    func update(engine: SessionEngine, permission: Bool, guardActive: Bool) {
        let wasRunning = running; running = engine.isRunning; hasPermission = permission
        runningAllowsEarlyStop = engine.allowsEarlyStop; runningCanStop = engine.canUserStop
        chooseAppButton?.isEnabled = applicationSelectionEnabled && !running
        mode.isEnabled = !running; minutes.isEnabled = !running; durationButton.isEnabled = !running
        presetButtons.forEach { $0.isEnabled = !running }
        if running {
            mode.selectedSegment = engine.mode == .stopwatch ? 1 : 0; presetsRow.isHidden = engine.mode == .stopwatch
            countdown.stringValue = clockText(engine.mode == .countdown ? engine.remaining : engine.elapsed)
            timerCaption.stringValue = engine.mode == .countdown ? "남은 차단 시간" : "차단 경과 시간"
            countdown.font = .monospacedDigitSystemFont(ofSize: countdown.stringValue.count > 5 ? 34 : 47, weight: HoloTheme.current == .neon ? .regular : .medium)
            dial.fraction = engine.mode == .countdown ? engine.remaining / max(1, engine.current?.plannedSeconds ?? 1) : 1
            status.stringValue = guardActive ? "차단 중" : "차단 확인 중"
            startButton.title = !engine.canUserStop ? "종료까지 해제 불가" : (engine.mode == .countdown ? "중도 해제…" : "정지 · 차단 해제")
            startButton.symbol = engine.canUserStop ? "stop.fill" : "lock.fill"
        } else {
            status.stringValue = "차단 꺼짐"; startButton.title = "차단 시작"; startButton.symbol = "play.fill"
            if wasRunning { selectTimerMode() }
        }
        startButton.isEnabled = running ? engine.canUserStop : (permission && !safeMode); startButton.needsDisplay = true
        startButton.showsFlowingLight = running && engine.canUserStop
        refreshEarlyStopControls(mode: running ? engine.mode : (mode.selectedSegment == 1 ? .stopwatch : .countdown))
        permissionButton.isHidden = permission || running || safeMode
        settingsPermission.stringValue = safeMode ? "검증 화면 · 실제 앱 차단은 실행하지 않습니다." : (permission ? "손쉬운 사용 권한이 허용되어 있습니다." : "차단을 시작하려면 손쉬운 사용 권한이 필요합니다. 자동 기록은 별도로 사용할 수 있습니다.")
        if safeMode { message.stringValue = "검증 화면 · 실제 차단은 실행하지 않습니다" }
        else if !permission { message.stringValue = "차단 시작에는 권한이 필요합니다" }
        else if message.stringValue.contains("권한이 필요") { message.stringValue = "선택한 앱 · 메모 · 글로댄스만 허용" }
        todaySeconds = engine.store.dailyTotals(days: 1).last?.seconds ?? 0
        refreshGoalProgress()
        if statisticsVisible { compactStatistics.refresh() }
        if let error = engine.store.persistenceError { message.stringValue = error; message.toolTip = error }
    }
}
