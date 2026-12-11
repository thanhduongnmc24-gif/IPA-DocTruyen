import SwiftUI
import UIKit
import WebKit

@MainActor
final class FacebookPortalController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = FacebookPortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenFacebookPauseMedia")

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var isDesktopWebMode: Bool = false

    let webView: WKWebView
    private var hasLoadedInitialPage: Bool = false

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private override init() {
        let config = WKWebViewConfiguration()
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
            source: Self.fbVideoHelperJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(startScript)
        config.userContentController.addUserScript(endScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = false
        wv.customUserAgent = Self.mobileUA
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.isOpaque = true
        wv.backgroundColor = UIColor.white
        wv.scrollView.backgroundColor = UIColor.white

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
        let target = isDesktopWebMode ? "https://www.facebook.com" : "https://m.facebook.com"
        guard let url = URL(string: target) else { return }
        let ua = isDesktopWebMode ? Self.desktopUA : Self.mobileUA
        webView.customUserAgent = ua
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        webView.load(req)
    }

    func toggleWebMode() {
        isDesktopWebMode.toggle()
        goHome()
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
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        let js = """
        (function() {
            window.__dtFbMediaLocked = true;
            document.querySelectorAll('video, audio').forEach(function(el) {
                try { el.pause(); el.muted = true; } catch (e) {}
            });
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func resumeMediaCapability() {
        webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
        let js = """
        (function() {
            window.__dtFbMediaLocked = false;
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

        if let url = navigationAction.request.url, isBlockedRedirectURL(url) {
            decisionHandler(.cancel, preferences)
            return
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
        var origOpen = window.open;
        window.open = function(url) {
            if (!url) return null;
            var s = String(url).toLowerCase();
            if (s.indexOf('fb://') === 0 || s.indexOf('fb-messenger://') === 0 || s.indexOf('apps.apple.com') !== -1 || s.indexOf('itunes.apple.com') !== -1) {
                return null;
            }
            if (origOpen) { window.location.href = url; }
            return null;
        };

        document.addEventListener('click', function(e) {
            var a = e.target && e.target.closest ? e.target.closest('a') : null;
            if (a && a.href) {
                var h = a.href.toLowerCase();
                if (h.indexOf('fb://') === 0 || h.indexOf('fb-messenger://') === 0 || h.indexOf('apps.apple.com') !== -1) {
                    e.preventDefault();
                    e.stopImmediatePropagation();
                }
            }
        }, true);
    })();
    """

    private static let fbVideoHelperJavaScript = """
    (function() {
        if (window.__dtFbVideoHelperInstalled) return;
        window.__dtFbVideoHelperInstalled = true;

        var style = document.createElement('style');
        style.textContent = [
            'video { max-width: 100% !important; background: #000 !important; }',
            '[data-sigil="m-open-in-app-banner"], .m-open-in-app-banner { display: none !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(style);

        function patchVideos() {
            try {
                var videos = document.querySelectorAll('video');
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    if (!v.hasAttribute('playsinline')) {
                        v.setAttribute('playsinline', '');
                    }
                    if (!v.hasAttribute('webkit-playsinline')) {
                        v.setAttribute('webkit-playsinline', '');
                    }
                    if (!v.hasAttribute('controls')) {
                        v.setAttribute('controls', '');
                    }
                    if (window.__dtFbMediaLocked) {
                        try { v.pause(); v.muted = true; } catch (e) {}
                    }
                }
            } catch (e) {}
        }

        function tryExtractDataStoreSrc(el) {
            try {
                var raw = el.getAttribute('data-store');
                if (!raw) return null;
                var parsed = JSON.parse(raw);
                if (parsed && parsed.src && typeof parsed.src === 'string') {
                    return parsed.src;
                }
            } catch (e) {}
            return null;
        }

        document.addEventListener('click', function(e) {
            if (window.__dtFbMediaLocked) return;
            var target = e.target;
            if (!target) return;

            var inlineBox = target.closest ? target.closest('[data-sigil="inlineVideo"], [data-video-id]') : null;
            var directVideo = (target.tagName === 'VIDEO') ? target : (inlineBox ? inlineBox.querySelector('video') : null);

            if (!directVideo && inlineBox) {
                var srcUrl = tryExtractDataStoreSrc(inlineBox);
                if (srcUrl) {
                    e.preventDefault();
                    e.stopPropagation();
                    var v = document.createElement('video');
                    v.src = srcUrl;
                    v.controls = true;
                    v.autoplay = true;
                    v.setAttribute('playsinline', '');
                    v.setAttribute('webkit-playsinline', '');
                    v.style.width = '100%';
                    v.style.maxHeight = '75vh';
                    v.style.backgroundColor = '#000';
                    inlineBox.innerHTML = '';
                    inlineBox.appendChild(v);
                    try { v.play(); } catch (err) {}
                    return;
                }
            }

            if (directVideo) {
                var wasPaused = directVideo.paused;
                setTimeout(function() {
                    if (window.__dtFbMediaLocked) return;
                    if (wasPaused && directVideo.paused) {
                        try {
                            directVideo.setAttribute('playsinline', '');
                            directVideo.setAttribute('webkit-playsinline', '');
                            directVideo.controls = true;
                            directVideo.muted = false;
                            directVideo.play();
                        } catch (err) {}
                    }
                }, 180);
            }
        }, false);

        document.addEventListener('play', function(e) {
            if (window.__dtFbMediaLocked && e.target && typeof e.target.pause === 'function') {
                try { e.target.pause(); e.target.muted = true; } catch (err) {}
            }
        }, true);

        patchVideos();
        setInterval(patchVideos, 900);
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
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            ZStack(alignment: .top) {
                FacebookWebViewRepresentable(webView: controller.webView)
                    .ignoresSafeArea(edges: .bottom)

                if controller.isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.09, green: 0.47, blue: 0.95))
                }
            }
        }
        .background(Color(red: 0.08, green: 0.09, blue: 0.11).ignoresSafeArea())
        .onAppear {
            controller.loadInitialIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: FacebookPortalController.pauseMediaNotification)) { _ in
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
                Button { router.switchTo(.tiktok) } label: { Label("TikTok", systemImage: "music.note") }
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

            Button {
                controller.toggleWebMode()
            } label: {
                Text(controller.isDesktopWebMode ? "Web" : "MB")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14))
                    .foregroundStyle(Color.white)
                    .clipShape(Capsule())
            }

            navIconButton(systemName: "chevron.left", disabled: !controller.canGoBack) {
                controller.goBack()
            }
            navIconButton(systemName: "house.fill", disabled: false) {
                controller.goHome()
            }
            navIconButton(systemName: "arrow.clockwise", disabled: false) {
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
        .background(Color(red: 0.08, green: 0.09, blue: 0.11))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    private func navIconButton(systemName: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.08))
                .foregroundStyle(disabled ? Color.white.opacity(0.28) : Color.white)
                .clipShape(Circle())
        }
        .disabled(disabled)
    }
}
