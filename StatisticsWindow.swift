import AppKit

private struct StatBar {
    var label: String
    var detail: String
    var seconds: Double
    var emphasis: Bool = false
}

private final class StatisticsDocumentView: NSView {
    override var isFlipped: Bool { true }
    var onLayout: (() -> Void)?
    override func layout() { super.layout(); onLayout?() }
}

private final class StatisticsBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        HoloTheme.background.setFill(); bounds.fill()
    }
}

private final class StatisticsSurfaceView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        HoloTheme.panel.setFill(); path.fill()
        HoloTheme.line.setStroke(); path.lineWidth = 1; path.stroke()
    }
}

private final class StatisticsGoalMeter: NSView {
    var doubleValue = 0.0 { didSet { needsDisplay = true; HologramMotion.shared.refresh() } }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 8) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in (self?.doubleValue ?? 0) > 0 }
    }
    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        HoloTheme.track.setFill(); track.fill()
        let fraction = doubleValue.isFinite ? min(1, max(0, doubleValue)) : 0
        guard fraction > 0 else { return }
        let fill = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height), xRadius: 4, yRadius: 4)
        if HoloTheme.current == .hologram { HoloTheme.fillHologram(fill, field: fill.bounds, phase: HologramMotion.shared.phase) }
        else if HoloTheme.current == .neon { HoloTheme.valueAccent.setFill(); fill.fill() }
        else { HoloTheme.fill(fill, angle: 0) }
    }
}

private final class StatisticsBarChart: NSView {
    var bars: [StatBar] = [] {
        didSet {
            if oldValue.count != bars.count { hoverIndex = nil }
            needsDisplay = true
            updateAccessibility()
            HologramMotion.shared.refresh()
        }
    }
    var onHover: ((String?) -> Void)?
    var lightField: (() -> NSRect)?
    var representsHours = false
    private func neonColor(for bar: StatBar) -> NSColor {
        representsHours ? HoloTheme.secondaryAccent : (bar.emphasis ? HoloTheme.accent : HoloTheme.statisticsAccent)
    }
    private var hoverIndex: Int?
    var hoverDetail: String? {
        guard let hoverIndex, bars.indices.contains(hoverIndex) else { return nil }
        let bar = bars[hoverIndex]
        return "\(bar.detail) · \(durationText(bar.seconds))"
    }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    private var plot: NSRect { NSRect(x: 56, y: 22, width: max(1, bounds.width - 68), height: max(1, bounds.height - 60)) }
    private var maximum: Double { max(60, bars.map(\.seconds).max() ?? 0) }
    private func barPath(at index: Int) -> NSBezierPath {
        let frame = plot
        let unit = frame.width / CGFloat(max(1, bars.count))
        let height = max(2, frame.height * CGFloat(max(0, bars[index].seconds) / maximum))
        let width = min(54, max(3, unit * (bars.count > 15 ? 0.66 : 0.56)))
        let x = frame.minX + CGFloat(index) * unit + (unit - width) / 2
        return NSBezierPath(roundedRect: NSRect(x: x, y: frame.maxY - height, width: width, height: height), xRadius: bars[index].seconds > 0 ? 3 : 1, yRadius: bars[index].seconds > 0 ? 3 : 1)
    }
    var illuminatedBounds: NSRect {
        bars.indices.filter { bars[$0].seconds > 0 }.reduce(NSRect.null) { $0.union(barPath(at: $1).bounds) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        HologramMotion.shared.track(self) { [weak self] in self?.bars.contains { $0.seconds > 0 } == true }
    }

    private func updateAccessibility() {
        setAccessibilityValue(bars.map { "\($0.detail) \(durationText($0.seconds))" }.joined(separator: ", "))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let frame = plot
        guard frame.contains(point), !bars.isEmpty else { clearHover(); return }
        let index = min(bars.count - 1, max(0, Int((point.x - frame.minX) / frame.width * Double(bars.count))))
        if hoverIndex != index {
            hoverIndex = index; needsDisplay = true
            onHover?(hoverDetail)
        }
    }
    override func mouseExited(with event: NSEvent) { clearHover() }
    private func clearHover() { hoverIndex = nil; needsDisplay = true; onHover?(nil) }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let frame = plot, highest = maximum
        let secondary = HoloTheme.secondary
        for fraction in [0.0, 0.5, 1.0] {
            let y = frame.maxY - frame.height * fraction
            HoloTheme.line.setStroke()
            let line = NSBezierPath(); line.move(to: NSPoint(x: frame.minX, y: y)); line.line(to: NSPoint(x: frame.maxX, y: y)); line.lineWidth = 0.5; line.stroke()
            drawText(axisText(highest * fraction), in: NSRect(x: 0, y: y - 7, width: 46, height: 16), size: 10, color: secondary, alignment: .right)
        }
        guard !bars.isEmpty else { return }
        let unit = frame.width / CGFloat(bars.count)
        let marks = NSBezierPath()
        for (index, bar) in bars.enumerated() {
            let path = barPath(at: index)
            if bar.seconds > 0 {
                if HoloTheme.current == .hologram { marks.append(path) }
                else if HoloTheme.current == .neon { neonColor(for: bar).setFill(); path.fill() }
                else { HoloTheme.fill(path, angle: 90) }
            }
            else { HoloTheme.track.setFill(); path.fill() }
        }
        if !marks.isEmpty {
            HoloTheme.fillHologram(marks, field: lightField?() ?? plot, phase: HologramMotion.shared.phase)
        }
        for (index, bar) in bars.enumerated() {
            let height = frame.height * CGFloat(max(0, bar.seconds) / highest)
            if height > 0 {
                let path = barPath(at: index)
                if hoverIndex == index || bar.emphasis {
                    let outline = HoloTheme.current == .neon ? neonColor(for: bar) : HoloTheme.accent
                    outline.withAlphaComponent(0.55).setStroke(); path.lineWidth = 0.8; path.stroke()
                }
            }
            let labelColor = HoloTheme.current == .neon && bar.emphasis ? HoloTheme.accent : secondary
            drawText(bar.label, in: NSRect(x: frame.minX + CGFloat(index) * unit - 6, y: frame.maxY + 10, width: unit + 12, height: 18), size: 10, color: labelColor, alignment: .center)
            if bars.count <= 7 && bar.seconds > 0 {
                drawText(compactText(bar.seconds), in: NSRect(x: frame.minX + CGFloat(index) * unit - 8, y: frame.maxY - height - 18, width: unit + 16, height: 16), size: 10, color: HoloTheme.ink, alignment: .center)
            }
        }
    }

