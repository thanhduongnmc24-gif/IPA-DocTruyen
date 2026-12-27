import SwiftUI
import UIKit
import WebKit

@MainActor
final class TikTokPortalController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = TikTokPortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenTikTokPauseMedia")

    enum TTTab: String, CaseIterable {
        case forYou
        case friends
        case live
        case explore
        case profile
    }

    @Published var activeTab: TTTab = .forYou
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var isWebBypassMode: Bool = true
    @Published var showSidebar: Bool = false
    @Published private(set) var webView: WKWebView?

    private var progressObservation: NSKeyValueObservation?
    private var lastVisitedURL: URL?

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private override init() {
        super.init()
    }

    private func buildWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        let startScript = WKUserScript(
            source: Self.earlyBlockJavaScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let endScript = WKUserScript(
            source: Self.mobileLayoutJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(startScript)
        config.userContentController.addUserScript(endScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = false
        wv.customUserAgent = isWebBypassMode ? Self.desktopUA : Self.mobileUA
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.scrollView.bounces = true
        wv.scrollView.decelerationRate = .normal
        wv.isOpaque = true
        wv.backgroundColor = UIColor.black
        wv.scrollView.backgroundColor = UIColor.black
        wv.navigationDelegate = self
        wv.uiDelegate = self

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
            let ua = isLiveURL(saved) ? Self.mobileUA : (isWebBypassMode ? Self.desktopUA : Self.mobileUA)
            wv.customUserAgent = ua
            var req = URLRequest(url: saved)
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            wv.load(req)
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
        wv.configuration.userContentController.removeAllUserScripts()
        wv.loadHTMLString("", baseURL: nil)
        wv.removeFromSuperview()
        self.webView = nil
        self.isLoading = false
        self.estimatedProgress = 0.0
        self.canGoBack = false
        self.canGoForward = false
    }

    func selectTab(_ tab: TTTab) {
        activeTab = tab
        guard let wv = webView else { return }
        let target: String
        let forceMobile: Bool
        switch tab {
        case .forYou:
            target = isWebBypassMode ? "https://www.tiktok.com/foryou" : "https://www.tiktok.com"
            forceMobile = false
        case .friends:
            target = "https://www.tiktok.com/friends"
            forceMobile = false
        case .live:
            target = "https://www.tiktok.com/live"
            forceMobile = true
        case .explore:
            target = "https://www.tiktok.com/explore"
            forceMobile = false
        case .profile:
            target = "https://www.tiktok.com/profile"
            forceMobile = false
        }
        guard let url = URL(string: target) else { return }
        let ua = forceMobile ? Self.mobileUA : (isWebBypassMode ? Self.desktopUA : Self.mobileUA)
        wv.customUserAgent = ua
        var request = URLRequest(url: url)
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        wv.load(request)
    }

    func goHome() {
        selectTab(.forYou)
    }

    func toggleWebMode() {
        isWebBypassMode.toggle()
        webView?.customUserAgent = isWebBypassMode ? Self.desktopUA : Self.mobileUA
        selectTab(activeTab)
    }

    func toggleSidebar() {
        showSidebar.toggle()
        applySidebarLayoutCSS()
    }

    func applySidebarLayoutCSS() {
        guard let wv = webView else { return }
        let hideFlag = showSidebar ? "false" : "true"
        let js = "if (window.__dtSetTikTokSidebarHidden) { window.__dtSetTikTokSidebarHidden(\(hideFlag)); }"
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    func goBack() {
        guard let wv = webView, wv.canGoBack else { return }
        wv.goBack()
    }

    func reload() {
        webView?.reload()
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

    private func isLiveURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains("/live")
    }

    private func isBlockedRedirectURL(_ url: URL) -> Bool {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        let full = url.absoluteString.lowercased()

        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" {
            return true
        }
        if isLiveURL(url) {
            return false
        }
        if host.contains("apps.apple.com")
            || host.contains("itunes.apple.com")
            || host.contains("onelink.me")
            || host.contains("link.tiktok.com")
            || (host.contains("vm.tiktok.com") && path.contains("download")) {
            return true
        }
        if host.contains("tiktok.com") && (path.hasPrefix("/download") || full.contains("open_app=") || full.contains("af_dp=")) {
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

        if let url = navigationAction.request.url {
            if isBlockedRedirectURL(url) {
                decisionHandler(.cancel, preferences)
                return
            }
            if isLiveURL(url) {
                webView.customUserAgent = Self.mobileUA
            } else {
                webView.customUserAgent = isWebBypassMode ? Self.desktopUA : Self.mobileUA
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
        if let url = navigationAction.request.url, !isBlockedRedirectURL(url) {
            if isLiveURL(url) {
                webView.customUserAgent = Self.mobileUA
            }
            webView.load(navigationAction.request)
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
        syncNavigationState()
        applySidebarLayoutCSS()
        if DialerDisguiseManager.shared.isLocked {
            suspendAllMedia()
        } else {
            resumeMediaCapability()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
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
            var s = String(url).toLowerCase();
            if (s.indexOf('/live') !== -1) {
                window.location.href = url;
                return null;
            }
            if (s.indexOf('tiktok://') === 0 || s.indexOf('snssdk') === 0 || s.indexOf('apps.apple.com') !== -1 || s.indexOf('onelink.me') !== -1 || s.indexOf('/download') !== -1) {
                return null;
            }
            window.location.href = url;
            return null;
        };

        document.addEventListener('click', function(e) {
            var a = e.target && e.target.closest ? e.target.closest('a') : null;
            if (a && a.href) {
                var h = a.href.toLowerCase();
                if (h.indexOf('/live') !== -1) {
                    if (a.target === '_blank') {
                        a.removeAttribute('target');
                    }
                    return;
                }
                if (h.indexOf('onelink.me') !== -1 || h.indexOf('apps.apple.com') !== -1 || h.indexOf('/download') !== -1 || h.indexOf('tiktok://') === 0 || h.indexOf('snssdk') === 0) {
                    e.preventDefault();
                    e.stopImmediatePropagation();
                }
            }
        }, true);
    })();
    """

    private static let mobileLayoutJavaScript = """
    (function() {
        if (window.__dtTikTokMobileFitInstalledV3) return;
        window.__dtTikTokMobileFitInstalledV3 = true;

        function ensureViewport() {
            var vp = document.querySelector('meta[name="viewport"]');
            if (!vp) {
                vp = document.createElement('meta');
                vp.name = 'viewport';
                (document.head || document.documentElement).appendChild(vp);
            }
            var target = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';
            if (vp.content !== target) {
                vp.content = target;
            }
        }
        ensureViewport();

        var baseStyle = document.createElement('style');
        baseStyle.textContent = [
            'html, body { width: 100vw !important; max-width: 100vw !important; min-width: 0 !important; overflow-x: hidden !important; background: #000 !important; margin: 0 !important; padding: 0 !important; -webkit-tap-highlight-color: transparent !important; }',
            '[data-e2e="open-app-banner"], [data-e2e="get-app-button"], .DivOpenAppBanner, [class*="BottomAppBanner"], [class*="TopAppBanner"], [class*="DivOpenApp"], [class*="GetApp"], a[href*="onelink.me"], a[href*="/download"] { display: none !important; pointer-events: none !important; }',
            'button[data-e2e="arrow-left"], button[data-e2e="arrow-right"], [class*="DivFeedNavigation"], [class*="FeedNavigation"], [class*="DivArrowContainer"] { display: none !important; }',
            'video { max-width: 100vw !important; width: 100% !important; height: 100% !important; background: #000 !important; border-radius: 0 !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(baseStyle);

        var layoutStyle = document.createElement('style');
        layoutStyle.id = '__dtTikTokMobileLayout';
        (document.head || document.documentElement).appendChild(layoutStyle);

        window.__dtSidebarHidden = true;

        function toggleLeftRailByGeometry(hide) {
            try {
                var vw = window.innerWidth || document.documentElement.clientWidth || 390;
                var vh = window.innerHeight || document.documentElement.clientHeight || 760;

                // Khôi phục nếu người dùng chủ động mở sidebar
                var marked = document.querySelectorAll('[data-dt-tt-rail="1"]');
                for (var m = 0; m < marked.length; m++) {
                    if (hide) {
                        marked[m].style.setProperty('display', 'none', 'important');
                        marked[m].style.setProperty('width', '0px', 'important');
                        marked[m].style.setProperty('min-width', '0px', 'important');
                    } else {
                        marked[m].style.removeProperty('display');
                        marked[m].style.removeProperty('width');
                        marked[m].style.removeProperty('min-width');
                        marked[m].style.setProperty('position', 'fixed', 'important');
                        marked[m].style.setProperty('left', '0px', 'important');
                        marked[m].style.setProperty('top', '0px', 'important');
                        marked[m].style.setProperty('bottom', '0px', 'important');
                        marked[m].style.setProperty('z-index', '9999', 'important');
                        marked[m].style.setProperty('background', 'rgba(12,12,14,0.96)', 'important');
                    }
                }

                if (!hide) return;

                // Quét tìm thanh điều hướng dọc bên trái (72px) dựa theo vị trí & kích thước thực tế
                var candidates = document.querySelectorAll('nav, aside, div, section');
                for (var i = 0; i < candidates.length; i++) {
                    var el = candidates[i];
                    if (el.dataset && el.dataset.dtTtRail === '1') continue;
                    if (el.querySelector('video')) continue;
                    var rect = el.getBoundingClientRect();
                    if (rect.width < 42 || rect.width > 115) continue;
                    if (rect.left > 6 || rect.height < vh * 0.55) continue;
                    var hasNavLinks = el.querySelector('a[href*="/explore"], a[href*="/following"], a[href*="/friends"], a[href*="/live"], [data-e2e="nav-foryou"], [data-e2e="nav-explore"], [data-e2e="nav-following"]');
                    var svgCount = el.querySelectorAll('svg').length;
                    if (hasNavLinks || svgCount >= 5) {
                        if (el.dataset) el.dataset.dtTtRail = '1';
                        el.style.setProperty('display', 'none', 'important');
                        el.style.setProperty('width', '0px', 'important');
                        el.style.setProperty('min-width', '0px', 'important');
                    }
                }

                // Ẩn cặp nút mũi tên lên/xuống nổi trên desktop (điện thoại vuốt trực tiếp)
                var btns = document.querySelectorAll('button');
                for (var b = 0; b < btns.length; b++) {
                    var btn = btns[b];
                    var aria = (btn.getAttribute('aria-label') || '').toLowerCase();
                    if (aria.indexOf('previous video') !== -1 || aria.indexOf('next video') !== -1 || aria.indexOf('video trước') !== -1 || aria.indexOf('video tiếp') !== -1) {
                        btn.style.setProperty('display', 'none', 'important');
                    }
                }
            } catch (e) {}
        }

        window.__dtSetTikTokSidebarHidden = function(hidden) {
            window.__dtSidebarHidden = hidden;
            if (hidden) {
                layoutStyle.textContent =
                    'aside, nav[aria-label], [data-e2e="nav-sidebar"], [class*="SideNav"], [class*="LeftSidebar"], [class*="DivSideNav"], [class*="TUXNav"] { display: none !important; width: 0 !important; min-width: 0 !important; }' +
                    'main, #main-content-homepage_hot, [class*="MainContainer"], [class*="ColumnListContainer"], [class*="OneColumnContainer"], [class*="DivBodyContainer"] { margin-left: 0 !important; padding-left: 0 !important; padding-right: 0 !important; left: 0 !important; width: 100vw !important; max-width: 100vw !important; min-width: 0 !important; }' +
                    'article, [class*="DivMediaCard"], [class*="VideoWrapper"], [class*="PlayerContainer"], [class*="DivItemContainer"] { width: 100vw !important; max-width: 100vw !important; margin-left: 0 !important; margin-right: 0 !important; padding-left: 0 !important; padding-right: 0 !important; border-radius: 0 !important; }' +
                    '[class*="ActionItemContainer"] { position: absolute !important; right: 10px !important; bottom: 84px !important; z-index: 40 !important; transform: scale(0.90) !important; transform-origin: bottom right !important; }' +
                    '[class*="DivMediaCardBottom"], [class*="DivContentContainer"] { max-width: calc(100vw - 74px) !important; }';
            } else {
                layoutStyle.textContent = '';
            }
            toggleLeftRailByGeometry(hidden);
            fitVideosToViewport(true);
        };

        function fitVideosToViewport(force) {
            try {
                var vw = window.innerWidth || document.documentElement.clientWidth || 390;
                var vh = window.innerHeight || document.documentElement.clientHeight || 760;
                var key = String(vw) + 'x' + String(vh) + ':' + (window.__dtSidebarHidden ? '1' : '0');
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    if (!force && v.dataset && v.dataset.dtFitKey === key) continue;
                    v.setAttribute('playsinline', '');
                    v.setAttribute('webkit-playsinline', '');
                    if (v.videoHeight > v.videoWidth && v.videoHeight > 0) {
                        v.style.setProperty('object-fit', 'cover', 'important');
                    } else {
                        v.style.setProperty('object-fit', 'contain', 'important');
                    }
                    if (v.dataset) v.dataset.dtFitKey = key;

                    var p = v.parentElement;
                    var depth = 0;
                    while (p && p !== document.body && depth < 12) {
                        var rect = p.getBoundingClientRect();
                        if (window.__dtSidebarHidden) {
                            if (rect.left > 4 && rect.width > 160) {
                                p.style.setProperty('margin-left', '0px', 'important');
                                p.style.setProperty('padding-left', '0px', 'important');
                                p.style.setProperty('left', '0px', 'important');
                            }
                            if (rect.width > 180 && (rect.width > vw + 2 || rect.width < vw - 12)) {
                                p.style.setProperty('width', vw + 'px', 'important');
                                p.style.setProperty('max-width', vw + 'px', 'important');
                                p.style.setProperty('min-width', '0px', 'important');
                            }
                            if (rect.height > vh * 0.65) {
                                p.style.setProperty('border-radius', '0px', 'important');
                            }
                        }
                        p = p.parentElement;
                        depth++;
                    }
                }
            } catch (e) {}
        }

        function dismissWebPopups() {
            var buttons = document.querySelectorAll('button, div[role="button"]');
            for (var i = 0; i < buttons.length; i++) {
                var txt = (buttons[i].innerText || '').trim().toLowerCase();
                if (txt === 'không phải bây giờ' || txt === 'not now' || txt === 'tiếp tục trên web' || txt === 'continue on web' || txt === 'xem trên web') {
                    buttons[i].click();
                }
            }
        }

        window.__dtSetTikTokSidebarHidden(true);

        document.addEventListener('click', function(e) {
            if (window.__dtMediaLocked) return;
            var target = e.target;
            if (!target) return;

            var isControl = target.closest && target.closest('a, input, textarea, [class*="ActionItem"]');
            if (isControl) return;

            var video = null;
            if (target.tagName === 'VIDEO') {
                video = target;
            } else {
                var card = target.closest && (target.closest('article') || target.closest('[class*="VideoWrapper"]') || target.closest('[class*="MediaCard"]') || target.closest('[class*="PlayerContainer"]'));
                if (card) {
                    video = card.querySelector('video');
                }
            }
            if (!video) return;

            var wasPaused = video.paused;
            setTimeout(function() {
                if (window.__dtMediaLocked) return;
                if (wasPaused && video.paused) {
                    try {
                        video.muted = false;
                        video.play();
                    } catch (err) {}
                }
            }, 140);
        }, false);

        document.addEventListener('play', function(e) {
            if (window.__dtMediaLocked && e.target && typeof e.target.pause === 'function') {
                try { e.target.pause(); e.target.muted = true; } catch (err) {}
            }
        }, true);

        function runSweep() {
            if (document.hidden) return;
            if (window.__dtMediaLocked) {
                document.querySelectorAll('video, audio').forEach(function(el) {
                    try { el.pause(); el.muted = true; } catch (e) {}
                });
            }
            toggleLeftRailByGeometry(window.__dtSidebarHidden);
            fitVideosToViewport(false);
            dismissWebPopups();
        }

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

private struct TikTokWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct TikTokPortalView: View {
    @ObservedObject private var controller = TikTokPortalController.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    if let activeWebView = controller.webView {
                        TikTokWebViewRepresentable(webView: activeWebView)
                            .id(ObjectIdentifier(activeWebView))
                    } else {
                        Color.black
                    }

                    PortalProgressBar(
                        progress: controller.estimatedProgress,
                        isLoading: controller.isLoading,
                        tint: Color(red: 1.0, green: 0.17, blue: 0.33)
                    )
                }

                nativeTikTokTabBar
            }
            .background(Color.black.ignoresSafeArea())

            PortalFloatingAssistiveDock(
                currentModule: .tiktok,
                canGoBack: controller.canGoBack,
                onGoBack: { controller.goBack() },
                onGoHome: { controller.goHome() },
                onReload: { controller.reload() },
                webModeLabel: controller.isWebBypassMode ? "Web" : "MB",
                onToggleWebMode: { controller.toggleWebMode() },
                sidebarActive: controller.isWebBypassMode ? controller.showSidebar : nil,
                onToggleSidebar: controller.isWebBypassMode ? { controller.toggleSidebar() } : nil,
                isLightSurface: false
            )
        }
        .preferredColorScheme(.dark)
        .onAppear {
            controller.activateIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: TikTokPortalController.pauseMediaNotification)) { _ in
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

    private var nativeTikTokTabBar: some View {
        HStack(spacing: 0) {
            ttTabItem(tab: .forYou, title: "Trang chủ", icon: "house", activeIcon: "house.fill")
            ttTabItem(tab: .friends, title: "Bạn bè", icon: "person.2", activeIcon: "person.2.fill")
            ttLiveCenterButton
            ttTabItem(tab: .explore, title: "Khám phá", icon: "safari", activeIcon: "safari.fill")
            ttTabItem(tab: .profile, title: "Hồ sơ", icon: "person", activeIcon: "person.fill")
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(Color.black.ignoresSafeArea(edges: .bottom))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private var ttLiveCenterButton: some View {
        let selected = controller.activeTab == .live
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.selectTab(.live)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(red: 0.14, green: 0.89, blue: 0.94))
                    .frame(width: 42, height: 28)
                    .offset(x: -3)

                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(red: 1.0, green: 0.17, blue: 0.33))
                    .frame(width: 42, height: 28)
                    .offset(x: 3)

                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color(red: 1.0, green: 0.17, blue: 0.33) : Color.white)
                    .frame(width: 42, height: 28)

                Text("LIVE")
                    .font(.system(size: 10.5, weight: .black, design: .rounded))
                    .foregroundStyle(selected ? Color.white : Color.black)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }

    private func ttTabItem(tab: TikTokPortalController.TTTab, title: String, icon: String, activeIcon: String) -> some View {
        let selected = controller.activeTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.selectTab(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: selected ? activeIcon : icon)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.55))
                Text(title)
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }
}
