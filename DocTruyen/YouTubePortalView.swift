import SwiftUI
import UIKit
import WebKit

@MainActor
final class YouTubePortalController: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = YouTubePortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenYouTubePauseMedia")

    enum YTTab: String, CaseIterable {
        case home
        case shorts
        case subscriptions
        case library
    }

    @Published var activeTab: YTTab = .home
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published private(set) var webView: WKWebView?

    private var refreshControl: UIRefreshControl?
    private var progressObservation: NSKeyValueObservation?
    private var lastVisitedURL: URL?

    private static let ytDarkBG = UIColor(red: 0.059, green: 0.059, blue: 0.059, alpha: 1.0) // #0F0F0F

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

        let playGateScript = WKUserScript(
            source: "(function() {" + Self.playGateJavaScript + "})();",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let nativeHelperScript = WKUserScript(
            source: Self.nativeAppPolishJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(playGateScript)
        config.userContentController.addUserScript(nativeHelperScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsLinkPreview = false
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.scrollView.bounces = true
        wv.scrollView.decelerationRate = .normal
        wv.isOpaque = true
        wv.backgroundColor = Self.ytDarkBG
        wv.scrollView.backgroundColor = Self.ytDarkBG
        wv.navigationDelegate = self

        let rc = UIRefreshControl()
        rc.tintColor = UIColor(red: 1.0, green: 0.0, blue: 0.2, alpha: 1.0)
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

    /// Khởi tạo WebView khi người dùng mở YouTube; tự động khôi phục trang đang xem nếu có
    func activateIfNeeded() {
        guard webView == nil else { return }
        let wv = buildWebView()
        self.webView = wv

        if let saved = lastVisitedURL,
           !(saved.path == "/" || saved.path.isEmpty) {
            let req = URLRequest(url: saved, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            wv.load(req)
        } else {
            selectTab(activeTab)
        }
    }

    /// Đóng băng hoàn toàn & giải phóng tiến trình WebKit của YouTube khỏi RAM/CPU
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
        refreshFreshFeed()
    }

    func selectTab(_ tab: YTTab) {
        activeTab = tab
        guard let wv = webView else { return }
        let ts = Int(Date().timeIntervalSince1970)
        let target: String
        switch tab {
        case .home:
            target = "https://m.youtube.com/?r=\(ts)"
        case .shorts:
            target = "https://m.youtube.com/shorts"
        case .subscriptions:
            target = "https://m.youtube.com/feed/subscriptions"
        case .library:
            target = "https://m.youtube.com/feed/library"
        }
        guard let url = URL(string: target) else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        wv.load(req)
    }

    /// Tải lại trang chủ YouTube bỏ qua cache HTTP/HTML để luôn nhận danh sách video gợi ý mới
    func goHome() {
        selectTab(.home)
    }

    func refreshFreshFeed() {
        guard let wv = webView else { return }
        if let current = wv.url, current.path == "/" || current.path.isEmpty {
            goHome()
        } else {
            wv.reloadFromOrigin()
        }
    }

    func goBack() {
        guard let wv = webView, wv.canGoBack else { return }
        wv.goBack()
    }

    func goForward() {
        guard let wv = webView, wv.canGoForward else { return }
        wv.goForward()
    }

    func reload() {
        refreshFreshFeed()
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

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        estimatedProgress = 1.0
        refreshControl?.endRefreshing()
        syncNavigationState()
        syncTabFromURL(webView.url)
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

    private func syncTabFromURL(_ url: URL?) {
        guard let path = url?.path.lowercased() else { return }
        if path.hasPrefix("/shorts") {
            activeTab = .shorts
        } else if path.contains("/subscriptions") {
            activeTab = .subscriptions
        } else if path.contains("/library") || path.contains("/you") || path.contains("/history") {
            activeTab = .library
        } else if path == "/" || path.isEmpty {
            activeTab = .home
        }
    }

    private static let playGateJavaScript = """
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
    """

    private static let nativeAppPolishJavaScript = """
    (function() {
        if (window.__dtYtNativePolishV2) return;
        window.__dtYtNativePolishV2 = true;

        var style = document.createElement('style');
        style.textContent = [
            'html, body { background-color: #0f0f0f !important; overscroll-behavior-x: none !important; -webkit-tap-highlight-color: transparent !important; }',
            'ytm-pivot-bar-renderer, .pivot-bar-renderer { display: none !important; height: 0 !important; }',
            'ytm-promoted-sparkles-web-renderer, ytm-companion-ad-renderer, ytm-promoted-video-renderer, ytm-statement-banner-renderer, ytm-mealbar-promo-renderer, .ad-container, .ytp-ad-overlay-container, ad-slot-renderer { display: none !important; }',
            'ytm-mobile-topbar-renderer { background: #0f0f0f !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(style);

        function cleanAds() {
            if (document.hidden) return;
            try {
                if (window.__dtMediaLocked) {
                    document.querySelectorAll('video, audio').forEach(function(el) {
                        try { el.pause(); el.muted = true; } catch (e) {}
                    });
                    return;
                }
                var player = document.querySelector('.ad-showing');
                if (!player) return;

                var skipSelectors = [
                    '.ytp-ad-skip-button',
                    '.ytp-ad-skip-button-modern',
                    '.ytp-skip-ad-button',
                    'button.ytp-ad-skip-button-modern'
                ];
                for (var i = 0; i < skipSelectors.length; i++) {
                    var btn = document.querySelector(skipSelectors[i]);
                    if (btn) { btn.click(); }
                }
                var video = player.querySelector('video');
                if (video && isFinite(video.duration) && video.duration > 0) {
                    video.muted = true;
                    video.currentTime = video.duration;
                }
            } catch (e) {}
        }

        var rafPending = false;
        var observer = new MutationObserver(function() {
            if (rafPending) return;
            rafPending = true;
            requestAnimationFrame(function() {
                rafPending = false;
                cleanAds();
            });
        });
        if (document.body) {
            observer.observe(document.body, { childList: true, subtree: true });
        }
        setInterval(cleanAds, 1800);
    })();
    """
}

private struct YouTubeWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct YouTubePortalView: View {
    @ObservedObject private var controller = YouTubePortalController.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    private let ytDark = Color(red: 0.059, green: 0.059, blue: 0.059)

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    if let activeWebView = controller.webView {
                        YouTubeWebViewRepresentable(webView: activeWebView)
                            .id(ObjectIdentifier(activeWebView))
                    } else {
                        ytDark
                    }

                    PortalProgressBar(
                        progress: controller.estimatedProgress,
                        isLoading: controller.isLoading,
                        tint: Color(red: 1.0, green: 0.0, blue: 0.2)
                    )
                }

                nativeYouTubeTabBar
            }
            .background(ytDark.ignoresSafeArea())

            PortalFloatingAssistiveDock(
                currentModule: .youtube,
                canGoBack: controller.canGoBack,
                onGoBack: { controller.goBack() },
                onGoHome: { controller.goHome() },
                onReload: { controller.reload() },
                isLightSurface: false
            )
        }
        .preferredColorScheme(.dark)
        .onAppear {
            controller.activateIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: YouTubePortalController.pauseMediaNotification)) { _ in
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

    private var nativeYouTubeTabBar: some View {
        HStack(spacing: 0) {
            ytTabItem(tab: .home, title: "Trang chủ", icon: "house", activeIcon: "house.fill")
            ytTabItem(tab: .shorts, title: "Shorts", icon: "bolt.horizontal", activeIcon: "bolt.horizontal.fill")
            ytTabItem(tab: .subscriptions, title: "Đăng ký", icon: "play.square.stack", activeIcon: "play.square.stack.fill")
            ytTabItem(tab: .library, title: "Bạn", icon: "person.crop.circle", activeIcon: "person.crop.circle.fill")
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        .background(ytDark.ignoresSafeArea(edges: .bottom))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private func ytTabItem(tab: YouTubePortalController.YTTab, title: String, icon: String, activeIcon: String) -> some View {
        let selected = controller.activeTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            controller.selectTab(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: selected ? activeIcon : icon)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.62))
                Text(title)
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.62))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }
}
