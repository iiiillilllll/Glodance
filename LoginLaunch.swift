import Foundation
import ServiceManagement

/// Controls the installed main app's login item. Construction has no side effects.
final class LoginLaunchController {
    private static let initialSetupKey = "launchAtLoginInitialSetupHandledV1"
    private static let installedPath = "/Applications/글로댄스-사본.app"
    private let mayManageLoginItem: Bool

    init(safeMode: Bool) {
        let isQA = CommandLine.arguments.contains {
            $0 == "--qa-dir" || $0.hasPrefix("--qa-dir=")
        }
        let bundle = Bundle.main
        let bundlePath = Self.canonicalPath(bundle.bundleURL)
        // A symlink to a temporary build must not qualify as an installed app.
        let expectedPath = Self.installedPath.precomposedStringWithCanonicalMapping
        let executableDirectory = bundle.executableURL.map {
            $0.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
                .path.precomposedStringWithCanonicalMapping
        }
        mayManageLoginItem = !safeMode && !isQA
            && bundle.bundleIdentifier == "kr.personal.glodance.flex"
            && bundlePath == expectedPath
            && executableDirectory == expectedPath + "/Contents/MacOS"
    }

    var isEnabled: Bool {
        guard mayManageLoginItem else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    var statusText: String {
        guard mayManageLoginItem else {
            return "응용 프로그램 폴더에 설치된 글로댄스-사본에서 설정할 수 있습니다."
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return "새로 로그인하면 설정한 시간 동안 자동 차단합니다."
        case .notRegistered:
            return "로그인 시 자동 실행이 꺼져 있습니다."
        case .requiresApproval:
            return Self.approvalMessage
        case .notFound:
            return "로그인 항목을 확인할 수 없습니다. 자동 실행을 다시 설정해 주세요."
        @unknown default:
            return "로그인 시 자동 실행 상태를 확인할 수 없습니다."
        }
    }

    /// Returns a user-facing error without preventing the rest of the app from running.
    func setEnabled(_ enabled: Bool) -> String? {
        guard mayManageLoginItem else {
            return "응용 프로그램 폴더에 설치된 글로댄스-사본에서 설정해 주세요."
        }
        // An explicit choice always supersedes the first-launch default, including
        // when a system error prevents the requested change from completing.
        UserDefaults.standard.set(true, forKey: Self.initialSetupKey)
        return apply(enabled)
    }

    /// The user requested this default once. Subsequent launches never override
    /// either an in-app choice or a change made in System Settings.
    func enableOnFirstInstalledLaunch() -> String? {
        guard mayManageLoginItem else { return nil }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.initialSetupKey) else { return nil }
        // Record the attempt before registering so errors don't cause repeated
        // registration attempts or consent prompts at every app launch.
        defaults.set(true, forKey: Self.initialSetupKey)
        return apply(true)
    }

    private func apply(_ enabled: Bool) -> String? {
        let service = SMAppService.mainApp
        let current = service.status
        if enabled {
            if current == .enabled { return nil }
            // This also means the user revoked consent in System Settings.
            // Never unregister/re-register to circumvent that choice.
            if current == .requiresApproval { return Self.approvalMessage }
        } else if current == .notRegistered || current == .notFound {
            return nil
        }

        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            // A concurrent system change may have already achieved the request.
            let after = service.status
            if Self.matchesRequestedState(after, enabled: enabled) { return nil }
            if enabled && after == .requiresApproval { return Self.approvalMessage }
            let action = enabled ? "켜지" : "꺼지"
            return "로그인 시 자동 실행이 \(action) 않았습니다. \(error.localizedDescription)"
        }

        let after = service.status
        if Self.matchesRequestedState(after, enabled: enabled) { return nil }
        if enabled && after == .requiresApproval { return Self.approvalMessage }
        return "로그인 시 자동 실행 설정을 확인할 수 없습니다. 잠시 후 다시 시도해 주세요."
    }

    private static func matchesRequestedState(_ status: SMAppService.Status, enabled: Bool) -> Bool {
        enabled ? status == .enabled : status == .notRegistered || status == .notFound
    }

    private static var approvalMessage: String {
        "시스템 설정 → 일반 → 로그인 항목에서 글로댄스-사본의 자동 실행을 허용해 주세요."
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }
}
