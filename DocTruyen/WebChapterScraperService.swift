import Foundation
import SwiftUI
import UIKit
import WebKit

struct ScrapedChapterResult: Equatable {
    let url: String
    let title: String
    let content: String
    let nextChapterUrl: String?
    let hasSpaNextButton: Bool
    let detectedChapterNumber: Int?

    var wordCount: Int {
        content.split { $0.isWhitespace || $0.isNewline }.count
    }

    var characterCount: Int {
        content.count
    }
}

struct SiteNextButtonRule: Codable, Equatable, Identifiable {
    var id: String { host }
    let host: String
    let cssSelector: String
    let matchText: String?
    let reason: String
    let savedAt: TimeInterval
}

final class SiteNextButtonMemory {
    static let shared = SiteNextButtonMemory()
    private let storageKey = "DOC_TRUYEN_SITE_NEXT_BUTTON_RULES_V1"

    private init() {}

    static func normalizedHost(from urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = (trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://"))
            ? trimmed
            : "https://\(trimmed)"
        guard let url = URL(string: withScheme), var host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host
    }

    private func loadAllDict() -> [String: SiteNextButtonRule] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let dict = try? JSONDecoder().decode([String: SiteNextButtonRule].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveAllDict(_ dict: [String: SiteNextButtonRule]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func rule(for urlString: String) -> SiteNextButtonRule? {
        guard let host = Self.normalizedHost(from: urlString) else { return nil }
        return loadAllDict()[host]
    }

    func rule(forHost host: String) -> SiteNextButtonRule? {
        let clean = host.lowercased().replacingOccurrences(of: "www.", with: "")
        return loadAllDict()[clean]
    }

    func saveRule(_ rule: SiteNextButtonRule) {
        var dict = loadAllDict()
        dict[rule.host] = rule
        saveAllDict(dict)
    }

    func deleteRule(forHost host: String) {
        var dict = loadAllDict()
        dict.removeValue(forKey: host)
        saveAllDict(dict)
    }

    func allRules() -> [SiteNextButtonRule] {
        loadAllDict().values.sorted { $0.savedAt > $1.savedAt }
    }
}

enum WebChapterScraperError: LocalizedError {
    case invalidURL
    case loadFailed(String)
    case emptyContent
    case noNextChapter
    case aiKeyMissing
    case timeout
    case loopDetected(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Đường link không hợp lệ. Hãy nhập đầy đủ link bắt đầu bằng http:// hoặc https://"
        case .loadFailed(let detail):
            return "Không mở được trang web: \(detail)"
        case .emptyContent:
            return "Không tìm thấy nội dung chương trên trang này. Nếu trang có xác minh Cloudflare hoặc cần đăng nhập, hãy bật \"Mở web\" bên dưới rồi bấm \"Lấy nội dung trang đang mở\"."
        case .noNextChapter:
            return "Không tìm thấy nút mũi tên hoặc link Chương sau trên trang hiện tại."
        case .aiKeyMissing:
            return "Chưa nhập Gemini API Key trong Cài đặt nên AI chưa thể quét tìm nút Chương sau."
        case .timeout:
            return "Tải trang quá lâu (hết thời gian chờ). Bạn có thể bật \"Mở web\" để kiểm tra trực tiếp."
        case .loopDetected(let detail):
            return detail
        }
    }
}

enum ChapterFilenameBuilder {
    static func extractChapterNumber(from title: String, url: String) -> Int? {
        let patterns = [
            #"(?i)(?:chương|chuong|chapter|chap|hồi|hoi)\s*0*(\d+)"#,
            #"第\s*0*(\d+)\s*[章回节]"#,
            #"(?i)(?:chuong|chapter|chap|c)[-_/#]?0*(\d+)(?:\D|$)"#
        ]

        for source in [title, url] {
            for pattern in patterns {
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                   match.numberOfRanges > 1,
                   let range = Range(match.range(at: 1), in: source),
                   let num = Int(source[range]),
                   num > 0 {
                    return num
                }
            }
        }
        return nil
    }

    static func stripChapterPrefix(from rawTitle: String) -> String {
        var result = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixPattern = #"^(?i)(?:chương|chuong|chapter|chap|hồi|hoi)\s*\d+\s*[:\-–—.]?\s*"#
        if let range = result.range(of: prefixPattern, options: .regularExpression) {
            result.removeSubrange(range)
        } else if let range = result.range(of: #"^第\s*\d+\s*[章回节]\s*[:\-–—.]?\s*"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitizeFilenameComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > 120 {
            return String(cleaned.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    static func buildFileName(
        rawTitle: String,
        chapterNumber: Int?,
        useNumberPrefix: Bool
    ) -> String {
        let trimmedTitle = sanitizeFilenameComponent(rawTitle)

        if useNumberPrefix, let num = chapterNumber, num > 0 {
            let padded = String(format: "%04d", num)
            let stripped = sanitizeFilenameComponent(stripChapterPrefix(from: rawTitle))
            if stripped.isEmpty {
                return "\(padded) - Chuong \(num).txt"
            }
            return "\(padded) - \(stripped).txt"
        }

        if !trimmedTitle.isEmpty {
            return trimmedTitle.lowercased().hasSuffix(".txt") ? trimmedTitle : "\(trimmedTitle).txt"
        }

        if let num = chapterNumber, num > 0 {
            return String(format: "%04d - Chuong %d.txt", num, num)
        }

        let stamp = Int(Date().timeIntervalSince1970)
        return "Chuong_\(stamp).txt"
    }

    static func buildFinalTxtContent(title: String, body: String) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return cleanBody }

        let firstLine = cleanBody.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if firstLine.lowercased() == cleanTitle.lowercased() ||
            firstLine.lowercased().contains(cleanTitle.lowercased()) {
            return cleanBody
        }
        return "\(cleanTitle)\n\n\(cleanBody)"
    }
}

@MainActor
final class WebChapterScraperService: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView

    @Published var currentLoadedURLString: String = ""
    @Published var isPageLoading: Bool = false

    private var navigationContinuation: CheckedContinuation<Void, Error>?
    private var navigationTimeoutTask: Task<Void, Never>?

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .default()

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        self.webView = wv
        super.init()
        self.webView.navigationDelegate = self
    }

    func normalizeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "https://\(trimmed)"
        }
        if let direct = URL(string: withScheme), direct.host != nil {
            return direct
        }
        if let encoded = withScheme.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let url = URL(string: encoded),
           url.host != nil {
            return url
        }
        return nil
    }

    func loadURLOnly(_ rawUrl: String) async throws {
        guard let url = normalizeURL(rawUrl) else {
            throw WebChapterScraperError.invalidURL
        }
        try await navigate(to: url, timeoutSeconds: 22)
    }

    func loadAndExtract(urlString: String, timeoutSeconds: Double = 22) async throws -> ScrapedChapterResult {
        guard let targetURL = normalizeURL(urlString) else {
            throw WebChapterScraperError.invalidURL
        }

        let previousText = (try? await quickBodyFingerprint()) ?? ""
        try await navigate(to: targetURL, timeoutSeconds: timeoutSeconds)

        var bestResult: ScrapedChapterResult?
        for attempt in 0..<10 {
            if Task.isCancelled { throw CancellationError() }
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            if let extracted = try? await runExtractionScript() {
                bestResult = extracted
                let currentFingerprint = String(extracted.content.prefix(120))
                let changedFromPrev = previousText.isEmpty || currentFingerprint != previousText
                if extracted.content.count >= 200 && changedFromPrev {
                    return extracted
                }
            }
        }

        if let bestResult, !bestResult.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return bestResult
        }

        throw WebChapterScraperError.emptyContent
    }


    func loadAndExtractStoryIntroRawText(urlString: String, timeoutSeconds: Double = 22) async throws -> String {
        guard let targetURL = normalizeURL(urlString) else {
            throw WebChapterScraperError.invalidURL
        }

        try await navigate(to: targetURL, timeoutSeconds: timeoutSeconds)
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        let js = #"""
        (function() {
            var clone = document.body ? document.body.cloneNode(true) : null;
            if (!clone) return '';
            var removeSel = [
                'script', 'style', 'noscript', 'iframe', 'svg', 'canvas', 'footer', 'nav',
                '.comment', '.comments', '#comments', '.ads', '.ad', '.adsbygoogle'
            ];
            for (var i = 0; i < removeSel.length; i++) {
                var nodes = clone.querySelectorAll(removeSel[i]);
                for (var j = 0; j < nodes.length; j++) {
                    nodes[j].remove();
                }
            }
            var title = document.title || '';
            var metaDesc = '';
            var metaEl = document.querySelector('meta[name="description"], meta[property="og:description"]');
            if (metaEl) metaDesc = metaEl.getAttribute('content') || '';
            var text = (clone.innerText || clone.textContent || '')
                .replace(/\u00a0/g, ' ')
                .replace(/[ \t]+/g, ' ')
                .replace(/\n{3,}/g, '\n\n')
                .trim();
            return 'PAGE_TITLE: ' + title + '\nMETA_DESC: ' + metaDesc + '\n\n' + text.slice(0, 7500);
        })();
        """#

        let raw = try await webView.evaluateJavaScript(js)
        let text = ((raw as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            throw WebChapterScraperError.emptyContent
        }
        return text
    }

    func extractFromCurrentLoadedPage() async throws -> ScrapedChapterResult {
        let extracted = try await runExtractionScript()
        if extracted.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw WebChapterScraperError.emptyContent
        }
        return extracted
    }

    // MARK: - AI Quét & Ghi nhớ nút Chương sau cho website hiện tại
    func scanAndLearnNextButtonWithAI(
        apiKey: String,
        preferredModel: GeminiModelChoice
    ) async throws -> (rule: SiteNextButtonRule, candidateIndex: Int) {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw WebChapterScraperError.aiKeyMissing
        }

        let currentUrl = webView.url?.absoluteString ?? currentLoadedURLString
        guard let host = SiteNextButtonMemory.normalizedHost(from: currentUrl) else {
            throw WebChapterScraperError.invalidURL
        }

        let candidatesPayload = try await collectClickableCandidatesJSON()
        guard !candidatesPayload.json.isEmpty else {
            throw WebChapterScraperError.noNextChapter
        }

        guard let aiResult = try await GeminiService.shared.detectNextChapterButton(
            pageUrl: currentUrl,
            candidatesJSON: candidatesPayload.json,
            apiKey: cleanKey,
            preferredModel: preferredModel
        ) else {
            throw WebChapterScraperError.noNextChapter
        }

        // Lấy selector ổn định từ AI hoặc từ ứng viên tương ứng
        let fallbackCand = candidatesPayload.byIndex[aiResult.candidateIndex]
        let finalSelector = !aiResult.cssSelector.isEmpty
            ? aiResult.cssSelector
            : (fallbackCand?.cssSelector ?? "")
        let matchText = fallbackCand?.matchText

        guard !finalSelector.isEmpty || aiResult.candidateIndex >= 0 else {
            throw WebChapterScraperError.noNextChapter
        }

        let rule = SiteNextButtonRule(
            host: host,
            cssSelector: finalSelector,
            matchText: matchText,
            reason: aiResult.reason,
            savedAt: Date().timeIntervalSince1970
        )
        if !finalSelector.isEmpty {
            SiteNextButtonMemory.shared.saveRule(rule)
        }
        return (rule, aiResult.candidateIndex)
    }

    // MARK: - Chuyển sang Chương sau thông minh (Ưu tiên: Bộ nhớ theo web -> AI quét lần đầu -> Heuristic dự phòng)
    func navigateToNextChapterAndExtract(
        from previousResult: ScrapedChapterResult,
        geminiApiKey: String = "",
        preferredModel: GeminiModelChoice = .flash35Lite,
        onStatusUpdate: ((String) -> Void)? = nil
    ) async throws -> ScrapedChapterResult {
        let currentUrl = webView.url?.absoluteString ?? previousResult.url
        let host = SiteNextButtonMemory.normalizedHost(from: currentUrl)

        // Bước 1: Thử dùng nút Chương sau đã ghi nhớ cho website này
        if let host, let savedRule = SiteNextButtonMemory.shared.rule(forHost: host) {
            onStatusUpdate?("🧠 Dùng nút Chương sau đã nhớ cho \(host)...")
            if let nextRes = try? await activateElementAndExtract(
                cssSelector: savedRule.cssSelector,
                matchText: savedRule.matchText,
                candidateIndex: nil,
                previousResult: previousResult
            ) {
                return nextRes
            }
        }

        // Bước 2: Lần đầu gặp website này (hoặc nút nhớ cũ đã đổi) -> Gọi AI quét tìm nút mũi tên / Chương sau và ghi nhớ
        let cleanKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty {
            let siteLabel = host ?? "trang web này"
            onStatusUpdate?("🤖 Lần đầu tải từ \(siteLabel) — AI đang quét tìm nút mũi tên / Chương sau...")
            if let learned = try? await scanAndLearnNextButtonWithAI(apiKey: cleanKey, preferredModel: preferredModel) {
                onStatusUpdate?("🧠 Đã ghi nhớ nút Chương sau cho \(learned.rule.host) (\(learned.rule.reason))")
                if let nextRes = try? await activateElementAndExtract(
                    cssSelector: learned.rule.cssSelector,
                    matchText: learned.rule.matchText,
                    candidateIndex: learned.candidateIndex >= 0 ? learned.candidateIndex : nil,
                    previousResult: previousResult
                ) {
                    return nextRes
                }
            }
        }

        // Bước 3: Fallback bằng heuristic có sẵn nếu không có API Key hoặc AI không bắt được
        if let nextUrl = previousResult.nextChapterUrl,
           !nextUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           Self.comparableURLKey(nextUrl) != Self.comparableURLKey(currentUrl) {
            if let backwardReason = Self.backwardChapterReason(fromURL: currentUrl, toURL: nextUrl) {
                throw WebChapterScraperError.loopDetected(backwardReason)
            }
            return try await loadAndExtract(urlString: nextUrl)
        }

        if previousResult.hasSpaNextButton {
            let oldFingerprint = String(previousResult.content.prefix(120))
            let oldURL = webView.url?.absoluteString ?? previousResult.url
            let clicked = try await triggerSpaNextButtonClick()
            if clicked {
                if let extracted = try await waitForChapterChangeAndExtract(oldFingerprint: oldFingerprint, oldURL: oldURL) {
                    if let backwardReason = Self.backwardChapterReason(fromURL: oldURL, toURL: extracted.url) {
                        throw WebChapterScraperError.loopDetected(backwardReason)
                    }
                    return extracted
                }
            }
        }

        throw WebChapterScraperError.noNextChapter
    }

    static func comparableURLKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let hashIdx = s.firstIndex(of: "#") {
            s = String(s[..<hashIdx])
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    static func backwardChapterReason(fromURL: String, toURL: String) -> String? {
        guard let prevNum = ChapterFilenameBuilder.extractChapterNumber(from: "", url: fromURL),
              let nextNum = ChapterFilenameBuilder.extractChapterNumber(from: "", url: toURL),
              nextNum <= prevNum else {
            return nil
        }
        return "Trang web chuyển về chương \(nextNum) (không lớn hơn chương hiện tại \(prevNum)). Có thể đã đến chương cuối hoặc web gắn nhầm link."
    }

    private func activateElementAndExtract(
        cssSelector: String,
        matchText: String?,
        candidateIndex: Int?,
        previousResult: ScrapedChapterResult
    ) async throws -> ScrapedChapterResult {
        let oldFingerprint = String(previousResult.content.prefix(120))
        let oldURL = webView.url?.absoluteString ?? previousResult.url

        let actionResult = try await inspectAndClickElement(
            cssSelector: cssSelector,
            matchText: matchText,
            candidateIndex: candidateIndex
        )

        if let directHref = actionResult.href,
           !directHref.isEmpty,
           Self.comparableURLKey(directHref) != Self.comparableURLKey(oldURL) {
            if let backwardReason = Self.backwardChapterReason(fromURL: oldURL, toURL: directHref) {
                throw WebChapterScraperError.loopDetected(backwardReason)
            }
            return try await loadAndExtract(urlString: directHref)
        }

        if actionResult.clicked {
            if let extracted = try await waitForChapterChangeAndExtract(oldFingerprint: oldFingerprint, oldURL: oldURL) {
                if let backwardReason = Self.backwardChapterReason(fromURL: oldURL, toURL: extracted.url) {
                    throw WebChapterScraperError.loopDetected(backwardReason)
                }
                return extracted
            }
        }

        throw WebChapterScraperError.noNextChapter
    }

    private func waitForChapterChangeAndExtract(oldFingerprint: String, oldURL: String) async throws -> ScrapedChapterResult? {
        for _ in 0..<22 {
            if Task.isCancelled { throw CancellationError() }
            try? await Task.sleep(nanoseconds: 450_000_000)
            if let extracted = try? await runExtractionScript(),
               extracted.content.count >= 120 {
                let newFingerprint = String(extracted.content.prefix(120))
                let newURL = webView.url?.absoluteString ?? extracted.url
                if newFingerprint != oldFingerprint || newURL != oldURL {
                    return extracted
                }
            }
        }
        return nil
    }

    private struct CandidateMeta {
        let cssSelector: String
        let matchText: String?
    }

    private func collectClickableCandidatesJSON() async throws -> (json: String, byIndex: [Int: CandidateMeta]) {
        let raw = try await webView.evaluateJavaScript(Self.collectClickableCandidatesJS)
        guard let jsonString = raw as? String,
              let data = jsonString.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return ("", [:])
        }

        var map: [Int: CandidateMeta] = [:]
        for item in arr {
            if let idx = item["index"] as? Int {
                let sel = (item["cssSelector"] as? String) ?? ""
                let txt = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let aria = ((item["aria"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let hint = !txt.isEmpty ? txt : (!aria.isEmpty ? aria : nil)
                map[idx] = CandidateMeta(cssSelector: sel, matchText: hint)
            }
        }
        return (jsonString, map)
    }

    private func inspectAndClickElement(
        cssSelector: String,
        matchText: String?,
        candidateIndex: Int?
    ) async throws -> (href: String?, clicked: Bool) {
        let escapedSel = jsEscape(cssSelector)
        let escapedMatch = jsEscape(matchText ?? "")
        let candIdxNum = candidateIndex ?? -1

        let js = """
        (function() {
            function norm(s) { return (s || '').replace(/\\s+/g, ' ').trim().toLowerCase(); }
            function isVisible(el) {
                if (!el || el.nodeType !== 1) return false;
                var st = window.getComputedStyle(el);
                if (!st) return true;
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) return false;
                var rect = el.getBoundingClientRect();
                return rect.width > 0 && rect.height > 0;
            }

            var target = null;
            var candIdx = \(candIdxNum);
            if (candIdx >= 0) {
                target = document.querySelector('[data-dt-cand-idx="' + candIdx + '"]');
            }

            var selector = '\(escapedSel)';
            var matchText = norm('\(escapedMatch)');

            function isDisabledLike(el) {
                if (!el) return true;
                if (el.disabled) return true;
                if (el.getAttribute('aria-disabled') === 'true') return true;
                var cls = norm(typeof el.className === 'string' ? el.className : '');
                if (/(^|\\s)(disabled|pointer-events-none|cursor-not-allowed)(\\s|$)/.test(cls)) return true;
                return false;
            }
            function isLikelyPrevElement(el) {
                if (!el) return false;
                var rel = norm(el.getAttribute('rel') || '');
                if (rel === 'prev' || rel === 'previous') return true;
                var txt = norm((el.innerText || el.textContent || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || ''));
                var hasNextTxt = /(chương sau|chuong sau|chương tiếp|chuong tiep|tiếp theo|tiep theo|next|下一章|→|»|›)/.test(txt);
                var hasPrevTxt = /(chương trước|chuong truoc|trước|truoc|prev|previous|back|上一章|←|«|‹)/.test(txt);
                if (hasPrevTxt && !hasNextTxt) return true;
                var attr = norm((el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : ''));
                var icons = el.querySelectorAll('i, svg, span');
                for (var ic = 0; ic < icons.length; ic++) {
                    var icCls = typeof icons[ic].className === 'string' ? icons[ic].className : (icons[ic].getAttribute('class') || '');
                    attr += ' ' + norm(icCls);
                }
                var hasNextAttr = /(next|right|forward)/.test(attr);
                var hasPrevAttr = /(prev|previous|left|back)/.test(attr);
                if (hasPrevAttr && !hasNextAttr) return true;
                return false;
            }

            if (!target && selector) {
                try {
                    var matches = Array.prototype.slice.call(document.querySelectorAll(selector));
                    var visibleMatches = matches.filter(function(m) { return isVisible(m) && !isDisabledLike(m); });
                    var rawPool = visibleMatches.length > 0 ? visibleMatches : matches.filter(function(m) { return !isDisabledLike(m); });
                    var pool = rawPool.filter(function(m) { return !isLikelyPrevElement(m); });
                    if (pool.length === 1) {
                        var onlyTxt = norm((pool[0].innerText || pool[0].textContent || '') + ' ' + (pool[0].getAttribute('aria-label') || '') + ' ' + (pool[0].getAttribute('title') || ''));
                        if (!matchText || matchText.length < 2 || onlyTxt.indexOf(matchText) !== -1 || onlyTxt.length === 0) {
                            target = pool[0];
                        }
                    } else if (pool.length > 1) {
                        if (matchText) {
                            for (var i = 0; i < pool.length; i++) {
                                var t = norm((pool[i].innerText || pool[i].textContent || '') + ' ' + (pool[i].getAttribute('aria-label') || '') + ' ' + (pool[i].getAttribute('title') || ''));
                                if (t.indexOf(matchText) !== -1) {
                                    target = pool[i];
                                    break;
                                }
                            }
                        }
                        if (!target) {
                            target = pool[pool.length - 1];
                        }
                    }
                } catch (e) {}
            }

            if (!target) {
                return JSON.stringify({ href: '', clicked: false });
            }

            var anchor = target.tagName === 'A' ? target : (target.closest ? target.closest('a') : null);
            if (anchor) {
                var rawHref = (anchor.getAttribute('href') || '').trim();
                if (rawHref && rawHref !== '#' && rawHref.toLowerCase().indexOf('javascript:') !== 0) {
                    return JSON.stringify({ href: anchor.href || rawHref, clicked: false });
                }
            }

            try {
                target.scrollIntoView({ behavior: 'instant', block: 'center' });
            } catch (e) {}
            target.click();
            return JSON.stringify({ href: '', clicked: true });
        })();
        """

        let raw = try await webView.evaluateJavaScript(js)
        guard let jsonStr = raw as? String,
              let data = jsonStr.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, false)
        }
        let href = ((dict["href"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clicked = (dict["clicked"] as? Bool) ?? false
        return (href.isEmpty ? nil : href, clicked)
    }

    private func jsEscape(_ str: String) -> String {
        str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
    }

    // MARK: - Internal Navigation Helpers
    private func navigate(to url: URL, timeoutSeconds: Double) async throws {
        if let current = webView.url,
           current.scheme == url.scheme,
           current.host == url.host,
           current.path == url.path,
           let newFrag = url.fragment,
           !newFrag.isEmpty,
           current.fragment != newFrag {
            let escapedFrag = jsEscape(newFrag)
            _ = try? await webView.evaluateJavaScript("window.location.hash = '#\(escapedFrag)';")
            currentLoadedURLString = url.absoluteString
            try? await Task.sleep(nanoseconds: 700_000_000)
            return
        }

        cancelPendingNavigation()
        isPageLoading = true
        currentLoadedURLString = url.absoluteString

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navigationContinuation = continuation

            self.navigationTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard let self, let cont = self.navigationContinuation else { return }
                self.navigationContinuation = nil
                self.isPageLoading = false
                if self.webView.url != nil {
                    cont.resume(returning: ())
                } else {
                    cont.resume(throwing: WebChapterScraperError.timeout)
                }
            }

            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.setValue("vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
            self.webView.load(request)
        }
    }

    private func cancelPendingNavigation() {
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if let cont = navigationContinuation {
            navigationContinuation = nil
            cont.resume(throwing: CancellationError())
        }
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentLoadedURLString = webView.url?.absoluteString ?? currentLoadedURLString
        isPageLoading = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if let cont = navigationContinuation {
            navigationContinuation = nil
            cont.resume(returning: ())
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        isPageLoading = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if let cont = navigationContinuation {
            navigationContinuation = nil
            cont.resume(throwing: WebChapterScraperError.loadFailed(error.localizedDescription))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        isPageLoading = false
        navigationTimeoutTask?.cancel()
        navigationTimeoutTask = nil
        if let cont = navigationContinuation {
            navigationContinuation = nil
            cont.resume(throwing: WebChapterScraperError.loadFailed(error.localizedDescription))
        }
    }

    // MARK: - JavaScript DOM Extraction
    private func quickBodyFingerprint() async throws -> String {
        let js = "(function(){ return (document.body && document.body.innerText) ? document.body.innerText.trim().slice(0, 120) : ''; })();"
        let raw = try await webView.evaluateJavaScript(js)
        return (raw as? String) ?? ""
    }

    private func triggerSpaNextButtonClick() async throws -> Bool {
        let js = """
        (function() {
            function norm(s) { return (s || '').replace(/\\s+/g, ' ').trim().toLowerCase(); }
            var exactSelectors = [
                'a[rel="next"]', '#next_chap', '#next-chap', '.next-chap', '.btn-next',
                '#btn-next-chap', 'a.next', 'button.next', '[data-action="next"]'
            ];
            for (var i = 0; i < exactSelectors.length; i++) {
                var el = document.querySelector(exactSelectors[i]);
                if (el && !el.disabled && el.offsetParent !== null) {
                    el.click();
                    return true;
                }
            }
            var keywords = ['chương sau', 'chuong sau', 'chương tiếp', 'chuong tiep', 'tiếp theo', 'tiep theo', '下一章', 'next chapter'];
            var nodes = document.querySelectorAll('a, button');
            for (var j = 0; j < nodes.length; j++) {
                var n = nodes[j];
                if (n.disabled || n.offsetParent === null) continue;
                var txt = norm(n.innerText || n.textContent);
                if (!txt || txt.length > 35) continue;
                for (var k = 0; k < keywords.length; k++) {
                    if (txt.indexOf(keywords[k]) !== -1) {
                        n.click();
                        return true;
                    }
                }
            }
            return false;
        })();
        """
        let res = try await webView.evaluateJavaScript(js)
        return (res as? Bool) ?? false
    }

    private func runExtractionScript() async throws -> ScrapedChapterResult {
        let raw = try await webView.evaluateJavaScript(Self.chapterExtractorJavaScript)
        guard let jsonString = raw as? String,
              let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WebChapterScraperError.emptyContent
        }

        let pageUrl = (dict["url"] as? String) ?? webView.url?.absoluteString ?? currentLoadedURLString
        let rawTitle = ((dict["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawContent = ((dict["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let nextUrlRaw = ((dict["nextUrl"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSpaNext = (dict["hasSpaNext"] as? Bool) ?? false

        let cleanedContent = cleanExtractedText(rawContent)
        let detectedNum = ChapterFilenameBuilder.extractChapterNumber(from: rawTitle, url: pageUrl)

        return ScrapedChapterResult(
            url: pageUrl,
            title: rawTitle.isEmpty ? "Chương truyện" : rawTitle,
            content: cleanedContent,
            nextChapterUrl: nextUrlRaw.isEmpty ? nil : nextUrlRaw,
            hasSpaNextButton: hasSpaNext,
            detectedChapterNumber: detectedNum
        )
    }

    private func cleanExtractedText(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        var paragraphs: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            paragraphs.append(trimmed)
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private static let collectClickableCandidatesJS: String = """
    (function() {
        function cleanStr(s) {
            return (s || '').replace(/\\u00a0/g, ' ').replace(/\\s+/g, ' ').trim();
        }
        function isVisible(el) {
            if (!el || el.nodeType !== 1) return false;
            var st = window.getComputedStyle(el);
            if (!st) return true;
            if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) return false;
            var rect = el.getBoundingClientRect();
            return rect.width > 2 && rect.height > 2;
        }
        function buildStableSelector(el) {
            var tag = el.tagName.toLowerCase();
            if (el.id && /^[a-zA-Z][\\w\\-:]*$/.test(el.id) && !/\\d{4,}/.test(el.id)) {
                return '#' + el.id;
            }
            var rel = el.getAttribute('rel');
            if (rel && rel.toLowerCase() === 'next') {
                return tag + '[rel="next"]';
            }
            var aria = cleanStr(el.getAttribute('aria-label') || '');
            if (aria && aria.length <= 40) {
                return tag + '[aria-label="' + aria.replace(/"/g, '\\\\"') + '"]';
            }
            var title = cleanStr(el.getAttribute('title') || '');
            if (title && title.length <= 40 && !/\\d{2,}/.test(title)) {
                return tag + '[title="' + title.replace(/"/g, '\\\\"') + '"]';
            }
            var clsList = (typeof el.className === 'string' ? el.className : '')
                .split(/\\s+/)
                .filter(function(c) {
                    return c.length >= 2 && c.length <= 40 && /^[a-zA-Z_-][\\w-]*$/.test(c) && !/^(active|disabled|hidden|show|open)$/.test(c);
                });
            if (clsList.length > 0) {
                var sel = tag + '.' + clsList.slice(0, 3).join('.');
                try {
                    if (document.querySelectorAll(sel).length <= 4) return sel;
                } catch (e) {}
            }
            var parent = el.parentElement;
            if (parent) {
                var pTag = parent.tagName.toLowerCase();
                var pSel = parent.id && /^[a-zA-Z][\\w\\-:]*$/.test(parent.id)
                    ? '#' + parent.id
                    : (typeof parent.className === 'string' && parent.className.trim()
                        ? pTag + '.' + parent.className.trim().split(/\\s+/).slice(0, 2).join('.')
                        : pTag);
                var siblings = Array.prototype.slice.call(parent.children).filter(function(ch) { return ch.tagName === el.tagName; });
                var nth = siblings.indexOf(el) + 1;
                if (nth > 0) {
                    return pSel + ' > ' + tag + ':nth-of-type(' + nth + ')';
                }
            }
            return tag;
        }

        // Xóa đánh dấu cũ nếu có
        var oldTagged = document.querySelectorAll('[data-dt-cand-idx]');
        for (var o = 0; o < oldTagged.length; o++) {
            oldTagged[o].removeAttribute('data-dt-cand-idx');
        }

        var nodes = document.querySelectorAll('a, button, [role="button"], [onclick], .btn, [class*="next"], [id*="next"], [class*="arrow"], [class*="chevron"]');
        var scored = [];
        var seen = [];

        for (var i = 0; i < nodes.length; i++) {
            var el = nodes[i];
            if (!isVisible(el) || el.disabled) continue;
            if (seen.indexOf(el) !== -1) continue;
            seen.push(el);

            var text = cleanStr(el.innerText || el.textContent || '').slice(0, 60);
            var aria = cleanStr((el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '') + ' ' + (el.getAttribute('rel') || '')).slice(0, 60);
            var idStr = (el.id || '').slice(0, 50);
            var clsStr = (typeof el.className === 'string' ? el.className : '').slice(0, 80);
            var hrefStr = (el.getAttribute('href') || '').slice(0, 100);

            var iconHints = [];
            var icons = el.querySelectorAll('i, svg, span[class*="icon"], span[class*="fa"], span[class*="arrow"], span[class*="chevron"]');
            for (var ic = 0; ic < icons.length; ic++) {
                var icCls = (typeof icons[ic].className === 'string') ? icons[ic].className : (icons[ic].getAttribute('class') || '');
                if (icCls) iconHints.push(cleanStr(icCls).slice(0, 50));
                if (icons[ic].tagName.toLowerCase() === 'svg') iconHints.push('svg');
            }
            var iconStr = iconHints.join(' ').slice(0, 80);

            // Tính điểm ưu tiên để lọc tối đa 45 ứng viên liên quan nhất gửi cho AI
            var combo = (text + ' ' + aria + ' ' + idStr + ' ' + clsStr + ' ' + iconStr + ' ' + hrefStr).toLowerCase();
            var score = 0;
            if (/next|sau|tiếp|tiep|下一章|right|forward|arrow|chevron|angle-right|caret-right|→|»|›|>|▶|➔|➜/.test(combo)) score += 10;
            if (/prev|trước|truoc|left|back|上一章|←|«|‹|</.test(combo)) score += 3;
            if (/chuong|chapter|chap|c\\d+/.test(hrefStr.toLowerCase())) score += 4;
            if (el.tagName === 'BUTTON' || el.getAttribute('role') === 'button') score += 2;
            if (text.length > 0 && text.length <= 28) score += 2;
            if (text.length === 0 && iconStr.length > 0) score += 4;
            if (text.length > 55) score -= 5;

            if (score <= 0) continue;

            scored.push({
                el: el,
                score: score,
                tag: el.tagName.toLowerCase(),
                text: text,
                aria: aria,
                id: idStr,
                cls: clsStr,
                href: hrefStr,
                icon: iconStr,
                cssSelector: buildStableSelector(el)
            });
        }

        scored.sort(function(a, b) { return b.score - a.score; });
        var top = scored.slice(0, 45);
        var output = [];

        for (var idx = 0; idx < top.length; idx++) {
            var item = top[idx];
            item.el.setAttribute('data-dt-cand-idx', String(idx));
            output.push({
                index: idx,
                tag: item.tag,
                text: item.text,
                aria: item.aria,
                id: item.id,
                cls: item.cls,
                href: item.href,
                icon: item.icon,
                cssSelector: item.cssSelector
            });
        }

        return JSON.stringify(output);
    })();
    """

    private static let chapterExtractorJavaScript: String = """
    (function() {
        function cleanStr(s) {
            return (s || '').replace(/\\u00a0/g, ' ').replace(/[ \\t]+/g, ' ').trim();
        }

        function isVisible(el) {
            if (!el || el.nodeType !== 1) return false;
            var style = window.getComputedStyle(el);
            if (!style) return true;
            if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) return false;
            if (parseFloat(style.fontSize) === 0) return false;
            return true;
        }

        function removeNoiseFromClone(root) {
            var junkSelectors = [
                'script', 'style', 'noscript', 'iframe', 'svg', 'canvas', 'form', 'input', 'button', 'select',
                'nav', 'header', 'footer', 'aside',
                '.ads', '.ad', '.advertisement', '.adsbygoogle', '.banner', '.popup', '.modal',
                '.comment', '.comments', '#comments', '.fb-comments',
                '.chapter-nav', '.chap-nav', '.navigation', '.pagination', '.breadcrumb',
                '.share', '.social', '.related', '.recommend', '.notice', '.alert'
            ];
            for (var i = 0; i < junkSelectors.length; i++) {
                var nodes = root.querySelectorAll(junkSelectors[i]);
                for (var j = 0; j < nodes.length; j++) {
                    nodes[j].remove();
                }
            }
        }

        function extractStructuredText(container) {
            if (!container) return '';
            var clone = container.cloneNode(true);
            removeNoiseFromClone(clone);

            var brs = clone.querySelectorAll('br');
            for (var i = 0; i < brs.length; i++) {
                brs[i].replaceWith(document.createTextNode('\\n'));
            }
            var blocks = clone.querySelectorAll('p, div, li, h1, h2, h3, h4, blockquote');
            for (var j = 0; j < blocks.length; j++) {
                var b = blocks[j];
                if (b.firstChild) {
                    b.insertBefore(document.createTextNode('\\n'), b.firstChild);
                }
                b.appendChild(document.createTextNode('\\n'));
            }

            var raw = clone.textContent || '';
            var lines = raw.split(/\\r?\\n/);
            var out = [];
            for (var k = 0; k < lines.length; k++) {
                var line = cleanStr(lines[k]);
                if (line.length > 0) {
                    out.push(line);
                }
            }
            return out.join('\\n\\n');
        }

        var contentSelectors = [
            '#chapter-c', '.chapter-c', '#chapter-content', '.chapter-content',
            '#js-truyenkk-read-content', '.nh-read__content', '#article',
            '.read-content', '.box-chap', '.content-text', '#content',
            '.chapter-body', '#chapter-body', '.txt', '.truyen-content',
            '.story-content', '.reading-content', '.entry-content',
            'article', 'main'
        ];

        var bestContainer = null;
        var bestText = '';

        for (var s = 0; s < contentSelectors.length; s++) {
            var els = document.querySelectorAll(contentSelectors[s]);
            for (var e = 0; e < els.length; e++) {
                var el = els[e];
                if (!isVisible(el)) continue;
                var txt = extractStructuredText(el);
                if (txt.length > bestText.length && txt.length >= 180) {
                    bestText = txt;
                    bestContainer = el;
                }
            }
            if (bestText.length >= 600) break;
        }

        if (bestText.length < 300) {
            var candidates = document.querySelectorAll('div, section, article, main');
            var bestScore = 0;
            for (var c = 0; c < candidates.length; c++) {
                var cand = candidates[c];
                if (!isVisible(cand)) continue;
                var tagCount = cand.querySelectorAll('div, section').length;
                if (tagCount > 120) continue;

                var text = extractStructuredText(cand);
                if (text.length < 150) continue;

                var links = cand.querySelectorAll('a');
                var linkLen = 0;
                for (var l = 0; l < links.length; l++) {
                    linkLen += (links[l].textContent || '').trim().length;
                }
                var linkDensity = linkLen / Math.max(text.length, 1);
                if (linkDensity > 0.35) continue;

                var pCount = cand.querySelectorAll('p, br').length;
                var score = text.length * (1 - linkDensity) + (pCount * 25);
                if (score > bestScore) {
                    bestScore = score;
                    bestContainer = cand;
                    bestText = text;
                }
            }
        }

        var titleSelectors = [
            'h1.chapter-title', 'h2.chapter-title', '.chapter-title', '#chapter-title',
            '.nh-read__title', '.truyen-title', '.chap-title', 'h1', 'h2'
        ];
        var foundTitle = '';
        for (var t = 0; t < titleSelectors.length; t++) {
            var tEl = document.querySelector(titleSelectors[t]);
            if (tEl && isVisible(tEl)) {
                var tTxt = cleanStr(tEl.innerText || tEl.textContent);
                if (tTxt.length >= 2 && tTxt.length <= 160) {
                    foundTitle = tTxt;
                    break;
                }
            }
        }

        if ((!foundTitle || foundTitle.length < 3) && bestContainer) {
            var bolds = bestContainer.querySelectorAll('b, strong, h1, h2, h3');
            for (var b = 0; b < bolds.length; b++) {
                var bTxt = cleanStr(bolds[b].innerText || bolds[b].textContent);
                if (bTxt.length >= 3 && bTxt.length <= 140) {
                    foundTitle = bTxt;
                    break;
                }
            }
        }

        if (!foundTitle) {
            foundTitle = cleanStr(document.title || '');
        }

        var nextUrl = '';
        var hasSpaNext = false;

        var nextSelectors = [
            'a[rel="next"]', '#next_chap', '#next-chap', '.next-chap',
            '#btn-next-chap', 'a.next', '.btn-next'
        ];
        for (var ns = 0; ns < nextSelectors.length; ns++) {
            var nEl = document.querySelector(nextSelectors[ns]);
            if (nEl && isVisible(nEl)) {
                var href = nEl.getAttribute('href') || '';
                if (href && href !== '#' && href.toLowerCase().indexOf('javascript:') !== 0) {
                    nextUrl = nEl.href || href;
                    break;
                } else {
                    hasSpaNext = true;
                }
            }
        }

        if (!nextUrl) {
            var keywords = ['chương sau', 'chuong sau', 'chương tiếp', 'chuong tiep', 'tiếp theo', 'tiep theo', '下一章', 'next chapter'];
            var allBtns = document.querySelectorAll('a, button');
            for (var a = 0; a < allBtns.length; a++) {
                var btn = allBtns[a];
                if (!isVisible(btn) || btn.disabled) continue;
                var bText = cleanStr(btn.innerText || btn.textContent).toLowerCase();
                if (!bText || bText.length > 35) continue;
                var matched = false;
                for (var kw = 0; kw < keywords.length; kw++) {
                    if (bText.indexOf(keywords[kw]) !== -1) {
                        matched = true;
                        break;
                    }
                }
                if (matched) {
                    var bHref = btn.getAttribute('href') || '';
                    if (btn.tagName === 'A' && bHref && bHref !== '#' && bHref.toLowerCase().indexOf('javascript:') !== 0) {
                        nextUrl = btn.href || bHref;
                        break;
                    } else {
                        hasSpaNext = true;
                    }
                }
            }
        }

        return JSON.stringify({
            url: window.location.href || '',
            title: foundTitle,
            content: bestText,
            nextUrl: nextUrl,
            hasSpaNext: hasSpaNext
        });
    })();
    """
}

struct ScraperWebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
