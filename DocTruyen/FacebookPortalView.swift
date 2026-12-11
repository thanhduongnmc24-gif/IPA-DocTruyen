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

    let webView: WKWebView
    private var hasLoadedInitialPage: Bool = false

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        let helperScript = WKUserScript(
            source: Self.webHelperJavaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(helperScript)

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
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
        guard let url = URL(string: "https://m.facebook.com") else { return }
        webView.load(URLRequest(url: url))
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
        pauseAllMedia()
    }

    func resumeMediaCapability() {
        webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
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

    private static let webHelperJavaScript = """
    (function() {
        if (window.__dtFbHelperInstalled) return;
        window.__dtFbHelperInstalled = true;

        var origOpen = window.open;
        window.open = function(url) {
            if (!url) return null;
            var s = String(url).toLowerCase();
            if (s.indexOf('fb://') === 0 || s.indexOf('fb-messenger://') === 0 || s.indexOf('apps.apple.com') !== -1) {
                return null;
            }
            if (origOpen) { window.location.href = url; }
            return null;
        };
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
