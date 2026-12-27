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
        if (window.__dtFbHelperInstalledV5) return;
        window.__dtFbHelperInstalledV5 = true;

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

        function fitDesktopReelsFullScreen() {
            try {
                var isDesktopReel = (location.hostname === 'www.facebook.com') && (location.pathname.indexOf('/reel') !== -1);
                if (!isDesktopReel) {
                    if (lastReelCSS !== '') {
                        lastReelCSS = '';
                        reelStyle.textContent = '';
                    }
                    return;
                }

                var vw = window.innerWidth || document.documentElement.clientWidth || 390;
                var vh = window.innerHeight || document.documentElement.clientHeight || 760;
                var targetH = Math.max(vh, 460);

                var nextCSS =
                    'html, body { background: #000 !important; padding-bottom: 0 !important; overflow: hidden !important; }' +
                    '[role="banner"], [role="navigation"] { display: none !important; width: 0 !important; height: 0 !important; }' +
                    '[role="main"] { margin: 0 !important; padding: 0 !important; width: 100vw !important; max-width: 100vw !important; top: 0 !important; }' +
                    'video { width: 100% !important; height: 100% !important; object-fit: cover !important; border-radius: 0 !important; }';

                if (lastReelCSS !== nextCSS) {
                    lastReelCSS = nextCSS;
                    reelStyle.textContent = nextCSS;
                }

                var fitKey = vw + 'x' + targetH;
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    if (v.dataset && v.dataset.dtReelFit === fitKey) continue;
                    var vRect = v.getBoundingClientRect();
                    if (vRect.width < 40 || vRect.height < 40) continue;
                    if (v.dataset) v.dataset.dtReelFit = fitKey;

                    var p = v.parentElement;
                    var depth = 0;
                    while (p && p !== document.body && depth < 10) {
                        var pr = p.getBoundingClientRect();
                        if (pr.width > 100 && pr.width < vw - 24 && pr.height > 200) {
                            p.style.setProperty('width', vw + 'px', 'important');
                            p.style.setProperty('max-width', vw + 'px', 'important');
                            p.style.setProperty('height', targetH + 'px', 'important');
                            p.style.setProperty('max-height', targetH + 'px', 'important');
                            p.style.setProperty('margin', '0px', 'important');
                            p.style.setProperty('border-radius', '0px', 'important');
                        }
                        if (pr.left > 15 && pr.width >= vw * 0.5) {
                            p.style.setProperty('margin-left', '0px', 'important');
                            p.style.setProperty('padding-left', '0px', 'important');
                            p.style.setProperty('left', '0px', 'important');
                        }
                        p = p.parentElement;
                        depth++;
                    }
                }

                var prevNextBtns = document.querySelectorAll('[aria-label*="Thẻ trước"], [aria-label*="Thẻ tiếp"], [aria-label*="Previous"], [aria-label*="Next"]');
                for (var k = 0; k < prevNextBtns.length; k++) {
                    var b = prevNextBtns[k];
                    if (b.dataset && b.dataset.dtScaled === '1') continue;
                    if (b.dataset) b.dataset.dtScaled = '1';
                    b.style.setProperty('transform', 'scale(0.76)', 'important');
                    b.style.setProperty('opacity', '0.78', 'important');
                }
            } catch (e) {}
        }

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
        setInterval(runSweep, 2600);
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
