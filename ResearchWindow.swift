import AppKit
import WebKit

/// Applies to document navigation. Image/CSS/script requests are left to WebKit,
/// so Google's own image-results panel can display remote image resources.
enum ResearchNavigationPolicy {
    private static let searchHosts: Set<String> = [
        "google.com", "www.google.com", "google.co.kr", "www.google.co.kr"
    ]
    private static let consentHosts: Set<String> = [
        "consent.google.com", "consent.google.co.kr"
    ]
    private static let searchPaths: Set<String> = [
        "/", "/search", "/webhp", "/imghp", "/imgres", "/sorry/index", "/sorry/"
    ]
    private static let consentPaths: Set<String> = ["/", "/m", "/ml", "/save"]
    private static let challengePaths: Set<String> = [
        "/recaptcha/api2/anchor", "/recaptcha/api2/bframe", "/recaptcha/api2/fallback",
        "/recaptcha/enterprise/anchor", "/recaptcha/enterprise/bframe"
    ]

    private static func secureHost(_ url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              !url.absoluteString.contains("\\") else { return nil }
        return host
    }

    private static func isSearchPage(_ url: URL?) -> Bool {
        guard let url, let host = secureHost(url), searchHosts.contains(host) else { return false }
        return searchPaths.contains(url.path.isEmpty ? "/" : url.path)
    }

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, let host = secureHost(url) else { return false }
        if consentHosts.contains(host) {
            guard consentPaths.contains(url.path.isEmpty ? "/" : url.path) else { return false }
            // Consent is a narrow prerequisite to search. Every continuation
            // value must lead straight back to a permitted search document.
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return items.filter { $0.name.lowercased() == "continue" }.allSatisfy {
                guard let value = $0.value else { return false }
                return isSearchPage(URL(string: value))
            }
        }
        // Google's /url and /aclk endpoints redirect to external sites. Reject
        // them before they can take the user out of search, as well as checking
        // every final document URL again in the navigation delegate.
        return isSearchPage(url)
    }

    static func isAllowedSubframe(_ url: URL?) -> Bool {
        if isAllowed(url) { return true }
        guard let url, let host = secureHost(url),
              ["www.google.com", "www.recaptcha.net"].contains(host) else { return false }
        // Permit Google's normal anti-bot challenge, without extending the
        // top-level browser to an unrestricted website or bypassing the check.
        return challengePaths.contains(url.path)
    }

    static func isAllowedResponse(_ response: URLResponse, mainFrame: Bool, canShowMIMEType: Bool) -> Bool {
        guard (mainFrame ? isAllowed(response.url) : isAllowedSubframe(response.url)),
              canShowMIMEType,
              let mime = response.mimeType?.lowercased(),
              ["text/html", "application/xhtml+xml"].contains(mime) else { return false }
        if let response = response as? HTTPURLResponse,
           let disposition = response.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().contains("attachment") { return false }
        return true
    }

    static func blockedMessage(for url: URL?) -> String {
        let host = url?.host?.lowercased() ?? ""
        if host == "accounts.google.com" || host.hasPrefix("accounts.google.") {
            return "Google 로그인은 사용할 수 없습니다. 로그인 없이 검색하세요."
        }
        if url?.scheme?.lowercased() != "https" {
            return "다른 앱을 열거나 파일을 내려받는 링크는 차단됩니다."
        }
        return "Google 검색 결과와 이미지 미리보기만 열 수 있습니다. 외부 페이지를 차단했습니다."
    }

    static func searchURL(query: String, images: Bool) -> URL {
        var parts = URLComponents(string: "https://www.google.com/search")!
        parts.queryItems = [URLQueryItem(name: "q", value: query),
                            URLQueryItem(name: "hl", value: "ko")]
        if images { parts.queryItems?.append(URLQueryItem(name: "udm", value: "2")) }
        // URLQueryItem uses generic URL rules, while Google's forms treat a
        // literal '+' as a space. Preserve terms such as C++ with explicit %2B.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    static func queryParameter(_ name: String, in url: URL) -> String? {
        guard let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery else { return nil }
        func formDecoded(_ value: Substring) -> String? {
            String(value).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        for item in encoded.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pair.first, formDecoded(key) == name else { continue }
            return pair.count > 1 ? formDecoded(pair[1]) : ""
        }
        return nil
    }
}

