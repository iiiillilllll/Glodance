import AppKit

private struct CompactDayBar {
    let label: String
    let detail: String
    let seconds: Double
    let isToday: Bool
}

private func compactStatText(_ text: String, rect: NSRect, size: CGFloat = 10, color: NSColor = HoloTheme.secondary, alignment: NSTextAlignment = .center, weight: NSFont.Weight = .regular) {
    let paragraph = NSMutableParagraphStyle(); paragraph.alignment = alignment
    (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph])
}

private final class CompactDailyBars: NSView {
    var bars: [CompactDayBar] = [] {
        didSet {
            if oldValue.count != bars.count { hovered = nil }
            needsDisplay = true
            setAccessibilityValue(bars.map { "\($0.detail) \(durationText($0.seconds))" }.joined(separator: ", "))
            HologramMotion.shared.refresh()
        }
    }
    var onHover: ((String?) -> Void)?
    var lightField: (() -> NSRect)?
    private var tracking: NSTrackingArea?
    private var hovered: Int?
    override var isFlipped: Bool { true }
    private var plot: NSRect { NSRect(x: 1, y: 10, width: max(1, bounds.width - 2), height: max(1, bounds.height - 33)) }
    private func barPath(at index: Int) -> NSBezierPath {
        let frame = plot
        let maximum = max(60, bars.map(\.seconds).max() ?? 0)
        let slot = frame.width / CGFloat(max(1, bars.count))
        let maximumWidth: CGFloat = HoloTheme.current == .neon && bars.count <= 7 ? 14 : 22
        let width = min(maximumWidth, max(2, slot * (bars.count > 7 ? 0.72 : 0.6)))
        let height = max(2, max(0, bars[index].seconds) / maximum * frame.height)
        let x = frame.minX + CGFloat(index) * slot + (slot - width) / 2
        return NSBezierPath(roundedRect: NSRect(x: x, y: frame.maxY - height, width: width, height: height), xRadius: min(3, width / 3), yRadius: 3)
    }
    var illuminatedBounds: NSRect {
        bars.indices.filter { bars[$0].seconds > 0 }.reduce(NSRect.null) { $0.union(barPath(at: $1).bounds) }
    }
    var hoverDetail: String? {
        guard let hovered, bars.indices.contains(hovered) else { return nil }
        return "\(bars[hovered].detail) · \(durationText(bars[hovered].seconds))"
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true); setAccessibilityRole(.group)
        setAccessibilityLabel("날짜별 작업 시간")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in self?.bars.contains { $0.seconds > 0 } == true }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard plot.contains(point), !bars.isEmpty else { clearHover(); return }
        let index = min(bars.count - 1, max(0, Int((point.x - plot.minX) / plot.width * CGFloat(bars.count))))
        if hovered != index { hovered = index; needsDisplay = true; onHover?(hoverDetail) }
    }
    override func mouseExited(with event: NSEvent) { clearHover() }
    private func clearHover() { hovered = nil; needsDisplay = true; onHover?(nil) }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let frame = plot
        for fraction in [0.0, 0.5, 1.0] {
            let line = NSBezierPath(); let y = frame.maxY - frame.height * fraction
            line.move(to: NSPoint(x: frame.minX, y: y)); line.line(to: NSPoint(x: frame.maxX, y: y))
            HoloTheme.line.withAlphaComponent(0.7).setStroke(); line.lineWidth = 0.5; line.stroke()
        }
        guard !bars.isEmpty else { return }
        let slot = frame.width / CGFloat(bars.count)
        // One clipped material for the whole graph; its field also includes the hourly strip.
        let marks = NSBezierPath()
        for (index, bar) in bars.enumerated() {
            let path = barPath(at: index)
            if bar.seconds > 0 {
                if HoloTheme.current == .hologram { marks.append(path) }
                else if HoloTheme.current == .neon {
                    (bar.isToday ? HoloTheme.accent : HoloTheme.statisticsAccent).setFill(); path.fill()
                }
                else { HoloTheme.fill(path, angle: 90) }
            }
            else { HoloTheme.track.setFill(); path.fill() }
        }
        if !marks.isEmpty {
            HoloTheme.fillHologram(marks, field: lightField?() ?? plot, phase: HologramMotion.shared.phase)
        }
        for (index, bar) in bars.enumerated() {
            let path = barPath(at: index)
            if bar.isToday || hovered == index {
                let outline = HoloTheme.current == .neon && !bar.isToday ? HoloTheme.statisticsAccent : HoloTheme.accent
                outline.withAlphaComponent(0.7).setStroke(); path.lineWidth = 0.7; path.stroke()
            }
            if !bar.label.isEmpty {
                let textWidth: CGFloat = bars.count > 7 ? 36 : slot + 4
                let textX = min(bounds.width - textWidth, max(0, frame.minX + (CGFloat(index) + 0.5) * slot - textWidth / 2))
                let todayColor = HoloTheme.current == .neon ? HoloTheme.accent : HoloTheme.ink
                compactStatText(bar.label, rect: NSRect(x: textX, y: frame.maxY + 7, width: textWidth, height: 15), size: 10, color: bar.isToday ? todayColor : HoloTheme.secondary, weight: bar.isToday ? .semibold : .regular)
            }
        }
    }
}

