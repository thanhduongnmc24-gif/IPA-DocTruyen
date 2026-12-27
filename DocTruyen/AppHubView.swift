import SwiftUI
import UIKit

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

    private init() {}

    func switchTo(_ module: AppModule) {
        if module == activeModule {
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        // Đóng băng & giải phóng hoàn toàn mọi module khác (trừ Đọc Truyện AI luôn được giữ sống)
        if module != .youtube {
            YouTubePortalController.shared.freezeAndRelease()
        }
        if module != .tiktok {
            TikTokPortalController.shared.freezeAndRelease()
        }
        if module != .facebook {
            FacebookPortalController.shared.freezeAndRelease()
        }

        // Khởi tạo lười (lazy) duy nhất module sắp mở
        switch module {
        case .youtube:
            YouTubePortalController.shared.activateIfNeeded()
        case .tiktok:
            TikTokPortalController.shared.activateIfNeeded()
        case .facebook:
            FacebookPortalController.shared.activateIfNeeded()
        case .hub, .reader, .game:
            break
        }

        withAnimation(.easeInOut(duration: 0.18)) {
            activeModule = module
        }
    }
}

struct RootHubContainerView: View {
    @ObservedObject private var router = AppHubRouter.shared

    var body: some View {
        ZStack {
            // Đọc Truyện AI luôn được giữ chạy để không mất vị trí đọc, dịch AI hay giọng đọc nền
            ContentView()
                .opacity(router.activeModule == .reader ? 1 : 0)
                .allowsHitTesting(router.activeModule == .reader)
                .accessibilityHidden(router.activeModule != .reader)

            // Chỉ mount đúng 1 module đang dùng; mọi module còn lại bị gỡ khỏi cây giao diện & giải phóng RAM/CPU
            switch router.activeModule {
            case .youtube:
                YouTubePortalView()
                    .transition(.opacity)
            case .tiktok:
                TikTokPortalView()
                    .transition(.opacity)
            case .facebook:
                FacebookPortalView()
                    .transition(.opacity)
            case .game:
                AntiSleepGameView()
                    .transition(.opacity)
            case .hub:
                AppHubLauncherView()
                    .transition(.opacity)
            case .reader:
                EmptyView()
            }
        }
    }
}

// MARK: - Thanh tiến trình mảnh chuẩn app thật (driven by WKWebView.estimatedProgress)

struct PortalProgressBar: View {
    let progress: Double
    let isLoading: Bool
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(progress, 0.04), 1.0)
            Rectangle()
                .fill(tint)
                .frame(width: proxy.size.width * clamped, height: 2.2)
                .animation(.easeOut(duration: 0.2), value: clamped)
        }
        .frame(height: 2.2)
        .opacity(isLoading && progress < 0.995 ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: isLoading)
        .allowsHitTesting(false)
    }
}

// MARK: - Nút nổi thông minh (Assistive Pill) thay thế thanh trình duyệt trên cùng, giúp app con giống app thật 100%

struct PortalFloatingAssistiveDock: View {
    let currentModule: AppHubRouter.AppModule
    let canGoBack: Bool
    let onGoBack: () -> Void
    let onGoHome: () -> Void
    let onReload: () -> Void
    var webModeLabel: String? = nil
    var onToggleWebMode: (() -> Void)? = nil
    var sidebarActive: Bool? = nil
    var onToggleSidebar: (() -> Void)? = nil
    var isLightSurface: Bool = false

    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    @State private var isExpanded: Bool = false
    @State private var isDimmed: Bool = false
    @State private var isDockedRight: Bool = true
    @State private var verticalOffset: CGFloat = -90
    @State private var dragTranslation: CGSize = .zero
    @State private var dimWorkItem: DispatchWorkItem?