private final class ResearchWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // WebKit's default menu includes system sharing, downloads and opening
        // another browser. Keep only ordinary text selection and copying.
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: "복사", action: #selector(NSText.copy(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "모두 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: ""))
    }
}

struct ResearchLoadState: Codable {
    let url: String?
    let title: String?
    let isLoading: Bool
    let estimatedProgress: Double
    let statusText: String
    let hasWarning: Bool
    let lastError: String?
    let lastBlockedURL: String?
    let blockedNavigationCount: Int
}

final class ResearchWindowController: NSWindowController, NSWindowDelegate,
                                      WKNavigationDelegate, WKUIDelegate {
    private let onReturn: () -> Void
    private let safeMode: Bool
    private let webView: WKWebView
    private let searchField = NSSearchField()
    private let modeControl = NSSegmentedControl(labels: ["일반", "이미지"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let backButton = NSButton()
    private let reloadButton = NSButton()
    private let statusLabel = NSTextField(wrappingLabelWithString: "Google 검색 결과와 이미지 미리보기를 이 창에서 확인할 수 있습니다.")
    private let progress = NSProgressIndicator()
    private var loadingObservation: NSKeyValueObservation?
    private var progressObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var lastQuery = ""
    private var hasLoadedPage = false
    private var hasStatusWarning = false
    private var lastNavigationError: String?
    private var lastBlockedURL: String?
    private var blockedNavigationCount = 0
    var onNavigationCompleted: ((ResearchLoadState) -> Void)?
    var onShowDrawer: (() -> Void)?

    init(safeMode: Bool = false, onReturn: @escaping () -> Void) {
        self.onReturn = onReturn
        self.safeMode = safeMode
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The default macOS WKWebView UA omits Safari's Version token, which
        // can make Google serve a legacy image grid without image previews.
        // Keep WebKit's native platform/engine UA and append compatibility
        // tokens using this Mac's installed Safari version. This does not alter
        // the navigation policy: Google account/authentication pages stay blocked.
        let safariURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
        let installedVersion = safariURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        let safariVersion = installedVersion.flatMap { version in
            version.range(of: "^[0-9]+(?:\\.[0-9]+)*$", options: .regularExpression) != nil ? version : nil
        } ?? "16.0"
        configuration.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15 WorkMode/1.0"
        // There is intentionally no script-message handler, user script or
        // native bridge attached to the remote research browser.
        webView = ResearchWebView(frame: .zero, configuration: configuration)
        let researchWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 710),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                      backing: .buffered, defer: false)
        researchWindow.title = "글로댄스 · 구글 검색"
        researchWindow.minSize = NSSize(width: 680, height: 480)
        researchWindow.isReleasedWhenClosed = false
        if !safeMode { researchWindow.setFrameAutosaveName("WorkModeResearchWindow") }
        researchWindow.center()
        super.init(window: researchWindow)
        researchWindow.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        buildInterface()
        observeLoading()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Native navigation metadata only; does not evaluate page scripts or read
    /// the page body. The QA runner uses a fresh, nonpersistent Google session.
    func inspectLoadState() -> ResearchLoadState {
        ResearchLoadState(url: webView.url?.absoluteString,
                          title: webView.title,
                          isLoading: webView.isLoading,
                          estimatedProgress: webView.estimatedProgress,
                          statusText: statusLabel.stringValue,
                          hasWarning: hasStatusWarning,
                          lastError: lastNavigationError,
                          lastBlockedURL: lastBlockedURL,
                          blockedNavigationCount: blockedNavigationCount)
    }

    /// QA-only entry point; uses the same actual WebKit delegates as links.
    /// It cannot navigate at all on the installed app's normal controller.
    @discardableResult
    func qaAttemptNavigation(to url: URL) -> Bool {
        guard safeMode else { return false }
        webView.load(URLRequest(url: url))
        return true
    }

    /// Produces a WebKit-rendered image of the public search page in QA mode.
    /// This never captures the desktop, other applications or the user's draft.
    func snapshotWebView(completion: @escaping (NSImage?, Error?) -> Void) {
        guard safeMode, ResearchNavigationPolicy.isAllowed(webView.url) else {
            completion(nil, NSError(domain: "WorkModeResearchQA", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey:
                                        "Snapshots require safeMode and a permitted Google page."]))
            return
        }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        webView.takeSnapshot(with: configuration, completionHandler: completion)
    }

    private func notifyNavigationCompleted() {
        onNavigationCompleted?(inspectLoadState())
    }

    /// Does not access Google until explicitly called. Existing results are kept
    /// when this window is reopened without a new query.
    func showSearch(query: String? = nil, images: Bool = false) {
        showWindow(nil)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchField.stringValue = query
            modeControl.selectedSegment = images ? 1 : 0
            performSearch(nil)
        } else if !hasLoadedPage {
            modeControl.selectedSegment = images ? 1 : 0
            hasLoadedPage = true
            webView.load(URLRequest(url: URL(string: "https://www.google.com/?hl=ko")!))
        }
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    private func buildInterface() {
        guard let window else { return }
        let content = NativeWindowSurface(frame: .zero)
        window.contentView = content

        let titleLabel = NSTextField(labelWithString: "구글 검색")
        titleLabel.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "검색 결과와 이미지 미리보기만 허용")
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [titleLabel, subtitle])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 5

        let returnButton = NSButton(title: "선택한 앱로", target: self, action: #selector(returnToWriting))
        returnButton.bezelStyle = .rounded
        returnButton.controlSize = .large
        returnButton.keyEquivalent = "w"
        returnButton.keyEquivalentModifierMask = [.command]
        returnButton.toolTip = "검색창을 닫고 선택한 앱로 돌아갑니다. ⌘W"
        let drawerButton = NSButton(title: "이미지 서랍", target: self, action: #selector(showDrawer))
        drawerButton.bezelStyle = .rounded
        drawerButton.controlSize = .large
        let spacer = NSView()
        let headingRow = NSStackView(views: [heading, spacer, drawerButton, returnButton])
        headingRow.spacing = 12
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "이전 검색 화면")
        backButton.bezelStyle = .rounded
        backButton.target = self
        backButton.action = #selector(goBack)
        backButton.toolTip = "이전 검색 화면"
        backButton.isEnabled = false
        reloadButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "다시 불러오기")
        reloadButton.bezelStyle = .rounded
        reloadButton.target = self
        reloadButton.action = #selector(reloadPage)
        reloadButton.toolTip = "검색 결과 다시 불러오기"
        searchField.placeholderString = "Google 검색어"
        searchField.font = NSFont.systemFont(ofSize: 14)
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(performSearch(_:))
        searchField.setAccessibilityLabel("Google 검색어")
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(changeSearchMode)
        modeControl.setAccessibilityLabel("검색 종류")
        let searchButton = NSButton(title: "검색", target: self, action: #selector(performSearch(_:)))
        searchButton.bezelStyle = .rounded
        let searchRow = NSStackView(views: [backButton, reloadButton, searchField, modeControl, searchButton])
        searchRow.spacing = 8
        searchRow.distribution = .fill

        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        let footer = NSTextField(labelWithString: "외부 페이지 · 다운로드 · 파일 업로드 · 다른 앱 열기 차단")
        footer.font = NSFont.systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail

        for view in [headingRow, searchRow, statusLabel, progress, webView, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            headingRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            headingRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            headingRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            searchRow.topAnchor.constraint(equalTo: headingRow.bottomAnchor, constant: 16),
            searchRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            searchRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            searchRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            statusLabel.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 9),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 15),
            progress.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            progress.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            webView.topAnchor.constraint(equalTo: progress.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.topAnchor.constraint(equalTo: webView.bottomAnchor, constant: 8),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -9)
        ])
    }

    private func observeLoading() {
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            self?.progress.isHidden = !view.isLoading
        }
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            self?.progress.doubleValue = view.estimatedProgress
        }
        backObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            self?.backButton.isEnabled = view.canGoBack
        }
    }

    private func setStatus(_ message: String, warning: Bool = false) {
        hasStatusWarning = warning
        statusLabel.stringValue = message
        statusLabel.textColor = warning ? .systemOrange : .secondaryLabelColor
        statusLabel.setAccessibilityValue(message)
    }

    private func recordBlock(_ url: URL?, mainFrame: Bool, reason: String, message: String? = nil) {
        blockedNavigationCount += 1
        lastBlockedURL = url?.absoluteString
        if mainFrame {
            lastNavigationError = reason
            setStatus(message ?? ResearchNavigationPolicy.blockedMessage(for: url), warning: true)
        }
    }

    @objc private func performSearch(_ sender: Any?) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            window?.makeFirstResponder(searchField)
            return
        }
        lastQuery = query
        hasLoadedPage = true
        setStatus("Google 검색을 불러오는 중…")
        webView.load(URLRequest(url: ResearchNavigationPolicy.searchURL(query: query, images: modeControl.selectedSegment == 1)))
    }

    @objc private func changeSearchMode() {
        if !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performSearch(nil)
        } else if !lastQuery.isEmpty {
            searchField.stringValue = lastQuery
            performSearch(nil)
        }
    }

    @objc private func goBack() {
        setStatus("이전 검색 화면을 여는 중…")
        webView.goBack()
    }

    @objc private func reloadPage() {
        setStatus("검색 결과를 다시 불러오는 중…")
        webView.reload()
    }

    @objc private func returnToWriting() {
        window?.orderOut(nil)
        onReturn()
    }

    @objc private func showDrawer() { onShowDrawer?() }

    func windowWillClose(_ notification: Notification) { onReturn() }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        let mainFrame = navigationAction.targetFrame?.isMainFrame != false
        let allowed = !mainFrame
            ? ResearchNavigationPolicy.isAllowedSubframe(url)
            : ResearchNavigationPolicy.isAllowed(url)
        guard allowed, !navigationAction.shouldPerformDownload else {
            recordBlock(url, mainFrame: mainFrame, reason: "Navigation blocked by research policy")
            decisionHandler(.cancel)
            if mainFrame { notifyNavigationCompleted() }
            return
        }
        if mainFrame {
            lastNavigationError = nil
            setStatus("Google 검색을 불러오는 중…")
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let mainFrame = navigationResponse.isForMainFrame
        guard ResearchNavigationPolicy.isAllowedResponse(navigationResponse.response,
                                                          mainFrame: mainFrame,
                                                          canShowMIMEType: navigationResponse.canShowMIMEType) else {
            recordBlock(navigationResponse.response.url, mainFrame: mainFrame,
                        reason: "Document response blocked by research policy",
                        message: "검색 결과 외의 페이지와 파일 다운로드는 차단됩니다.")
            decisionHandler(.cancel)
            if mainFrame { notifyNavigationCompleted() }
            return
        }
        if mainFrame {
            if let response = navigationResponse.response as? HTTPURLResponse,
               response.statusCode >= 400 {
                lastNavigationError = "HTTP \(response.statusCode)"
                setStatus("Google이 검색을 표시하지 못했습니다 (\(response.statusCode)). 잠시 후 다시 불러오세요.", warning: true)
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if !hasStatusWarning { setStatus("Google 검색을 불러오는 중…") }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !hasStatusWarning {
            setStatus("검색 결과와 이미지 미리보기만 허용됩니다. 외부 링크를 누르면 차단됩니다.")
        }
        if let url = webView.url, let query = ResearchNavigationPolicy.queryParameter("q", in: url) {
            lastQuery = query
            searchField.stringValue = query
            let imageMode = ResearchNavigationPolicy.queryParameter("udm", in: url) == "2"
                || ResearchNavigationPolicy.queryParameter("tbm", in: url) == "isch"
            modeControl.selectedSegment = imageMode ? 1 : 0
        }
        notifyNavigationCompleted()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showLoadFailure(error)
    }

    private func showLoadFailure(_ error: Error) {
        let nsError = error as NSError
        // A policy block, a replaced query or back navigation is not an outage.
        guard nsError.code != NSURLErrorCancelled,
              !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102) else { return }
        lastNavigationError = "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"
        progress.isHidden = true
        setStatus("검색을 불러오지 못했습니다. 인터넷 연결을 확인한 뒤 ↻ 버튼으로 다시 시도하세요.", warning: true)
        notifyNavigationCompleted()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        lastNavigationError = "Web content process terminated"
        setStatus("검색 화면이 중단되었습니다. ↻ 버튼으로 다시 불러오세요.", warning: true)
        notifyNavigationCompleted()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if ResearchNavigationPolicy.isAllowed(navigationAction.request.url), !navigationAction.shouldPerformDownload {
            webView.load(navigationAction.request)
        } else {
            recordBlock(navigationAction.request.url, mainFrame: true, reason: "New window blocked by research policy")
            notifyNavigationCompleted()
        }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        setStatus("검색창에서는 파일을 업로드할 수 없습니다.", warning: true)
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(false)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        completionHandler(nil)
    }
}