private final class CompactHourlyStrip: NSView {
    var hours: [HourTotal] = [] {
        didSet {
            needsDisplay = true
            setAccessibilityValue(hours.map { "\($0.hour)시 \(durationText($0.seconds))" }.joined(separator: ", "))
            HologramMotion.shared.refresh()
        }
    }
    var onHover: ((String?) -> Void)?
    var lightField: (() -> NSRect)?
    private func hourPath(_ hour: Int) -> NSBezierPath {
        let slot = bounds.width / 24
        return NSBezierPath(roundedRect: NSRect(x: CGFloat(hour) * slot + 1, y: 0, width: max(1, slot - 2), height: 21), xRadius: 2, yRadius: 2)
    }
    var illuminatedBounds: NSRect {
        hours.filter { $0.seconds > 0 }.reduce(NSRect.null) { $0.union(hourPath($1.hour).bounds) }
    }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true); setAccessibilityRole(.group)
        setAccessibilityLabel("시간대별 누적 작업 시간")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in self?.hours.contains { $0.seconds > 0 } == true }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= 0, point.y <= 22, bounds.width > 0 else { onHover?(nil); return }
        let index = min(23, max(0, Int(point.x / bounds.width * 24)))
        let seconds = hours.first(where: { $0.hour == index })?.seconds ?? 0
        onHover?("\(index)–\(index + 1)시 · \(durationText(seconds))")
    }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let maximum = max(60, hours.map(\.seconds).max() ?? 0)
        let field = lightField?() ?? NSRect(x: 0, y: 0, width: bounds.width, height: 21)
        let phase = HologramMotion.shared.phase
        for hour in 0..<24 {
            let seconds = hours.first(where: { $0.hour == hour })?.seconds ?? 0
            let path = hourPath(hour)
            HoloTheme.track.setFill(); path.fill()
            if seconds > 0 {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.cgContext.setAlpha(0.28 + 0.72 * min(1, seconds / maximum))
                // Intensity conveys recorded time. Every slice samples the same plane and phase.
                if HoloTheme.current == .hologram { HoloTheme.fillHologram(path, field: field, phase: phase) }
                else if HoloTheme.current == .neon { HoloTheme.secondaryAccent.setFill(); path.fill() }
                else { HoloTheme.fill(path, angle: 90) }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        for hour in [0, 6, 12, 18, 24] {
            let x = min(bounds.width - 28, max(0, CGFloat(hour) / 24 * bounds.width - 14))
            compactStatText("\(hour)시", rect: NSRect(x: x, y: 27, width: 28, height: 14), size: 9)
        }
    }
}

private final class CompactStatisticsDocument: NSView {
    override var isFlipped: Bool { true }
}