    var body: some View {
        GeometryReader { proxy in
            let safeW = proxy.size.width
            let safeH = proxy.size.height
            let minY = -(safeH * 0.36)
            let maxY = safeH * 0.28

            ZStack {
                if isExpanded {
                    Color.black.opacity(0.24)
                        .ignoresSafeArea()
                        .onTapGesture {
                            collapseMenu()
                        }
                        .transition(.opacity)
                }

                VStack {
                    Spacer()
                    HStack {
                        if isDockedRight { Spacer() }

                        if isExpanded {
                            expandedPanel
                                .transition(.scale(scale: 0.86, anchor: isDockedRight ? .trailing : .leading).combined(with: .opacity))
                        } else {
                            collapsedPill
                                .gesture(
                                    DragGesture(minimumDistance: 6)
                                        .onChanged { value in
                                            wakeUpPill()
                                            dragTranslation = value.translation
                                        }
                                        .onEnded { value in
                                            let proposedY = verticalOffset + value.translation.height
                                            let clampedY = min(max(proposedY, minY), maxY)
                                            let currentX = isDockedRight
                                                ? (safeW - 30 + value.translation.width)
                                                : (30 + value.translation.width)
                                            let snapRight = currentX >= safeW * 0.5

                                            withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                                                verticalOffset = clampedY
                                                isDockedRight = snapRight
                                                dragTranslation = .zero
                                            }
                                            scheduleAutoDim()
                                        }
                                )
                        }

                        if !isDockedRight { Spacer() }
                    }
                    .padding(.horizontal, 10)
                    .offset(
                        x: isExpanded ? 0 : dragTranslation.width,
                        y: min(max(verticalOffset + (isExpanded ? 0 : dragTranslation.height), minY), maxY)
                    )
                    Spacer()
                }
            }
        }
        .onAppear {
            scheduleAutoDim()
        }
        .onDisappear {
            dimWorkItem?.cancel()
        }
    }

    private var collapsedPill: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isLightSurface ? Color.black.opacity(0.82) : Color.white.opacity(0.92))

            Circle()
                .fill(Color(red: 0.20, green: 0.78, blue: 0.35))
                .frame(width: 7, height: 7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(isLightSurface ? Color.white.opacity(0.86) : Color(white: 0.14).opacity(0.86))
                .background(.ultraThinMaterial, in: Capsule())
        )
        .overlay(
            Capsule()
                .stroke(isLightSurface ? Color.black.opacity(0.10) : Color.white.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 10, x: 0, y: 4)
        .opacity(isDimmed ? 0.38 : 0.96)
        .animation(.easeInOut(duration: 0.28), value: isDimmed)
        .contentShape(Capsule())
        .onTapGesture(count: 2) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            disguiseManager.activateDisguise(force: true)
        }
        .onTapGesture(count: 1) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            wakeUpPill()
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                isExpanded = true
            }
        }
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Hàng 1: Chuyển nhanh app con
            HStack(spacing: 8) {
                if currentModule != .reader {
                    dockAppChip(title: "Truyện", icon: "book.fill", color: Color(red: 0.94, green: 0.46, blue: 0.15)) {
                        collapseMenu()
                        router.switchTo(.reader)
                    }
                }
                if currentModule != .youtube {
                    dockAppChip(title: "YouTube", icon: "play.fill", color: Color(red: 0.94, green: 0.14, blue: 0.18)) {
                        collapseMenu()
                        router.switchTo(.youtube)
                    }
                }
                if currentModule != .tiktok {
                    dockAppChip(title: "TikTok", icon: "music.note", color: Color(red: 0.98, green: 0.17, blue: 0.36)) {
                        collapseMenu()
                        router.switchTo(.tiktok)
                    }
                }
                if currentModule != .facebook {
                    dockAppChip(title: "Facebook", icon: "f.cursive", color: Color(red: 0.09, green: 0.47, blue: 0.95)) {
                        collapseMenu()
                        router.switchTo(.facebook)
                    }
                }
            }

            // Hàng 2: Điều hướng web + chế độ + về Hub
            HStack(spacing: 7) {
                dockToolButton(icon: "chevron.left", disabled: !canGoBack) {
                    onGoBack()
                    collapseMenu()
                }
                dockToolButton(icon: "house.fill", disabled: false) {
                    onGoHome()
                    collapseMenu()
                }
                dockToolButton(icon: "arrow.clockwise", disabled: false) {
                    onReload()
                    collapseMenu()
                }

                if let onToggleSidebar, let sidebarActive {
                    dockToolButton(icon: "sidebar.left", active: sidebarActive, disabled: false) {
                        onToggleSidebar()
                        collapseMenu()
                    }
                }

                if let webModeLabel, let onToggleWebMode {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onToggleWebMode()
                        collapseMenu()
                    } label: {
                        Text(webModeLabel)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 9)
                            .frame(height: 34)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                dockToolButton(icon: "square.grid.2x2.fill", disabled: false) {
                    collapseMenu()
                    router.switchTo(.hub)
                }
            }

            // Hàng 3: Nút Ngụy trang nhanh + Đóng menu
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    isExpanded = false
                    disguiseManager.activateDisguise(force: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 12, weight: .bold))
                        Text("Ngụy trang ngay")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(Color(red: 0.18, green: 0.78, blue: 0.35))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    collapseMenu()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.14))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: 274)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.10, green: 0.10, blue: 0.12).opacity(0.94))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.42), radius: 20, x: 0, y: 8)
    }

    private func dockAppChip(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(color)
                        .frame(width: 40, height: 40)
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                }
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func dockToolButton(icon: String, active: Bool = false, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(disabled ? Color.white.opacity(0.28) : Color.white)
                .frame(width: 34, height: 34)
                .background(active ? Color.white.opacity(0.28) : Color.white.opacity(0.12))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func collapseMenu() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
            isExpanded = false
        }
        scheduleAutoDim()
    }

    private func wakeUpPill() {
        dimWorkItem?.cancel()
        isDimmed = false
    }

    private func scheduleAutoDim() {
        dimWorkItem?.cancel()
        let item = DispatchWorkItem {
            if !isExpanded {
                isDimmed = true
            }
        }
        dimWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }
}

