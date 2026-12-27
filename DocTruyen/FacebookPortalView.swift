import SwiftUI
import UIKit
import WebKit

@MainActor
final class FacebookPortalController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = FacebookPortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenFacebookPauseMedia")

    enum FBTab: String, CaseIterable {
        case home
        case reels
        case friends
        case marketplace
        case notifications
        case profile
    }

    @Published var activeTab: FBTab = .home
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var isDesktopWebMode: Bool = false
    @Published private(set) var webView: WKWebView?

    private var refreshControl: UIRefreshControl?
    private var progressObservation: NSKeyValueObservation?
    private var lastVisitedURL: URL?

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private override init() {
        super.init()
    }

    private func buildWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let startScript = WKUserScript(
            source: Self.earlyBlockJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let endScript = WKUserScript(
            source: Self.fbHelperJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(startScript)
        config.userContentController.addUserScript(endScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = false
        wv.customUserAgent = isDesktopWebMode ? Self.desktopUA : Self.mobileUA
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.scrollView.bounces = true
        wv.scrollView.decelerationRate = .normal
        wv.isOpaque = true
        wv.backgroundColor = activeTab == .reels ? UIColor.black : UIColor.white
        wv.scrollView.backgroundColor = activeTab == .reels ? UIColor.black : UIColor.white
        wv.navigationDelegate = self
        wv.uiDelegate = self

        let rc = UIRefreshControl()
        rc.tintColor = UIColor(red: 0.09, green: 0.47, blue: 0.95, alpha: 1.0)
        rc.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        wv.scrollView.refreshControl = rc
        self.refreshControl = rc

        progressObservation = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in
                self?.estimatedProgress = view.estimatedProgress
            }
        }

        return wv
    }

    func activateIfNeeded() {
        guard webView == nil else { return }
        let wv = buildWebView()
        self.webView = wv

        if let saved = lastVisitedURL {
            let needDesktop = isDesktopWebMode || isVideoOrReelURL(saved)
            loadURLString(saved.absoluteString, forceDesktopUA: needDesktop)
        } else {
            selectTab(activeTab)
        }
    }

    func freezeAndRelease() {
        guard let wv = webView else { return }
        if let url = wv.url,
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            lastVisitedURL = url
        }
        progressObservation?.invalidate()
        progressObservation = nil
        wv.pauseAllMediaPlayback(completionHandler: nil)
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.scrollView.refreshControl = nil
        wv.configuration.userContentController.removeAllUserScripts()
        wv.loadHTMLString("", baseURL: nil)
        wv.removeFromSuperview()
        self.refreshControl = nil
        self.webView = nil
        self.isLoading = false
        self.estimatedProgress = 0.0
        self.canGoBack = false
        self.canGoForward = false
    }

    @objc private func handlePullToRefresh() {
        reload()
    }

    func selectTab(_ tab: FBTab) {
        activeTab = tab
        updateSurfaceAppearance(isDark: tab == .reels)
        switch tab {
        case .home:
            loadURLString(isDesktopWebMode ? "https://www.facebook.com/" : "https://m.facebook.com/", forceDesktopUA: isDesktopWebMode)
        case .reels:
            loadURLString("https://www.facebook.com/reel/", forceDesktopUA: true)
        case .friends:
            loadURLString(isDesktopWebMode ? "https://www.facebook.com/friends" : "https://m.facebook.com/friends/", forceDesktopUA: isDesktopWebMode)
        case .marketplace:
            loadURLString(isDesktopWebMode ? "https://www.facebook.com/marketplace" : "https://m.facebook.com/marketplace/", forceDesktopUA: isDesktopWebMode)
        case .notifications:
            loadURLString(isDesktopWebMode ? "https://www.facebook.com/notifications" : "https://m.facebook.com/notifications/", forceDesktopUA: isDesktopWebMode)
        case .profile:
            loadURLString(isDesktopWebMode ? "https://www.facebook.com/me" : "https://m.facebook.com/me/", forceDesktopUA: isDesktopWebMode)
        }
    }

    private func updateSurfaceAppearance(isDark: Bool) {
        guard let wv = webView else { return }
        let bg = isDark ? UIColor.black : UIColor.white
        wv.backgroundColor = bg
        wv.scrollView.backgroundColor = bg
        wv.scrollView.refreshControl = isDark ? nil : refreshControl
    }

    func goHome() {
        selectTab(.home)
    }

    func toggleWebMode() {
        isDesktopWebMode.toggle()
        selectTab(activeTab)
    }

    func goBack() {
        guard let wv = webView, wv.canGoBack else { return }
        wv.goBack()
    }

    func reload() {
        webView?.reloadFromOrigin()
    }

    private func loadURLString(_ urlString: String, forceDesktopUA: Bool) {
        guard let wv = webView, let url = URL(string: urlString) else { return }
        let ua = forceDesktopUA ? Self.desktopUA : Self.mobileUA
        wv.customUserAgent = ua
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        wv.load(req)
    }

    func suspendAllMedia() {
        guard let wv = webView else { return }
        wv.pauseAllMediaPlayback(completionHandler: nil)
        let js = """
        (function() {
            window.__dtMediaLocked = true;
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.pause(); el.muted = true; } catch (e) {}
            });
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    func resumeMediaCapability() {
        guard let wv = webView else { return }
        let js = """
        (function() {
            window.__dtMediaLocked = false;
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.muted = false; } catch (e) {}
            });
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    func pauseAllMedia() {
        guard let wv = webView else { return }
        wv.pauseAllMediaPlayback(completionHandler: nil)
        let js = """
        (function() {
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.pause(); } catch (e) {}
            });
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    private func isVideoOrReelURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains("/reel")
            || path.contains("/watch")
            || path.contains("/videos/")
            || path.hasPrefix("/share/r/")
            || path.hasPrefix("/share/v/")
    }

    private func desktopRewriteIfNeeded(for url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host == "m.facebook.com" || host == "mbasic.facebook.com" else {
            return nil
        }
        guard isVideoOrReelURL(url) else { return nil }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.host = "www.facebook.com"
        return comps?.url
    }

    private func convertFbSchemeToWebURL(_ url: URL) -> URL? {
        let raw = url.absoluteString
        let lower = raw.lowercased()
        if lower.hasPrefix("fb://reel/") {
            let tail = String(raw.dropFirst("fb://reel/".count))
            return URL(string: "https://www.facebook.com/reel/\(tail)")
        }
        if lower.hasPrefix("fb://watch") {
            return URL(string: "https://www.facebook.com/watch/")
        }
        return nil
    }

    private func isBlockedRedirectURL(_ url: URL) -> Bool {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" {
            return true
        }
        if host.contains("apps.apple.com") || host.contains("itunes.apple.com") {
            return true
        }
        return false
    }

    // MARK: - WKNavigationDelegate
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.preferredContentMode = .mobile
        preferences.allowsContentJavaScript = true

        if let url = navigationAction.request.url {
            if let converted = convertFbSchemeToWebURL(url) {
                decisionHandler(.cancel, preferences)
                activeTab = .reels
                updateSurfaceAppearance(isDark: true)
                loadURLString(converted.absoluteString, forceDesktopUA: true)
                return
            }

            if isBlockedRedirectURL(url) {
                decisionHandler(.cancel, preferences)
                return
            }

            if let rewritten = desktopRewriteIfNeeded(for: url) {
                decisionHandler(.cancel, preferences)
                activeTab = .reels
                updateSurfaceAppearance(isDark: true)
                loadURLString(rewritten.absoluteString, forceDesktopUA: true)
                return
            }

            if isVideoOrReelURL(url) {
                webView.customUserAgent = Self.desktopUA
            } else if !isDesktopWebMode {
                webView.customUserAgent = Self.mobileUA
            }
        }
        decisionHandler(.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if let converted = convertFbSchemeToWebURL(url) {
                activeTab = .reels
                updateSurfaceAppearance(isDark: true)
                loadURLString(converted.absoluteString, forceDesktopUA: true)
                return nil
            }
            if let rewritten = desktopRewriteIfNeeded(for: url) {
                activeTab = .reels
                updateSurfaceAppearance(isDark: true)
                loadURLString(rewritten.absoluteString, forceDesktopUA: true)
                return nil
            }
            if !isBlockedRedirectURL(url) {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        estimatedProgress = 1.0
        refreshControl?.endRefreshing()
        syncNavigationState()
        if let url = webView.url {
            updateSurfaceAppearance(isDark: isVideoOrReelURL(url) || activeTab == .reels)
        }
        if DialerDisguiseManager.shared.isLocked {
            suspendAllMedia()
        } else {
            resumeMediaCapability()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl?.endRefreshing()
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl?.endRefreshing()
        syncNavigationState()
    }

    private func syncNavigationState() {
        canGoBack = webView?.canGoBack ?? false
        canGoForward = webView?.canGoForward ?? false
    }

    private static let earlyBlockJavaScript = """
    (function() {
        if (!window.__dtPlayGateInstalled) {
            window.__dtPlayGateInstalled = true;
            window.__dtMediaLocked = false;
            var __origPlay = HTMLMediaElement.prototype.play;
            HTMLMediaElement.prototype.play = function() {
                if (window.__dtMediaLocked) {
                    try { this.pause(); this.muted = true; } catch (e) {}
                    return Promise.resolve();
                }
                return __origPlay.apply(this, arguments);
            };
        }

        var origOpen = window.open;
        window.open = function(url) {
            if (!url) return null;
            var s = String(url);
            var lower = s.toLowerCase();
            if (lower.indexOf('fb://reel/') === 0) {
                window.location.href = 'https://www.facebook.com/reel/' + s.slice(10);
                return null;
            }
            if (lower.indexOf('fb://') === 0 || lower.indexOf('fb-messenger://') === 0 || lower.indexOf('apps.apple.com') !== -1 || lower.indexOf('itunes.apple.com') !== -1) {
                return null;
            }
            if (origOpen) { window.location.href = s; }
            return null;
        };

        document.addEventListener('click', function(e) {
            var a = e.target && e.target.closest ? e.target.closest('a') : null;
            if (a && a.href) {
                var h = a.href.toLowerCase();
                if (h.indexOf('fb://reel/') === 0) {
                    e.preventDefault();
                    e.stopImmediatePropagation();
                    window.location.href = 'https://www.facebook.com/reel/' + a.href.slice(10);
                    return;
                }
                if (h.indexOf('fb://') === 0 || h.indexOf('fb-messenger://') === 0 || h.indexOf('apps.apple.com') !== -1) {
                    e.preventDefault();
                    e.stopImmediatePropagation();
                }
            }
        }, true);
    })();
    """

    private static let fbHelperJavaScript = """
    (function() {
        if (window.__dtFbHelperInstalledV6) return;
        window.__dtFbHelperInstalledV6 = true;

        var style = document.createElement('style');
        style.textContent = [
            'html, body { max-width: 100vw !important; overflow-x: hidden !important; -webkit-tap-highlight-color: transparent !important; }',
            'video { max-width: 100vw !important; background: #000 !important; }',
            '[data-sigil="m-open-in-app-banner"], .m-open-in-app-banner, [data-testid="open_in_app_banner"] { display: none !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(style);

        var reelStyle = document.createElement('style');
        reelStyle.id = '__dtFbReelMobileFit';
        (document.head || document.documentElement).appendChild(reelStyle);
        var lastReelCSS = '';

        function hideOpenAppBanners() {
            try {
                var labels = ['mở ứng dụng', 'open app', 'mở trong ứng dụng', 'dùng ứng dụng', 'get app', 'use app'];
                var nodes = document.querySelectorAll('a, button, div[role="button"]');
                var vh = window.innerHeight || 800;
                for (var i = 0; i < nodes.length; i++) {
                    var el = nodes[i];
                    if (el.dataset && el.dataset.dtCheckedAppBtn === '1') continue;
                    if (el.offsetParent === null) continue;
                    var txt = (el.innerText || '').trim().toLowerCase();
                    if (labels.indexOf(txt) === -1) {
                        if (el.dataset) el.dataset.dtCheckedAppBtn = '1';
                        continue;
                    }

                    var target = el;
                    var p = el;
                    var depth = 0;
                    while (p && p !== document.body && depth < 6) {
                        var cs = window.getComputedStyle(p);
                        var rect = p.getBoundingClientRect();
                        if ((cs.position === 'fixed' || cs.position === 'sticky') && (rect.bottom >= vh - 90 || rect.top <= 90)) {
                            target = p;
                            break;
                        }
                        if (rect.height <= 90 && rect.width >= (window.innerWidth || 360) * 0.75) {
                            target = p;
                        }
                        p = p.parentElement;
                        depth++;
                    }
                    target.style.setProperty('display', 'none', 'important');
                }
            } catch (e) {}
        }

        function isDesktopReelPage() {
            var host = (location.hostname || '').toLowerCase();
            var path = (location.pathname || '').toLowerCase();
            return (host === 'www.facebook.com' || host === 'web.facebook.com') && (path.indexOf('/reel') !== -1);
        }

        function fitDesktopReelsFullScreen() {
            try {
                if (!isDesktopReelPage()) {
                    if (lastReelCSS !== '') {
                        lastReelCSS = '';
                        reelStyle.textContent = '';
                    }
                    return;
                }

                var vw = window.innerWidth || document.documentElement.clientWidth || 390;
                var vh = window.innerHeight || document.documentElement.clientHeight || 760;

                var nextCSS =
                    'html, body, #mount_0_0, [id^="mount_0_0"] { background: #000 !important; background-color: #000 !important; height: 100vh !important; min-height: 100vh !important; margin: 0 !important; padding: 0 !important; overflow: hidden !important; }' +
                    'header, [role="banner"], [role="navigation"] { display: none !important; width: 0 !important; height: 0 !important; max-height: 0 !important; overflow: hidden !important; }' +
                    '[role="main"] { position: fixed !important; inset: 0 !important; top: 0 !important; left: 0 !important; right: 0 !important; bottom: 0 !important; width: 100vw !important; max-width: 100vw !important; height: 100vh !important; max-height: 100vh !important; margin: 0 !important; padding: 0 !important; background: #000 !important; }' +
                    'video { width: 100vw !important; max-width: 100vw !important; height: 100% !important; background: #000 !important; border-radius: 0 !important; }';

                if (lastReelCSS !== nextCSS) {
                    lastReelCSS = nextCSS;
                    reelStyle.textContent = nextCSS;
                }

                // Ẩn thanh trắng trên cùng & cột icon bên trái của Facebook desktop (kể cả khi không gắn role="banner")
                var allDivs = document.querySelectorAll('div, nav, header');
                for (var d = 0; d < allDivs.length; d++) {
                    var el = allDivs[d];
                    if (el.querySelector('video')) continue;
                    var cs = window.getComputedStyle(el);
                    var rect = el.getBoundingClientRect();
                    if ((cs.position === 'fixed' || cs.position === 'sticky') && rect.top <= 4 && rect.height >= 40 && rect.height <= 72 && rect.width >= vw * 0.75) {
                        el.style.setProperty('display', 'none', 'important');
                        continue;
                    }
                    if (rect.left <= 8 && rect.width >= 36 && rect.width <= 110 && rect.height >= vh * 0.35 && rect.top < 140) {
                        if (el.querySelectorAll('svg, a, [role="button"]').length >= 2) {
                            el.style.setProperty('display', 'none', 'important');
                        }
                    }
                }

                // Bung video Reels tràn toàn màn hình (không bỏ sót video ngang hay nhỏ)
                var fitKey = vw + 'x' + vh;
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    var vRect = v.getBoundingClientRect();
                    if (vRect.width < 20 && vRect.height < 20) continue;

                    if (v.videoHeight > v.videoWidth && v.videoHeight > 0) {
                        v.style.setProperty('object-fit', 'cover', 'important');
                    } else {
                        v.style.setProperty('object-fit', 'contain', 'important');
                    }
                    v.style.setProperty('width', vw + 'px', 'important');
                    v.style.setProperty('max-width', vw + 'px', 'important');
                    v.style.setProperty('height', vh + 'px', 'important');
                    v.style.setProperty('max-height', vh + 'px', 'important');
                    v.style.setProperty('border-radius', '0px', 'important');

                    if (v.dataset && v.dataset.dtReelFit === fitKey) continue;
                    if (v.dataset) v.dataset.dtReelFit = fitKey;

                    var p = v.parentElement;
                    var depth = 0;
                    while (p && p !== document.body && depth < 12) {
                        p.style.setProperty('width', vw + 'px', 'important');
                        p.style.setProperty('max-width', vw + 'px', 'important');
                        p.style.setProperty('min-width', '0px', 'important');
                        p.style.setProperty('height', vh + 'px', 'important');
                        p.style.setProperty('max-height', vh + 'px', 'important');
                        p.style.setProperty('margin', '0px', 'important');
                        p.style.setProperty('padding', '0px', 'important');
                        p.style.setProperty('left', '0px', 'important');
                        p.style.setProperty('top', '0px', 'important');
                        p.style.setProperty('border-radius', '0px', 'important');
                        p.style.setProperty('background-color', '#000', 'important');
                        if (p.getAttribute('role') === 'main') break;
                        p = p.parentElement;
                        depth++;
                    }
                }

                // Ẩn trực quan 2 nút mũi tên tròn to của desktop (giữ nguyên trong DOM để vuốt lên/xuống kích hoạt)
                var prevNextBtns = document.querySelectorAll('[aria-label*="Thẻ trước"], [aria-label*="Thẻ tiếp"], [aria-label*="Previous"], [aria-label*="Next"]');
                for (var k = 0; k < prevNextBtns.length; k++) {
                    var b = prevNextBtns[k];
                    b.style.setProperty('opacity', '0.01', 'important');
                    b.style.setProperty('pointer-events', 'none', 'important');
                    b.style.setProperty('width', '1px', 'important');
                    b.style.setProperty('height', '1px', 'important');
                }
            } catch (e) {}
        }

        // Hỗ trợ vuốt lên / xuống mượt mà trên Reels như app Facebook thật
        var touchStartY = 0;
        var touchStartX = 0;
        document.addEventListener('touchstart', function(e) {
            if (!isDesktopReelPage() || !e.touches || e.touches.length !== 1) return;
            touchStartY = e.touches[0].clientY;
            touchStartX = e.touches[0].clientX;
        }, { passive: true });

        document.addEventListener('touchend', function(e) {
            if (!isDesktopReelPage() || !e.changedTouches || e.changedTouches.length !== 1) return;
            var dy = e.changedTouches[0].clientY - touchStartY;
            var dx = Math.abs(e.changedTouches[0].clientX - touchStartX);
            if (Math.abs(dy) < 55 || dx > Math.abs(dy)) return;
            var selector = dy < 0
                ? '[aria-label*="Thẻ tiếp"], [aria-label*="Next card"], [aria-label*="Next"]'
                : '[aria-label*="Thẻ trước"], [aria-label*="Previous card"], [aria-label*="Previous"]';
            var btn = document.querySelector(selector);
            if (btn) {
                try { btn.click(); } catch (err) {}
            }
        }, { passive: true });

        function patchVideos() {
            try {
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    if (!v.hasAttribute('playsinline')) v.setAttribute('playsinline', '');
                    if (!v.hasAttribute('webkit-playsinline')) v.setAttribute('webkit-playsinline', '');
                    if (window.__dtMediaLocked) {
                        try { v.pause(); v.muted = true; } catch (e) {}
                    }
                }
            } catch (e) {}
        }

        document.addEventListener('click', function(e) {
            if (window.__dtMediaLocked) return;
            var target = e.target;
            if (!target) return;

            var video = (target.tagName === 'VIDEO') ? target : null;
            if (!video && target.closest) {
                var box = target.closest('[data-sigil="inlineVideo"], [data-video-id], [role="main"]');
                if (box) {
                    video = box.querySelector('video');
                }
            }
            if (video) {
                var wasPaused = video.paused;
                setTimeout(function() {
                    if (window.__dtMediaLocked) return;
                    if (wasPaused && video.paused) {
                        try {
                            video.setAttribute('playsinline', '');
                            video.setAttribute('webkit-playsinline', '');
                            video.muted = false;
                            video.play();
                        } catch (err) {}
                    }
                }, 160);
            }
        }, false);

        document.addEventListener('play', function(e) {
            if (window.__dtMediaLocked && e.target && typeof e.target.pause === 'function') {
                try { e.target.pause(); e.target.muted = true; } catch (err) {}
            }
        }, true);

        function runSweep() {
            if (document.hidden) return;
            hideOpenAppBanners();
            fitDesktopReelsFullScreen();
            patchVideos();
        }

        runSweep();
        var rafPending = false;
        var observer = new MutationObserver(function() {
            if (rafPending || document.hidden) return;
            rafPending = true;
            requestAnimationFrame(function() {
                rafPending = false;
                runSweep();
            });
        });
        if (document.body) {
            observer.observe(document.body, { childList: true, subtree: true });
        }
        setInterval(runSweep, 2200);
    })();
    """
}

private struct FacebookWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct FacebookPortalView: View {
    @ObservedObject private var controller = FacebookPortalController.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    private var isDarkReelsMode: Bool {
        controller.activeTab == .reels
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    if let activeWebView = controller.webView {
                        FacebookWebViewRepresentable(webView: activeWebView)
                            .id(ObjectIdentifier(activeWebView))
                    } else {
                        (isDarkReelsMode ? Color.black : Color.white)
                    }

                    PortalProgressBar(
                        progress: controller.estimatedProgress,
                        isLoading: controller.isLoading,
                        tint: Color(red: 0.09, green: 0.47, blue: 0.95)
                    )
                }

                nativeFacebookTabBar
            }
            .background((isDarkReelsMode ? Color.black : Color.white).ignoresSafeArea())

            PortalFloatingAssistiveDock(
                currentModule: .facebook,
                canGoBack: controller.canGoBack,
                onGoBack: { controller.goBack() },
                onGoHome: { controller.goHome() },
                onReload: { controller.reload() },
                webModeLabel: controller.isDesktopWebMode ? "Web" : "MB",
                onToggleWebMode: { controller.toggleWebMode() },
                isLightSurface: !isDarkReelsMode
            )
        }
        .preferredColorScheme(isDarkReelsMode ? .dark : .light)
        .onAppear {
            controller.activateIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: FacebookPortalController.pauseMediaNotification)) { _ in
            controller.pauseAllMedia()
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didActivateNotification)) { _ in
            controller.suspendAllMedia()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if disguiseManager.isLocked {
                controller.suspendAllMedia()
            } else {
                controller.resumeMediaCapability()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didUnlockNotification)) { _ in
            controller.resumeMediaCapability()
        }
    }

    private var nativeFacebookTabBar: some View {
        HStack(spacing: 0) {
            fbTabButton(tab: .home, title: "Bảng tin", icon: "house", activeIcon: "house.fill")
            fbTabButton(tab: .reels, title: "Reels", icon: "play.tv", activeIcon: "play.tv.fill")
            fbTabButton(tab: .friends, title: "Bạn bè", icon: "person.2", activeIcon: "person.2.fill")
            fbTabButton(tab: .marketplace, title: "Chợ", icon: "storefront", activeIcon: "storefront.fill")
            fbTabButton(tab: .notifications, title: "Thông báo", icon: "bell", activeIcon: "bell.fill")
            fbTabButton(tab: .profile, title: "Menu", icon: "line.3.horizontal", activeIcon: "line.3.horizontal")
        }
        .padding(.bottom, 4)
        .background((isDarkReelsMode ? Color(white: 0.06) : Color.white).ignoresSafeArea(edges: .bottom))
        .overlay(
            Rectangle()
                .fill(isDarkReelsMode ? Color.white.opacity(0.12) : Color.black.opacity(0.09))
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private func fbTabButton(tab: FacebookPortalController.FBTab, title: String, icon: String, activeIcon: String) -> some View {
        let isSelected = (controller.activeTab == tab)
        let fbBlue = Color(red: 0.09, green: 0.47, blue: 0.95)
        let inactiveColor = isDarkReelsMode ? Color.white.opacity(0.62) : Color(white: 0.42)
        let activeColor = isDarkReelsMode ? Color.white : fbBlue

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.selectTab(tab)
        } label: {
            VStack(spacing: 3) {
                Capsule()
                    .fill(isSelected ? activeColor : Color.clear)
                    .frame(width: 32, height: 2.5)
                    .padding(.bottom, 3)

                Image(systemName: isSelected ? activeIcon : icon)
                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? activeColor : inactiveColor)

                Text(title)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? activeColor : inactiveColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
        }
        .buttonStyle(.plain)
    }
}