    private func axisText(_ seconds: Double) -> String {
        if seconds == 0 { return "0" }
        if seconds >= 3600 { return String(format: "%.1f시간", seconds / 3600) }
        return "\(Int(seconds / 60))분"
    }
    private func compactText(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds))초" }
        return seconds >= 3600 ? String(format: "%.1f시간", seconds / 3600) : "\(Int(seconds / 60))분"
    }
    private func drawText(_ text: String, in rect: NSRect, size: CGFloat, color: NSColor, alignment: NSTextAlignment) {
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = alignment
        (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph])
    }
}

final class StatisticsWindowController: NSWindowController {
    private let store: SessionStore
    private let goalStore: DailyGoalStore
    private let onReturn: () -> Void
    private let period = ShutterSegmentedControl(labels: ["최근 7일", "최근 30일"], trackingMode: .selectOne, target: nil, action: nil)
    private let todayValue = NSTextField(labelWithString: "0초")
    private let periodValue = NSTextField(labelWithString: "0초")
    private let peakValue = NSTextField(labelWithString: "기록 없음")
    private let periodTitle = NSTextField(labelWithString: "최근 7일 합계")
    private let goalCaption = NSTextField(labelWithString: "하루 목표 미설정")
    private let goalProgress = StatisticsGoalMeter()
    private let dailyChart = StatisticsBarChart()
    private let hourlyChart = StatisticsBarChart()
    private let dailyDetail = NSTextField(labelWithString: "날짜별 작업 시간")
    private let hourlyDetail = NSTextField(labelWithString: "같은 시간대의 작업 시간을 합산합니다.")
    private let history = NSStackView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var themeObserver: NSObjectProtocol?
    private var appliedInk = HoloTheme.ink
    private var appliedSecondary = HoloTheme.secondary
    private var appliedAccent = HoloTheme.accent
    private var selectedDays: Int { period.selectedSegment == 1 ? 30 : 7 }