// MARK: - Hiệu ứng nhấn mượt chuẩn iOS cho thẻ ứng dụng

private struct HubCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// MARK: - Màn hình chọn ứng dụng (Hub Launcher)

struct AppHubLauncherView: View {
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared
    @State private var showDisguiseSettings: Bool = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.10),
                    Color(red: 0.10, green: 0.11, blue: 0.15)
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
                            gradient: [Color(red: 0.97, green: 0.56, blue: 0.16), Color(red: 0.86, green: 0.32, blue: 0.12)]
                        ) {
                            router.switchTo(.reader)
                        }

                        hubAppCard(
                            title: "YouTube",
                            subtitle: "Toàn màn hình chuẩn app • Chặn quảng cáo",
                            icon: "play.fill",
                            gradient: [Color(red: 0.98, green: 0.12, blue: 0.16), Color(red: 0.74, green: 0.05, blue: 0.10)]
                        ) {
                            router.switchTo(.youtube)
                        }

                        hubAppCard(
                            title: "TikTok",
                            subtitle: "Video dọc tràn viền & LIVE • Chặn nhảy app",
                            icon: "music.note",
                            gradient: [Color(red: 0.12, green: 0.86, blue: 0.92), Color(red: 0.98, green: 0.17, blue: 0.36)]
                        ) {
                            router.switchTo(.tiktok)
                        }

                        hubAppCard(
                            title: "Facebook",
                            subtitle: "Giao diện sáng & Reels tối chuẩn iOS",
                            icon: "f.cursive",
                            gradient: [Color(red: 0.11, green: 0.51, blue: 0.98), Color(red: 0.05, green: 0.33, blue: 0.82)]
                        ) {
                            router.switchTo(.facebook)
                        }

                        hubAppCard(
                            title: "2048",
                            subtitle: "Ghép số giải trí chống buồn ngủ • Siêu nhẹ",
                            icon: "number.square.fill",
                            gradient: [Color(red: 0.95, green: 0.68, blue: 0.16), Color(red: 0.90, green: 0.36, blue: 0.18)]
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
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                Text("Tự động đóng băng app không dùng để mượt & mát máy")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.60))
            }

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: gradient,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 54, height: 54)
                        .shadow(color: (gradient.first ?? .clear).opacity(0.32), radius: 8, x: 0, y: 4)

                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 17.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white)
                    Text(subtitle)
                        .font(.system(size: 12.8, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.42))
            }
            .padding(14)
            .background(Color.white.opacity(0.075))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.11), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(HubCardPressStyle())
    }

    private var disguiseStatusFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: disguiseManager.isEnabled ? "lock.shield.fill" : "lock.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(disguiseManager.isEnabled ? Color.green : Color.orange)

            Text(disguiseManager.isEnabled
                 ? "Ngụy trang đang bật • Tự tắt nghe nền & khóa video khi ẩn app"
                 : "Ngụy trang đang tắt • Bấm bánh răng để bật")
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
