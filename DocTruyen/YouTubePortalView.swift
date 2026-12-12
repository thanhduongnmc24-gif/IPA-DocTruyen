import SwiftUI
import UIKit
import WebKit

@MainActor
final class YouTubePortalController: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = YouTubePortalController()
    static let pauseMediaNotification = Notification.Name("DocTruyenYouTubePauseMedia")

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false

    let webView: WKWebView
    private let refreshControl = UIRefreshControl()
    private var hasLoadedInitialPage: Bool = false

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let playGateScript = WKUserScript(
            source: "(function() {" + Self.playGateJavaScript + "})();",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let adHelperScript = WKUserScript(
            source: Self.adSkipJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(playGateScript)
        config.userContentController.addUserScript(adHelperScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.scrollView.bounces = true
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1.0)

        self.webView = wv
        super.init()
        self.webView.navigationDelegate = self

        refreshControl.tintColor = UIColor.systemRed
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        self.webView.scrollView.refreshControl = refreshControl
    }

    @objc private func handlePullToRefresh() {
        refreshFreshFeed()
    }

    func loadInitialIfNeeded() {
        guard !hasLoadedInitialPage else { return }
        hasLoadedInitialPage = true
        goHome()
    }

    /// Tải lại trang chủ YouTube bỏ qua cache HTTP/HTML để luôn nhận danh sách video gợi ý mới
    func goHome() {
        let ts = Int(Date().timeIntervalSince1970)
        guard let url = URL(string: "https://m.youtube.com/?r=\(ts)") else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("no-cache", forHTTPHeaderField: "Pragma")
        webView.load(req)
    }

    func refreshFreshFeed() {
        if let current = webView.url, current.path == "/" || current.path.isEmpty {
            goHome()
        } else {
            webView.reloadFromOrigin()
        }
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
        refreshFreshFeed()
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

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        refreshControl.endRefreshing()
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl.endRefreshing()
        syncNavigationState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl.endRefreshing()
        syncNavigationState()
    }

    private func syncNavigationState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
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

    private static let adSkipJavaScript = """
    (function() {
        if (window.__dtYtHelperInstalled) return;
        window.__dtYtHelperInstalled = true;

        var style = document.createElement('style');
        style.textContent = [
            'ytm-promoted-sparkles-web-renderer',
            'ytm-companion-ad-renderer',
            'ytm-promoted-video-renderer',
            'ytm-statement-banner-renderer',
            '.ad-container',
            '.ytp-ad-overlay-container',
            'ad-slot-renderer'
        ].join(',') + ' { display: none !important; }';
        (document.head || document.documentElement).appendChild(style);

        function cleanAds() {
            try {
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
                var player = document.querySelector('.ad-showing');
                if (player) {
                    var video = player.querySelector('video');
                    if (video && isFinite(video.duration) && video.duration > 0) {
                        video.muted = true;
                        video.currentTime = video.duration;
                    }
                }
            } catch (e) {}
        }

        setInterval(cleanAds, 650);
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
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            ZStack(alignment: .top) {
                YouTubeWebViewRepresentable(webView: controller.webView)
                    .ignoresSafeArea(edges: .bottom)

                if controller.isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.red)
                }
            }
        }
        .background(Color(red: 0.06, green: 0.06, blue: 0.07).ignoresSafeArea())
        .onAppear {
            controller.loadInitialIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: YouTubePortalController.pauseMediaNotification)) { _ in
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
                Button { router.switchTo(.tiktok) } label: { Label("TikTok", systemImage: "music.note") }
                Button { router.switchTo(.facebook) } label: { Label("Facebook", systemImage: "f.circle.fill") }
                Button { router.switchTo(.game) } label: { Label("Game Chiến Cơ Đêm", systemImage: "gamecontroller.fill") }
                Divider()
                Button { router.switchTo(.hub) } label: { Label("Màn hình chọn ứng dụng", systemImage: "square.grid.2x2.fill") }
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 30, height: 30)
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

            Button {
                router.switchTo(.tiktok)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "music.note")
                        .font(.system(size: 10, weight: .bold))
                    Text("TikTok")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color(red: 0.96, green: 0.17, blue: 0.36))
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Spacer(minLength: 4)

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
                    .frame(width: 30, height: 30)
                    .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(red: 0.08, green: 0.08, blue: 0.09))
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
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.08))
                .foregroundStyle(disabled ? Color.white.opacity(0.28) : Color.white)
                .clipShape(Circle())
        }
        .disabled(disabled)
    }
}