    init(store: SessionStore, goalStore: DailyGoalStore, onReturn: @escaping () -> Void) {
        self.store = store; self.goalStore = goalStore; self.onReturn = onReturn
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 790), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "사용 통계 · 글로댄스"
        window.backgroundColor = HoloTheme.background
        window.minSize = NSSize(width: 680, height: 540)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent()
        window.center()
        refresh()
        themeObserver = NotificationCenter.default.addObserver(forName: .shutterThemeChanged, object: nil, queue: .main) { [weak self] _ in self?.refreshTheme() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) } }

    private func refreshTheme() {
        func update(_ view: NSView) {
            if let field = view as? NSTextField, let color = field.textColor {
                if color.isEqual(appliedInk) { field.textColor = HoloTheme.ink }
                else if color.isEqual(appliedSecondary) { field.textColor = HoloTheme.secondary }
                else if color.isEqual(appliedAccent) { field.textColor = HoloTheme.accent }
            }
            view.needsDisplay = true
            view.subviews.forEach(update)
        }
        window?.backgroundColor = HoloTheme.background
        if let content = window?.contentView { update(content) }
        appliedInk = HoloTheme.ink; appliedSecondary = HoloTheme.secondary; appliedAccent = HoloTheme.accent
        refresh()
    }

    func showStatistics() {
        refresh()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func refresh() {
        let days = selectedDays
        let totals = store.dailyTotals(days: days)
        let hours = store.hourlyTotals(days: days)
        let today = totals.last?.seconds ?? 0
        todayValue.stringValue = durationText(today)
        let progress = goalStore.progress(todaySeconds:today)
        goalCaption.stringValue = progress.caption
        goalCaption.textColor = HoloTheme.current == .neon && progress.isConfigured ? HoloTheme.valueAccent : (progress.isReached ? HoloTheme.accent : HoloTheme.secondary)
        goalProgress.doubleValue = progress.fraction
        goalProgress.setAccessibilityValue(progress.isConfigured ? "\(progress.percent)%" : "미설정")
        periodValue.stringValue = durationText(totals.reduce(0) { $0 + $1.seconds })
        periodTitle.stringValue = "최근 \(days)일 합계"
        if let peak = hours.max(by: { $0.seconds < $1.seconds }), peak.seconds > 0 {
            peakValue.stringValue = "\(peak.hour)–\(peak.hour + 1)시"
        } else { peakValue.stringValue = "기록 없음" }
        let short = DateFormatter(); short.locale = Locale(identifier: "ko_KR"); short.dateFormat = "M/d"
        let long = DateFormatter(); long.locale = Locale(identifier: "ko_KR"); long.dateFormat = "M월 d일 (E)"
        dailyChart.bars = totals.enumerated().map { index, day in
            StatBar(label: days == 7 || index % 5 == 0 || index == totals.count - 1 ? short.string(from: day.date) : "", detail: long.string(from: day.date), seconds: day.seconds, emphasis: index == totals.count - 1)
        }
        hourlyChart.bars = hours.map { StatBar(label: $0.hour % 3 == 0 || $0.hour == 23 ? "\($0.hour)" : "", detail: "\($0.hour):00–\($0.hour + 1):00", seconds: $0.seconds) }
        dailyDetail.stringValue = dailyChart.hoverDetail ?? "날짜별 작업 시간 · 최근 \(days)일"
        hourlyDetail.stringValue = hourlyChart.hoverDetail ?? "같은 시간대의 작업 시간을 합산합니다. · 최근 \(days)일"
        let errors = [store.persistenceError,goalStore.persistenceError].compactMap { $0 }
        errorLabel.stringValue = errors.joined(separator:"\n")
        errorLabel.isHidden = errors.isEmpty
        rebuildHistory()
    }

    private func buildContent() {
        let root = StatisticsBackgroundView()
        window?.contentView = root
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(scroll)
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo: root.topAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        let document = StatisticsDocumentView(); document.translatesAutoresizingMaskIntoConstraints = false
        document.onLayout = { [weak self] in
            self?.dailyChart.needsDisplay = true; self?.hourlyChart.needsDisplay = true
            HologramMotion.shared.refresh()
        }
        dailyChart.lightField = { [weak self, weak document] in
            guard let self, let document else { return .zero }
            return self.sharedLightField(in: self.dailyChart, relativeTo: document)
        }
        hourlyChart.lightField = { [weak self, weak document] in
            guard let self, let document else { return .zero }
            return self.sharedLightField(in: self.hourlyChart, relativeTo: document)
        }
        scroll.documentView = document
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        let content = NSStackView(); content.orientation = .vertical; content.alignment = .leading; content.spacing = 24
        content.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28), content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28), content.topAnchor.constraint(equalTo: document.topAnchor, constant: 28), content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)])

        let title = label("사용 통계", size: 27, weight: .semibold)
        let back = NSButton(title: "글로댄스로 돌아가기", target: self, action: #selector(returnToMain)); back.bezelStyle = .rounded
        let header = NSStackView(views: [title, NSView(), back]); header.orientation = .horizontal
        fullWidth(header, in: content)
        let explanation = NSTextField(wrappingLabelWithString: "작업 시간은 선택한 앱 자동 기록과 차단 시간을 합친 값입니다. 차단 중에는 차단 시간으로만 기록하며, 같은 시간을 두 번 더하지 않습니다. 자동 기록은 다른 앱을 사용하거나 오래 활동이 없을 때 잠시 멈춥니다.")
        explanation.font = .systemFont(ofSize: 13); explanation.textColor = HoloTheme.secondary
        fullWidth(explanation, in: content)
        goalCaption.font = .systemFont(ofSize:13,weight:.medium)
        goalCaption.identifier = NSUserInterfaceItemIdentifier("statistics.dailyGoalCaption")
        goalProgress.setAccessibilityElement(true)
        goalProgress.setAccessibilityRole(.progressIndicator)
        goalProgress.setAccessibilityLabel("오늘 하루 목표 달성률")
        let goalSection = NSStackView(views:[goalCaption,goalProgress])
        goalSection.orientation = .vertical; goalSection.alignment = .leading; goalSection.spacing = 8
        goalProgress.widthAnchor.constraint(equalTo:goalSection.widthAnchor).isActive = true
        fullWidth(goalSection,in:content)
        period.segmentDistribution = .fillEqually; period.target = self; period.action = #selector(periodChanged); period.selectedSegment = 0
        period.neonStyle = .statistics
        content.addArrangedSubview(period)
        let summaries = NSStackView(views: [summaryCard(title: NSTextField(labelWithString: "오늘"), value: todayValue), summaryCard(title: periodTitle, value: periodValue), summaryCard(title: NSTextField(labelWithString: "가장 많이 사용한 시간대"), value: peakValue)])
        summaries.orientation = .horizontal; summaries.distribution = .fillEqually; summaries.spacing = 12
        fullWidth(summaries, in: content)
        dailyChart.setAccessibilityLabel("날짜별 작업 시간 그래프")
        hourlyChart.setAccessibilityLabel("시간대별 작업 시간 그래프")
        hourlyChart.representsHours = true
        dailyChart.onHover = { [weak self] text in guard let self else { return }; self.dailyDetail.stringValue = text ?? "날짜별 작업 시간 · 최근 \(self.selectedDays)일" }
        hourlyChart.onHover = { [weak self] text in guard let self else { return }; self.hourlyDetail.stringValue = text ?? "같은 시간대의 작업 시간을 합산합니다. · 최근 \(self.selectedDays)일" }
        fullWidth(chartCard(title: "날짜별", chart: dailyChart, detail: dailyDetail), in: content)
        fullWidth(chartCard(title: "시간대별", chart: hourlyChart, detail: hourlyDetail), in: content)
        content.addArrangedSubview(label("최근 기록", size: 18, weight: .semibold))
        history.orientation = .vertical; history.alignment = .leading; history.spacing = 0
        fullWidth(history, in: content)
        errorLabel.textColor = .systemRed; errorLabel.font = .systemFont(ofSize: 12)
        fullWidth(errorLabel, in: content)
    }

    private func sharedLightField(in view: NSView, relativeTo document: NSView) -> NSRect {
        var field = NSRect.null
        if !dailyChart.illuminatedBounds.isNull { field = field.union(dailyChart.convert(dailyChart.illuminatedBounds, to: document)) }
        if !hourlyChart.illuminatedBounds.isNull { field = field.union(hourlyChart.convert(hourlyChart.illuminatedBounds, to: document)) }
        return field.isNull ? view.bounds : view.convert(field, from: document)
    }

    private func summaryCard(title: NSTextField, value: NSTextField) -> NSView {
        title.font = .systemFont(ofSize: 12); title.textColor = HoloTheme.secondary
        value.font = .systemFont(ofSize: 25, weight: .medium)
        value.textColor = HoloTheme.ink
        value.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [title, value]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        return card(stack, inset: 18)
    }

    private func chartCard(title: String, chart: StatisticsBarChart, detail: NSTextField) -> NSView {
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.addArrangedSubview(label(title, size: 17, weight: .semibold))
        chart.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(chart)
        chart.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        chart.heightAnchor.constraint(equalToConstant: 200).isActive = true
        detail.font = .systemFont(ofSize: 12); detail.textColor = HoloTheme.secondary
        detail.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(detail)
        return card(stack, inset: 18)
    }

    private func rebuildHistory() {
        history.arrangedSubviews.forEach { history.removeArrangedSubview($0); $0.removeFromSuperview() }
        let recent = store.records.sorted { $0.start > $1.start }.prefix(30)
        guard !recent.isEmpty else {
            let empty = NSTextField(wrappingLabelWithString: "아직 기록이 없습니다. 자동 기록을 켜고 선택한 앱에서 작업하거나, 차단을 시작하면 여기에 표시됩니다.")
            empty.textColor = HoloTheme.secondary; empty.font = .systemFont(ofSize: 13)
            fullWidth(empty, in: history)
            return
        }
        let date = DateFormatter(); date.locale = Locale(identifier: "ko_KR"); date.dateFormat = "M/d (E) HH:mm"
        let time = DateFormatter(); time.locale = Locale(identifier: "ko_KR"); time.dateFormat = "HH:mm"
        for record in recent {
            let end = record.end.map { Calendar.current.isDate($0, inSameDayAs: record.start) ? time.string(from: $0) : date.string(from: $0) } ?? "진행 중"
            let range = label("\(date.string(from: record.start)) – \(end)", size: 13, weight: .medium)
            let mode = record.modeLabel
            let status = label("\(mode) · \(record.reason)", size: 11)
            status.textColor = HoloTheme.current == .neon ? (record.source == .automatic ? HoloTheme.secondaryAccent : HoloTheme.accent) : HoloTheme.secondary
            let descriptions = NSStackView(views: [range, status]); descriptions.orientation = .vertical; descriptions.alignment = .leading; descriptions.spacing = 5
            let duration = label(durationText(record.blockedSeconds), size: 15, weight: .medium)
            duration.textColor = HoloTheme.current == .neon ? HoloTheme.valueAccent : HoloTheme.ink
            duration.setContentHuggingPriority(.required, for: .horizontal)
            let row = NSStackView(views: [descriptions, NSView(), duration]); row.orientation = .horizontal; row.spacing = 14
            row.edgeInsets = NSEdgeInsets(top: 13, left: 0, bottom: 13, right: 0)
            fullWidth(row, in: history)
            let divider = NSBox(); divider.boxType = .separator
            fullWidth(divider, in: history)
        }
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text); field.font = .systemFont(ofSize: size, weight: weight); field.textColor = HoloTheme.ink; return field
    }
    private func card(_ inner: NSView, inset: CGFloat) -> NSView {
        let outer = StatisticsSurfaceView()
        inner.translatesAutoresizingMaskIntoConstraints = false; outer.addSubview(inner)
        NSLayoutConstraint.activate([inner.topAnchor.constraint(equalTo: outer.topAnchor, constant: inset), inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor, constant: -inset), inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: inset), inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor, constant: -inset)])
        return outer
    }
    private func fullWidth(_ view: NSView, in stack: NSStackView) {
        stack.addArrangedSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    @objc private func periodChanged() { refresh() }
    @objc private func returnToMain() { window?.orderOut(nil); onReturn() }
}
