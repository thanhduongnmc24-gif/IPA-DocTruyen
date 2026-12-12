import SwiftUI
import UIKit
import WebKit

@MainActor
final class TikTokPortalController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = TikTokPortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenTikTokPauseMedia")

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var isWebBypassMode: Bool = true
    @Published var showSidebar: Bool = false

    let webView: WKWebView
    private var hasLoadedInitialPage: Bool = false

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private override init() {
        let config = WKWebViewConfiguration()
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
        wv.customUserAgent = Self.desktopUA
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.scrollView.bounces = true
        wv.isOpaque = true
        wv.backgroundColor = UIColor.black
        wv.scrollView.backgroundColor = UIColor.black

        self.webView = wv
        super.init()
        self.webView.navigationDelegate = self
        self.webView.uiDelegate = self
    }

    func loadInitialIfNeeded() {
        guard !hasLoadedInitialPage else { return }
        hasLoadedInitialPage = true
        goHome()
    }

    func goHome() {
        let target = isWebBypassMode ? "https://www.tiktok.com/foryou" : "https://www.tiktok.com"
        guard let url = URL(string: target) else { return }
        webView.customUserAgent = isWebBypassMode ? Self.desktopUA : Self.mobileUA
        var request = URLRequest(url: url)
        request.setValue(isWebBypassMode ? Self.desktopUA : Self.mobileUA, forHTTPHeaderField: "User-Agent")
        webView.load(request)
    }

    func toggleWebMode() {
        isWebBypassMode.toggle()
        webView.customUserAgent = isWebBypassMode ? Self.desktopUA : Self.mobileUA
        goHome()
    }

    func toggleSidebar() {
        showSidebar.toggle()
        applySidebarLayoutCSS()
    }

    func applySidebarLayoutCSS() {
        let hideFlag = showSidebar ? "false" : "true"
        let js = "if (window.__dtSetTikTokSidebarHidden) { window.__dtSetTikTokSidebarHidden(\(hideFlag)); }"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    func reload() {
        webView.reload()
    }

    func suspendAllMedia() {
        webView.pauseAllMediaPlayback(completionHandler: nil)
        let js = """
        (function() {
            window.__dtMediaLocked = true;
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.pause(); el.muted = true; } catch (e) {}
            });
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func resumeMediaCapability() {
        let js = """
        (function() {
            window.__dtMediaLocked = false;
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.muted = false; } catch (e) {}
            });
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func pauseAllMedia() {
        webView.pauseAllMediaPlayback(completionHandler: nil)
        let js = """
        (function() {
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.pause(); } catch (e) {}
            });
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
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
            // Với trang LIVE, dùng Mobile Safari UA để TikTok trả luồng HLS (.m3u8) phát mượt trên iPhone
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
        syncNavigationState()
        applySidebarLayoutCSS()
        if DialerDisguiseManager.shared.isLocked && DialerDisguiseManager.shared.pauseYouTubeOnDisguise {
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
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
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
        if (window.__dtTikTokMobileFitInstalled) return;
        window.__dtTikTokMobileFitInstalled = true;

        function ensureViewport() {
            var vp = document.querySelector('meta[name="viewport"]');
            if (!vp) {
                vp = document.createElement('meta');
                vp.name = 'viewport';
                (document.head || document.documentElement).appendChild(vp);
            }
            vp.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';
        }
        ensureViewport();

        var baseStyle = document.createElement('style');
        baseStyle.textContent = [
            'html, body { width: 100vw !important; max-width: 100vw !important; min-width: 0 !important; overflow-x: hidden !important; background: #000 !important; margin: 0 !important; padding: 0 !important; }',
            '[data-e2e="open-app-banner"], [data-e2e="get-app-button"], .DivOpenAppBanner, [class*="BottomAppBanner"], [class*="TopAppBanner"], [class*="DivOpenApp"], [class*="GetApp"], a[href*="onelink.me"], a[href*="/download"] { display: none !important; pointer-events: none !important; }',
            'video { max-width: 100vw !important; width: 100% !important; height: 100% !important; object-fit: contain !important; background: #000 !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(baseStyle);

        var layoutStyle = document.createElement('style');
        layoutStyle.id = '__dtTikTokMobileLayout';
        (document.head || document.documentElement).appendChild(layoutStyle);

        window.__dtSidebarHidden = true;

        window.__dtSetTikTokSidebarHidden = function(hidden) {
            window.__dtSidebarHidden = hidden;
            if (hidden) {
                layoutStyle.textContent =
                    'aside, [data-e2e="nav-sidebar"], [class*="SideNav"], [class*="LeftSidebar"] { display: none !important; width: 0 !important; min-width: 0 !important; }' +
                    'main, #main-content-homepage_hot, [class*="MainContainer"], [class*="ColumnListContainer"], [class*="OneColumnContainer"] { margin-left: 0 !important; padding-left: 0 !important; padding-right: 0 !important; width: 100vw !important; max-width: 100vw !important; min-width: 0 !important; }' +
                    '[class*="ActionItemContainer"] { position: absolute !important; right: 10px !important; bottom: 90px !important; z-index: 40 !important; transform: scale(0.88) !important; transform-origin: bottom right !important; }' +
                    '[class*="DivMediaCardBottom"], [class*="DivContentContainer"] { max-width: calc(100vw - 68px) !important; }';
            } else {
                layoutStyle.textContent =
                    'aside, [data-e2e="nav-sidebar"], [class*="SideNav"] { position: fixed !important; left: 0 !important; top: 0 !important; bottom: 0 !important; z-index: 9999 !important; background: rgba(12,12,14,0.96) !important; }';
            }
            fitVideosToViewport();
        };

        function fitVideosToViewport() {
            try {
                ensureViewport();
                var vw = window.innerWidth || document.documentElement.clientWidth || 390;
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    v.setAttribute('playsinline', '');
                    v.setAttribute('webkit-playsinline', '');
                    var p = v.parentElement;
                    var depth = 0;
                    while (p && p !== document.body && depth < 12) {
                        var rect = p.getBoundingClientRect();
                        if (rect.width > vw + 2) {
                            p.style.setProperty('width', vw + 'px', 'important');
                            p.style.setProperty('max-width', vw + 'px', 'important');
                            p.style.setProperty('min-width', '0px', 'important');
                        }
                        var cs = window.getComputedStyle(p);
                        if (window.__dtSidebarHidden && parseFloat(cs.marginLeft) > 20) {
                            p.style.setProperty('margin-left', '0px', 'important');
                        }
                        if (window.__dtSidebarHidden && parseFloat(cs.paddingLeft) > 20) {
                            p.style.setProperty('padding-left', '0px', 'important');
                        }
                        if (parseFloat(cs.paddingRight) > 20) {
                            p.style.setProperty('padding-right', '0px', 'important');
                        }
                        p = p.parentElement;
                        depth++;
                    }
                }
            } catch (e) {}
        }

        window.__dtSetTikTokSidebarHidden(true);

        // Khắc phục lỗi bấm Play sau khi tạm dừng không chạy tiếp trên iOS WebView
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

        setInterval(function() {
            try {
                if (window.__dtMediaLocked) {
                    document.querySelectorAll('video, audio').forEach(function(el) {
                        try { el.pause(); el.muted = true; } catch (e) {}
                    });
                }
                fitVideosToViewport();
                var buttons = document.querySelectorAll('button, div[role="button"], span');
                for (var i = 0; i < buttons.length; i++) {
                    var txt = (buttons[i].innerText || '').trim().toLowerCase();
                    if (txt === 'không phải bây giờ' || txt === 'not now' || txt === 'tiếp tục trên web' || txt === 'continue on web' || txt === 'xem trên web') {
                        buttons[i].click();
                    }
                }
            } catch (e) {}
        }, 700);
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
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            ZStack(alignment: .top) {
                TikTokWebViewRepresentable(webView: controller.webView)
                    .ignoresSafeArea(edges: .bottom)

                if controller.isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color(red: 1.0, green: 0.17, blue: 0.33))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            controller.loadInitialIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: TikTokPortalController.pauseMediaNotification)) { _ in
            controller.pauseAllMedia()
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didActivateNotification)) { _ in
            if disguiseManager.pauseYouTubeOnDisguise {
                controller.suspendAllMedia()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if disguiseManager.isLocked && disguiseManager.pauseYouTubeOnDisguise {
                controller.suspendAllMedia()
            } else if !disguiseManager.isLocked {
                controller.resumeMediaCapability()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didUnlockNotification)) { _ in
            controller.resumeMediaCapability()
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 6) {
            Menu {
                Button { router.switchTo(.reader) } label: { Label("Đọc Truyện AI", systemImage: "book.fill") }
                Button { router.switchTo(.youtube) } label: { Label("YouTube", systemImage: "play.rectangle.fill") }
                Button { router.switchTo(.facebook) } label: { Label("Facebook", systemImage: "f.circle.fill") }
                Button { router.switchTo(.game) } label: { Label("Game Chiến Cơ Đêm", systemImage: "gamecontroller.fill") }
                Divider()
                Button { router.switchTo(.hub) } label: { Label("Màn hình chọn ứng dụng", systemImage: "square.grid.2x2.fill") }
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.14))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }

            Button {
                router.switchTo(.reader)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "book.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("Truyện")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.92))
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Spacer(minLength: 2)

            if controller.isWebBypassMode {
                navIconButton(systemName: "sidebar.left", active: controller.showSidebar, disabled: false) {
                    controller.toggleSidebar()
                }
            }

            Button {
                controller.toggleWebMode()
            } label: {
                Text(controller.isWebBypassMode ? "Web" : "MB")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14))
                    .foregroundStyle(Color.white)
                    .clipShape(Capsule())
            }

            navIconButton(systemName: "chevron.left", active: false, disabled: !controller.canGoBack) {
                controller.goBack()
            }
            navIconButton(systemName: "house.fill", active: false, disabled: false) {
                controller.goHome()
            }
            navIconButton(systemName: "arrow.clockwise", active: false, disabled: false) {
                controller.reload()
            }

            Button {
                disguiseManager.activateDisguise(force: true)
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(red: 0.06, green: 0.06, blue: 0.07))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    private func navIconButton(systemName: String, active: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(active ? Color.white.opacity(0.28) : Color.white.opacity(0.08))
                .foregroundStyle(disabled ? Color.white.opacity(0.28) : Color.white)
                .clipShape(Circle())
        }
        .disabled(disabled)
    }
}
