import AppKit

/// One clock keeps all holographic marks on the same sheet of moving light.
/// Only visible controls redraw; hidden windows and reduced motion use no timer.
final class HologramMotion {
    static let shared = HologramMotion()
    private struct Entry {
        weak var view: NSView?
        let active: () -> Bool
    }
    private var entries: [Entry] = []
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private let origin = ProcessInfo.processInfo.systemUptime - 4.9
    private(set) var phase: Double = 0.35
    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private init() {
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            .shutterThemeChanged, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSApplication.didBecomeActiveNotification
        ]
        observers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        workspaceObservers = [NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }]
    }

    func track(_ view: NSView, active: @escaping () -> Bool = { true }) {
        entries.removeAll { $0.view == nil || $0.view === view }
        entries.append(Entry(view: view, active: active))
        refresh()
    }

    private func isVisible(_ view: NSView) -> Bool {
        guard !NSApp.isHidden, let window = view.window, window.isVisible,
              !window.isMiniaturized, window.occlusionState.contains(.visible),
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return false }
        return true
    }

    func refresh() {
        entries.removeAll { $0.view == nil }
        let visible = entries.filter { entry in
            guard let view = entry.view else { return false }
            return entry.active() && isVisible(view)
        }
        let shouldAnimate = HoloTheme.current == .hologram && !reducesMotion && !visible.isEmpty
        if !shouldAnimate {
            timer?.invalidate(); timer = nil
            if reducesMotion { phase = 0.35 }
            visible.forEach { $0.view?.needsDisplay = true }
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 1.0 / 120.0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    private func tick() {
        phase = ((ProcessInfo.processInfo.systemUptime - origin) / 14).truncatingRemainder(dividingBy: 1)
        var drew = false
        for entry in entries {
            guard let view = entry.view, entry.active(), isVisible(view) else { continue }
            view.needsDisplay = true; drew = true
        }
        if !drew || reducesMotion || HoloTheme.current != .hologram { refresh() }
    }
}
