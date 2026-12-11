import SwiftUI
import WebKit

@MainActor
final class TikTokPortalController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = TikTokPortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenTikTokPauseMedia")

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var isDesktopMode: Bool = true

    let webView: WKWebView
    private var hasLoadedInitialPage: Bool = false

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        let helperScript = WKUserScript(
            source: Self.webHelperJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(helperScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = Self.desktopUA
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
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
        let target = isDesktopMode ? "https://www.tiktok.com/foryou" : "https://www.tiktok.com"
        guard let url = URL(string: target) else { return }
        var request = URLRequest(url: url)
        request.setValue(isDesktopMode ? Self.desktopUA : Self.mobileUA, forHTTPHeaderField: "User-Agent")
        webView.load(request)
    }

    func toggleWebMode() {
        isDesktopMode.toggle()
        webView.configuration.defaultWebpagePreferences.preferredContentMode = isDesktopMode ? .desktop : .mobile
        webView.customUserAgent = isDesktopMode ? Self.desktopUA : Self.mobileUA
        goHome()
    }

    func goBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    func goForward() {
        if webView.canGoForward {
            webView.goForward()
        }
    }

    func reload() {
        webView.reload()
    }

    func pauseAllMedia() {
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
        let path = url.path.lowercased()
        let full = url.absoluteString.lowercased()

        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" {
            return true
        }
        if host.contains("apps.apple.com")
            || host.contains("itunes.apple.com")
            || host.contains("onelink.me")
            || host.contains("link.tiktok.com")
            || host.contains("vm.tiktok.com") && path.contains("download") {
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
        preferences.preferredContentMode = isDesktopMode ? .desktop : .mobile

        if let url = navigationAction.request.url, isBlockedRedirectURL(url) {
            decisionHandler(.cancel, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    // MARK: - WKUIDelegate (chặn popup nhảy sang App Store / mở tab ngoài)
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

    private static let webHelperJavaScript = """
    (function() {
        if (window.__dtTikTokHelperInstalled) return;
        window.__dtTikTokHelperInstalled = true;

        var origOpen = window.open;
        window.open = function(url) {
            if (!url) return null;
            var s = String(url).toLowerCase();
            if (s.indexOf('tiktok://') === 0 || s.indexOf('snssdk') === 0 || s.indexOf('apps.apple.com') !== -1 || s.indexOf('onelink.me') !== -1 || s.indexOf('/download') !== -1) {
                return null;
            }
            if (origOpen) {
                window.location.href = url;
            }
            return null;
        };

        var style = document.createElement('style');
        style.textContent = [
            '[data-e2e="open-app-banner"]',
            '[data-e2e="get-app-button"]',
            '.DivOpenAppBanner',
            '[class*="BottomAppBanner"]',
            '[class*="TopAppBanner"]',
            '[class*="DivOpenApp"]',
            '[class*="GetApp"]',
            'a[href*="onelink.me"]',
            'a[href*="/download"]'
        ].join(',') + ' { display: none !important; pointer-events: none !important; }';
        (document.head || document.documentElement).appendChild(style);

        function dismissOpenAppPopups() {
            try {
                var buttons = document.querySelectorAll('button, div[role="button"], span');
                for (var i = 0; i < buttons.length; i++) {
                    var txt = (buttons[i].innerText || '').trim().toLowerCase();
                    if (txt === 'không phải bây giờ' || txt === 'not now' || txt === 'tiếp tục trên web' || txt === 'continue on web' || txt === 'xem trên web') {
                        buttons[i].click();
                    }
                }
            } catch (e) {}
        }

        setInterval(dismissOpenAppPopups, 1000);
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
                controller.pauseAllMedia()
            }
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 6) {
            Button {
                router.switchTo(.hub)
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.12))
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
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.92))
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Button {
                router.switchTo(.youtube)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("YT")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.92))
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Spacer(minLength: 2)

            Button {
                controller.toggleWebMode()
            } label: {
                Text(controller.isDesktopMode ? "Web" : "Mobile")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14))
                    .foregroundStyle(Color.white)
                    .clipShape(Capsule())
            }

            HStack(spacing: 4) {
                navIconButton(systemName: "chevron.left", disabled: !controller.canGoBack) {
                    controller.goBack()
                }
                navIconButton(systemName: "house.fill", disabled: false) {
                    controller.goHome()
                }
                navIconButton(systemName: "arrow.clockwise", disabled: false) {
                    controller.reload()
                }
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
