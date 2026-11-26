import AppKit

struct FocusApplication: Codable, Equatable {
    let bundleID: String
    let name: String
    var path: String?
    static let scrivener = FocusApplication(bundleID: "com.literatureandlatte.scrivener3", name: "스크리브너")

    static func selected(at url: URL) throws -> FocusApplication {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier, !identifier.isEmpty,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
              !["kr.personal.workmode", "kr.personal.glodance.flex", Bundle.main.bundleIdentifier ?? ""].contains(identifier),
              !AppAccessPolicy.systemPrompts.contains(identifier) else {
            throw FocusPreferencesError.invalidApplication
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return FocusApplication(bundleID: identifier, name: name, path: url.path)
    }

    var resolvedURL: URL? {
        if let path, let candidate = try? Self.selected(at: URL(fileURLWithPath: path)), candidate.bundleID == bundleID {
            return URL(fileURLWithPath: path)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let candidate = try? Self.selected(at: url), candidate.bundleID == bundleID else { return nil }
        return url
    }
}

enum FocusPreferencesError: LocalizedError {
    case invalidApplication, invalidMinutes, unreadable
    var errorDescription: String? {
        switch self {
        case .invalidApplication: return "글로댄스 이외의 실행 가능한 Mac 앱 하나를 선택해 주세요."
        case .invalidMinutes: return "로그인 자동 차단 시간은 1~720분 사이의 정수로 입력해 주세요."
        case .unreadable: return "작업 앱 설정을 읽지 못했습니다. 기존 파일을 보존했습니다."
        }
    }
}

/// Copy-specific, atomic settings. Active timers own their saved allocation;
/// changing these preferences affects only the next login.
final class FocusPreferences {
    private struct State: Codable {
        var version = 1
        var application = FocusApplication.scrivener
        var loginMinutes = 30
    }
    let storageURL: URL
    private var state = State()
    private(set) var loadError: String?
    var application: FocusApplication { state.application }
    var loginMinutes: Int { state.loginMinutes }
    init(storageURL: URL? = nil) {
        self.storageURL = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GlodanceFlex/focus-preferences.json")
        guard FileManager.default.fileExists(atPath: self.storageURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(State.self, from: Data(contentsOf: self.storageURL))
            guard saved.version == 1, (1...720).contains(saved.loginMinutes),
                  !saved.application.bundleID.isEmpty, !saved.application.name.isEmpty,
                  !["kr.personal.workmode", "kr.personal.glodance.flex"].contains(saved.application.bundleID),
                  !AppAccessPolicy.systemPrompts.contains(saved.application.bundleID) else { throw FocusPreferencesError.unreadable }
            state = saved
        } catch { loadError = FocusPreferencesError.unreadable.localizedDescription }
    }
    func selectApplication(at url: URL) throws {
        var next = state
        next.application = try FocusApplication.selected(at: url)
        try save(next)
    }
    func setLoginMinutes(_ minutes: Int) throws {
        guard (1...720).contains(minutes) else { throw FocusPreferencesError.invalidMinutes }
        var next = state; next.loginMinutes = minutes
        try save(next)
    }
    private func save(_ next: State) throws {
        guard loadError == nil else { throw FocusPreferencesError.unreadable }
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(next).write(to: storageURL, options: .atomic)
        state = next
    }
}
