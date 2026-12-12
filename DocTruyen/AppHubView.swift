import SwiftUI

@MainActor
final class AppHubRouter: ObservableObject {
    static let shared = AppHubRouter()

    enum AppModule: String, CaseIterable {
        case hub
        case reader
        case youtube
        case tiktok
        case facebook
        case game
    }

    @Published var activeModule: AppModule = .hub
    @Published var hasLoadedYouTube: Bool = false
    @Published var hasLoadedTikTok: Bool = false
    @Published var hasLoadedFacebook: Bool = false
    @Published var hasLoadedGame: Bool = false

    private init() {}

    func switchTo(_ module: AppModule) {
        if activeModule == .youtube && module != .youtube {
            NotificationCenter.default.post(name: YouTubePortalController.pauseMediaNotification, object: nil)
        }
        if activeModule == .tiktok && module != .tiktok {
            NotificationCenter.default.post(name: TikTokPortalController.pauseMediaNotification, object: nil)
        }
        if activeModule == .facebook && module != .facebook {
            NotificationCenter.default.post(name: FacebookPortalController.pauseMediaNotification, object: nil)
        }
        if activeModule == .game && module != .game {
            NotificationCenter.default.post(name: SpaceShooterGameEngine.pauseNotification, object: nil)
        }

        switch module {
        case .youtube:
            hasLoadedYouTube = true
        case .tiktok:
            hasLoadedTikTok = true
        case .facebook:
            hasLoadedFacebook = true
        case .game:
            hasLoadedGame = true
        case .hub, .reader:
            break
        }

        withAnimation(.easeInOut(duration: 0.16)) {
            activeModule = module
        }
    }
}

struct RootHubContainerView: View {
    @ObservedObject private var router = AppHubRouter.shared

    var body: some View {
        ZStack {
            ContentView()
                .opacity(router.activeModule == .reader ? 1 : 0)
                .allowsHitTesting(router.activeModule == .reader)
                .accessibilityHidden(router.activeModule != .reader)

            if router.hasLoadedYouTube {
                YouTubePortalView()
                    .opacity(router.activeModule == .youtube ? 1 : 0)
                    .allowsHitTesting(router.activeModule == .youtube)
                    .accessibilityHidden(router.activeModule != .youtube)
            }

            if router.hasLoadedTikTok {
                TikTokPortalView()
                    .opacity(router.activeModule == .tiktok ? 1 : 0)
                    .allowsHitTesting(router.activeModule == .tiktok)
                    .accessibilityHidden(router.activeModule != .tiktok)
            }

            if router.hasLoadedFacebook {
                FacebookPortalView()
                    .opacity(router.activeModule == .facebook ? 1 : 0)
                    .allowsHitTesting(router.activeModule == .facebook)
                    .accessibilityHidden(router.activeModule != .facebook)
            }

            if router.hasLoadedGame {
                AntiSleepGameView()
                    .opacity(router.activeModule == .game ? 1 : 0)
                    .allowsHitTesting(router.activeModule == .game)
                    .accessibilityHidden(router.activeModule != .game)
            }

            if router.activeModule == .hub {
                AppHubLauncherView()
                    .transition(.opacity)
            }
        }
    }
}

struct AppHubLauncherView: View {
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared
    @State private var showDisguiseSettings: Bool = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.09, blue: 0.12),
                    Color(red: 0.12, green: 0.13, blue: 0.17)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                topHeaderBar
                    .padding(.top, 10)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        hubAppCard(
                            title: "Đọc Truyện AI",
                            subtitle: "Thư viện Drive • Dịch Gemini • Nghe truyện",
                            icon: "book.pages.fill",
                            gradient: [Color(red: 0.96, green: 0.56, blue: 0.18), Color(red: 0.86, green: 0.34, blue: 0.14)]
                        ) {
                            router.switchTo(.reader)
                        }

                        hubAppCard(
                            title: "YouTube",
                            subtitle: "Xem video mượt • Tự bỏ qua quảng cáo",
                            icon: "play.rectangle.fill",
                            gradient: [Color(red: 0.95, green: 0.18, blue: 0.22), Color(red: 0.72, green: 0.08, blue: 0.14)]
                        ) {
                            router.switchTo(.youtube)
                        }

                        hubAppCard(
                            title: "TikTok",
                            subtitle: "Lướt video & LIVE • Chặn nhảy ra ngoài",
                            icon: "music.note",
                            gradient: [Color(red: 0.15, green: 0.85, blue: 0.92), Color(red: 0.98, green: 0.17, blue: 0.36)]
                        ) {
                            router.switchTo(.tiktok)
                        }

                        hubAppCard(
                            title: "Facebook",
                            subtitle: "Lướt bảng tin, video & Reels ngay trong app",
                            icon: "f.cursive",
                            gradient: [Color(red: 0.12, green: 0.52, blue: 0.98), Color(red: 0.05, green: 0.34, blue: 0.82)]
                        ) {
                            router.switchTo(.facebook)
                        }

                        hubAppCard(
                            title: "Chiến Cơ Đêm",
                            subtitle: "Game bắn phi thuyền 60fps chống buồn ngủ",
                            icon: "gamecontroller.fill",
                            gradient: [Color(red: 0.52, green: 0.22, blue: 0.96), Color(red: 0.08, green: 0.72, blue: 0.92)]
                        ) {
                            router.switchTo(.game)
                        }
                    }
                    .padding(.vertical, 6)
                }

                disguiseStatusFooter
                    .padding(.bottom, 10)
            }
            .padding(.horizontal, 20)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showDisguiseSettings) {
            DisguiseQuickSettingsSheet()
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Chọn ứng dụng")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                Text("Chuyển nhanh qua lại bất cứ lúc nào")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
            }

            Spacer()

            Button {
                showDisguiseSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.12))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }

            Button {
                disguiseManager.activateDisguise(force: true)
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 38, height: 38)
                    .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }
        }
    }

    private func hubAppCard(
        title: String,
        subtitle: String,
        icon: String,
        gradient: [Color],
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 15) {
                ZStack {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: gradient,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 54, height: 54)

                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            .padding(14)
            .background(Color.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var disguiseStatusFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: disguiseManager.isEnabled ? "lock.shield.fill" : "lock.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(disguiseManager.isEnabled ? Color.green : Color.orange)

            Text(disguiseManager.isEnabled
                 ? "Ngụy trang bàn phím đang bật • Gõ mã rồi chạm 2 lần bên phải nút Gọi"
                 : "Ngụy trang bàn phím đang tắt • Bấm bánh răng để bật")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.68))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
