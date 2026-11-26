import Foundation

/// Policy regressions for redirect, subframe and download boundaries.
/// Returns failures, so the app's diagnostic runner can decide how to report.
enum ResearchPolicyTests {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ name: String) {
            if !condition { failures.append(name) }
        }
        let allowed = [
            "https://www.google.com/", "https://google.com/search?q=rain",
            "https://www.google.co.kr/search?q=한글&udm=2",
            "https://www.google.com/imghp", "https://www.google.com/imgres?imgurl=https%3A%2F%2Fexample.org%2Fa.jpg",
            "https://www.google.com:443/search?q=test", "https://www.google.com/sorry/index",
            "https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fsearch%3Fq%3Dtest",
            "https://consent.google.co.kr/save"
        ]
        for raw in allowed { check(ResearchNavigationPolicy.isAllowed(URL(string: raw)), "Allowed URL rejected: \(raw)") }
        let denied = [
            "http://www.google.com/search", "https://www.google.com:444/search",
            "https://user:pass@www.google.com/search", "https://www.google.com@evil.example/search",
            "https://www.google.com.evil.example/search", "https://evilgoogle.com/search",
            "https://www.google.com./search", "https://google.com/url?q=https://example.com",
            "https://www.google.com/aclk?adurl=https://example.com",
            "https://www.google.com/preferences", "https://www.google.com/maps",
            "https://www.google.com/amp/s/example.com", "https://www.google.com/search/../url?q=x",
            "https://www.google.com/search%2F..%2Furl?q=x", "https://accounts.google.com/",
            "https://translate.google.com/translate?u=https://example.com", "https://example.com/",
            "https://consent.google.com/arbitrary-page", "https://consent.google.com/m?continue=https%3A%2F%2Fexample.com",
            "https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Furl%3Fq%3Dhttps%3A%2F%2Fexample.com",
            "https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fsearch&continue=https%3A%2F%2Fevil.example",
            "https://consent.google.com/m?continue=", "https://www.recaptcha.net/recaptcha/api2/anchor",
            "file:///etc/passwd", "data:text/html,<h1>test</h1>", "javascript:alert(1)",
            "mailto:test@example.com", "tel:123", "x-apple.systempreferences:com.apple.preference.security", "about:blank"
        ]
        for raw in denied { check(!ResearchNavigationPolicy.isAllowed(URL(string: raw)), "Disallowed URL accepted: \(raw)") }
        check(!ResearchNavigationPolicy.isAllowed(nil), "nil URL accepted")
        check(ResearchNavigationPolicy.isAllowedSubframe(URL(string: "https://www.google.com/recaptcha/api2/anchor")), "Google challenge frame rejected")
        check(ResearchNavigationPolicy.isAllowedSubframe(URL(string: "https://www.recaptcha.net/recaptcha/api2/bframe")), "reCAPTCHA challenge frame rejected")
        for raw in ["https://evil.example/", "https://www.youtube.com/embed/123", "https://www.google.com/recaptcha/evil", "https://www.recaptcha.net/search"] {
            check(!ResearchNavigationPolicy.isAllowedSubframe(URL(string: raw)), "Disallowed subframe accepted: \(raw)")
        }
        let search = URL(string: "https://www.google.com/search?q=test")!
        func response(_ url: URL, mime: String, attachment: Bool = false) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": mime,
                "Content-Disposition": attachment ? "attachment; filename=download.html" : "inline"
            ])!
        }
        check(ResearchNavigationPolicy.isAllowedResponse(response(search, mime: "text/html; charset=UTF-8"), mainFrame: true, canShowMIMEType: true), "HTML result response rejected")
        for mime in ["application/pdf", "application/octet-stream", "image/png", "text/plain"] {
            check(!ResearchNavigationPolicy.isAllowedResponse(response(search, mime: mime), mainFrame: true, canShowMIMEType: true), "Non-HTML result response accepted: \(mime)")
        }
        check(!ResearchNavigationPolicy.isAllowedResponse(response(search, mime: "text/html", attachment: true), mainFrame: true, canShowMIMEType: true), "Attachment accepted")
        check(!ResearchNavigationPolicy.isAllowedResponse(response(search, mime: "text/html"), mainFrame: true, canShowMIMEType: false), "Unsupported document accepted")
        check(!ResearchNavigationPolicy.isAllowedResponse(response(URL(string: "https://example.com/redirected")!, mime: "text/html"), mainFrame: false, canShowMIMEType: true), "External subframe response accepted")
        check(!ResearchNavigationPolicy.isAllowedResponse(response(search, mime: "text/html", attachment: true), mainFrame: false, canShowMIMEType: true), "Subframe attachment accepted")
        let term = "C++ 한글 & a=b #reference"
        let generated = ResearchNavigationPolicy.searchURL(query: term, images: true)
        check(ResearchNavigationPolicy.queryParameter("q", in: generated) == term, "Search query did not round-trip")
        check(ResearchNavigationPolicy.queryParameter("udm", in: generated) == "2", "Image search parameter missing")
        check(ResearchNavigationPolicy.queryParameter("q", in: URL(string: "https://www.google.com/search?q=hello+world")!) == "hello world", "Form query space decoding failed")
        return failures
    }
}