/// A narrow, scrollable companion panel. It reads existing statistics without changing them.
final class CompactStatisticsView: NSView {
    private let store: SessionStore
    private let goalStore: DailyGoalStore
    var onClose: (() -> Void)?
    private let period = ShutterSegmentedControl(labels: ["7일", "30일"], trackingMode: .selectOne, target: nil, action: nil)
    private let totalLabel = NSTextField(labelWithString: "0초")
    private let averageLabel = NSTextField(labelWithString: "하루 평균 0초")
    private let goalLabel = NSTextField(labelWithString: "오늘의 목표 미설정")
    private let chart = CompactDailyBars()
    private let chartDetail = NSTextField(labelWithString: "날짜별 작업 시간")
    private let hourTitle = NSTextField(labelWithString: "작업 시간대 · 최근 7일")
    private let hours = CompactHourlyStrip()
    private let history = NSStackView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var historySignature = ""
    private var themeObserver: NSObjectProtocol?
    private var appliedInk = HoloTheme.ink
    private var appliedSecondary = HoloTheme.secondary
    private var appliedAccent = HoloTheme.accent
    private var selectedDays: Int { period.selectedSegment == 1 ? 30 : 7 }

    init(store: SessionStore, goalStore: DailyGoalStore) {
        self.store = store; self.goalStore = goalStore
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("main.compactStatistics")
        build()
        refresh()
        themeObserver = NotificationCenter.default.addObserver(forName: .shutterThemeChanged, object: nil, queue: .main) { [weak self] _ in self?.refreshTheme() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) } }
    override var intrinsicContentSize: NSSize { NSSize(width: 300, height: 490) }
    override func layout() {
        super.layout()
        chart.needsDisplay = true; hours.needsDisplay = true
        HologramMotion.shared.refresh()
    }
    private func sharedLightField(in view: NSView) -> NSRect {
        var field = NSRect.null
        if !chart.illuminatedBounds.isNull { field = field.union(chart.convert(chart.illuminatedBounds, to: self)) }
        if !hours.illuminatedBounds.isNull { field = field.union(hours.convert(hours.illuminatedBounds, to: self)) }
        return field.isNull ? view.bounds : view.convert(field, from: self)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true; chart.needsDisplay = true; hours.needsDisplay = true
    }
    private func refreshTheme() {
        func update(_ view: NSView) {
            if let field = view as? NSTextField, let color = field.textColor {
                if color.isEqual(appliedInk) { field.textColor = HoloTheme.ink }
                else if color.isEqual(appliedSecondary) { field.textColor = HoloTheme.secondary }
                else if color.isEqual(appliedAccent) { field.textColor = HoloTheme.accent }
            }
            if let button = view as? NSButton, button.contentTintColor?.isEqual(appliedSecondary) == true {
                button.contentTintColor = HoloTheme.secondary
            }
            view.needsDisplay = true
            view.subviews.forEach(update)
        }
        update(self)
        appliedInk = HoloTheme.ink; appliedSecondary = HoloTheme.secondary; appliedAccent = HoloTheme.accent
        // History contains source-specific colors. Rebuild even when the data
        // itself is unchanged so entering or leaving Neon restores every role.
        historySignature = ""
        refresh()
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 19, yRadius: 19)
        HoloTheme.panel.setFill(); path.fill()
        HoloTheme.line.setStroke(); path.lineWidth = 1; path.stroke()
    }

    func refresh() {
        let days = selectedDays
        let daily = store.dailyTotals(days: days)
        let hourly = store.hourlyTotals(days: days)
        let total = daily.reduce(0) { $0 + $1.seconds }
        totalLabel.stringValue = durationText(total)
        averageLabel.stringValue = "하루 평균 \(durationText(total / Double(days)))"
        let progress = goalStore.progress(todaySeconds: daily.last?.seconds ?? 0)
        goalLabel.stringValue = progress.isConfigured ? "오늘 목표 \(progress.percent)% · \(durationText(progress.todaySeconds))" : "오늘 \(durationText(progress.todaySeconds)) · 목표 미설정"
        goalLabel.textColor = HoloTheme.current == .neon && progress.isConfigured ? HoloTheme.valueAccent : (progress.isReached ? HoloTheme.accent : HoloTheme.secondary)
        let short = DateFormatter(); short.locale = Locale(identifier: "ko_KR"); short.dateFormat = days == 7 ? "E" : "M/d"
        let full = DateFormatter(); full.locale = Locale(identifier: "ko_KR"); full.dateFormat = "M월 d일 (E)"
        chart.bars = daily.enumerated().map { index, day in
            let showLabel = days == 7 || index == 0 || index == 7 || index == 14 || index == 21 || index == daily.count - 1
            return CompactDayBar(label: showLabel ? short.string(from: day.date) : "", detail: full.string(from: day.date), seconds: max(0, day.seconds), isToday: index == daily.count - 1)
        }
        chartDetail.stringValue = chart.hoverDetail ?? "날짜별 작업 시간 · 최근 \(days)일"
        hours.hours = hourly
        hourTitle.stringValue = "작업 시간대 · 최근 \(days)일"
        let errors = [store.persistenceError, goalStore.persistenceError].compactMap { $0 }
        errorLabel.stringValue = errors.joined(separator: "\n")
        errorLabel.isHidden = errors.isEmpty
        rebuildHistory()
    }

    private func build() {
        chart.lightField = { [weak self] in
            guard let self else { return .zero }
            return self.sharedLightField(in: self.chart)
        }
        hours.lightField = { [weak self] in
            guard let self else { return .zero }
            return self.sharedLightField(in: self.hours)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false; addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 1), scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1), scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1)
        ])
        let document = CompactStatisticsDocument(); document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        let content = NSStackView(); content.orientation = .vertical; content.alignment = .leading; content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 16), content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -18),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 19), content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -19)
        ])
        let close = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "작업 기록 닫기")!, target: self, action: #selector(closePanel))
        close.isBordered = false; close.contentTintColor = HoloTheme.secondary
        close.identifier = NSUserInterfaceItemIdentifier("main.closeCompactStatistics")
        close.toolTip = "작업 기록 닫기"
        close.widthAnchor.constraint(equalToConstant: 26).isActive = true
        close.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [label("작업 기록", size: 14, weight: .semibold), spacer, close])
        fullWidth(header, in: content)
        period.selectedSegment = 0; period.controlSize = .small
        period.neonStyle = .statistics
        period.segmentDistribution = .fillEqually; period.target = self; period.action = #selector(periodChanged)
        period.identifier = NSUserInterfaceItemIdentifier("main.compactStatisticsPeriod")
        period.setAccessibilityLabel("작업 기록 기간")
        content.addArrangedSubview(period)
        totalLabel.font = .monospacedDigitSystemFont(ofSize: 25, weight: .medium); totalLabel.textColor = HoloTheme.ink
        totalLabel.lineBreakMode = .byTruncatingTail
        totalLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sumSpacer = NSView(); sumSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let totalRow = NSStackView(views: [totalLabel, sumSpacer, label("작업 시간", size: 10, color: HoloTheme.secondary)])
        totalRow.alignment = .firstBaseline
        let recordingKinds = label("자동 기록 + 차단 시간", size: 10, color: HoloTheme.secondary)
        recordingKinds.toolTip = "같은 시간은 한 번만 더합니다."
        let summary = NSStackView(views: [totalRow, recordingKinds, averageLabel, goalLabel])
        summary.orientation = .vertical; summary.alignment = .leading; summary.spacing = 4
        totalRow.widthAnchor.constraint(equalTo: summary.widthAnchor).isActive = true
        [averageLabel, goalLabel].forEach { $0.font = .systemFont(ofSize: 10); $0.textColor = HoloTheme.secondary }
        fullWidth(summary, in: content)
        chart.heightAnchor.constraint(equalToConstant: 110).isActive = true
        chartDetail.font = .systemFont(ofSize: 10); chartDetail.textColor = HoloTheme.secondary
        chartDetail.lineBreakMode = .byTruncatingTail
        let dailyGroup = NSStackView(views: [chart, chartDetail])
        dailyGroup.orientation = .vertical; dailyGroup.alignment = .leading; dailyGroup.spacing = 2
        chart.widthAnchor.constraint(equalTo: dailyGroup.widthAnchor).isActive = true
        chartDetail.widthAnchor.constraint(equalTo: dailyGroup.widthAnchor).isActive = true
        fullWidth(dailyGroup, in: content)
        chart.onHover = { [weak self] text in guard let self else { return }; self.chartDetail.stringValue = text ?? "날짜별 작업 시간 · 최근 \(self.selectedDays)일" }
        hourTitle.font = .systemFont(ofSize: 10); hourTitle.textColor = HoloTheme.secondary
        hours.heightAnchor.constraint(equalToConstant: 43).isActive = true
        let hourlyGroup = NSStackView(views: [hourTitle, hours]); hourlyGroup.orientation = .vertical; hourlyGroup.alignment = .leading; hourlyGroup.spacing = 8
        hours.widthAnchor.constraint(equalTo: hourlyGroup.widthAnchor).isActive = true
        fullWidth(hourlyGroup, in: content)
        hours.onHover = { [weak self] text in guard let self else { return }; self.hourTitle.stringValue = text ?? "작업 시간대 · 최근 \(self.selectedDays)일" }
        let divider = NSBox(); divider.boxType = .separator
        fullWidth(divider, in: content)
        history.orientation = .vertical; history.alignment = .leading; history.spacing = 8
        fullWidth(history, in: content)
        errorLabel.font = .systemFont(ofSize: 10); errorLabel.textColor = .systemOrange
        fullWidth(errorLabel, in: content)
    }

    private func rebuildHistory() {
        let recent = Array(store.records.sorted { $0.start > $1.start }.prefix(3))
        let signature = recent.map { "\($0.id):\(Int($0.blockedSeconds)):\($0.end?.timeIntervalSince1970 ?? -1):\($0.reason):\($0.modeLabel)" }.joined(separator: "|")
        guard signature != historySignature || history.arrangedSubviews.isEmpty else { return }
        historySignature = signature
        history.arrangedSubviews.forEach { history.removeArrangedSubview($0); $0.removeFromSuperview() }
        history.addArrangedSubview(label("최근 기록", size: 10, color: HoloTheme.secondary))
        guard !recent.isEmpty else {
            let empty = NSTextField(wrappingLabelWithString: "자동 기록을 켜고 선택한 앱에서 작업하면 짧은 시간도 여기에 모입니다.")
            empty.font = .systemFont(ofSize: 11); empty.textColor = HoloTheme.secondary
            fullWidth(empty, in: history); return
        }
        let date = DateFormatter(); date.locale = Locale(identifier: "ko_KR"); date.dateFormat = "M/d HH:mm"
        let time = DateFormatter(); time.locale = Locale(identifier: "ko_KR"); time.dateFormat = "HH:mm"
        for record in recent {
            let end = record.end.map { Calendar.current.isDate($0, inSameDayAs: record.start) ? time.string(from: $0) : date.string(from: $0) } ?? "진행 중"
            let range = label("\(date.string(from: record.start))–\(end)", size: 10, color: HoloTheme.secondary)
            range.lineBreakMode = .byTruncatingMiddle
            range.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            range.toolTip = "\(record.modeLabel) · \(record.reason)"
            let kindColor = HoloTheme.current == .neon && record.source == .automatic ? HoloTheme.secondaryAccent : HoloTheme.accent
            let kind = label(record.modeLabel, size: 9, color: kindColor)
            let description = NSStackView(views: [range, kind]); description.orientation = .vertical; description.alignment = .leading; description.spacing = 2
            let value = label(durationText(record.blockedSeconds), size: 11, weight: .medium, color: HoloTheme.current == .neon ? HoloTheme.valueAccent : HoloTheme.ink)
            value.setContentCompressionResistancePriority(.required, for: .horizontal)
            let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [description, spacer, value]); row.spacing = 6
            fullWidth(row, in: history)
        }
    }
    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = HoloTheme.ink) -> NSTextField {
        let field = NSTextField(labelWithString: text); field.font = .systemFont(ofSize: size, weight: weight); field.textColor = color; return field
    }
    private func fullWidth(_ view: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    @objc private func periodChanged() { refresh() }
    @objc private func closePanel() { onClose?() }
}
