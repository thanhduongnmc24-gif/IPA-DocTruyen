import SwiftUI
import UIKit
import PhotosUI

private struct ReaderParagraphItem: Identifiable, Equatable {
    let id: Int
    let text: String
}

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
    @ObservedObject private var speechManager = StorySpeechManager.shared
    @ObservedObject private var downloader = StoryDownloaderManager.shared
    @State private var selectedFolderCoverPhotoItem: PhotosPickerItem?

    var body: some View {
        let palette = ThemePalette.forTheme(viewModel.readerTheme)

        ZStack(alignment: .bottom) {
            palette.background
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar(palette: palette)

                if !viewModel.errorMessage.isEmpty {
                    errorBanner
                }

                if viewModel.isLoading {
                    loadingStateView(palette: palette)
                } else {
                    mainBodyContent(palette: palette)
                }
            }

            if viewModel.screenMode == .reader && viewModel.showSpeechControls {
                VStack(spacing: 8) {
                    if speechManager.isSpeaking && viewModel.didUserScrollWhileSpeechActive {
                        speechResyncPill(palette: palette)
                    }
                    readerFloatingUtilityBar(palette: palette)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            if !viewModel.toastMessage.isEmpty {
                toastCapsule
                    .padding(.bottom, (viewModel.screenMode == .reader && viewModel.showSpeechControls) ? 124 : 24)
            }
        }
        .sheet(isPresented: $viewModel.showSettingsSheet) {
            SettingsSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showDownloaderSheet) {
            StoryDownloaderSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showTranslationPopup) {
            TranslationRangeSheetView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.tocVisible) {
            TableOfContentsSheetView(viewModel: viewModel)
        }
        .onChange(of: selectedFolderCoverPhotoItem) { newItem in
            guard let newItem else { return }
            let targetFolderId = viewModel.currentFolder.id
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    _ = await viewModel.uploadFolderCoverImage(folderId: targetFolderId, rawImageData: data)
                } else {
                    viewModel.showToast("Không đọc được file ảnh vừa chọn.")
                }
                selectedFolderCoverPhotoItem = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didActivateNotification)) { _ in
            if viewModel.isAutoScrolling {
                viewModel.isAutoScrolling = false
            }
            StorySpeechManager.shared.stopAndDeactivateBackgroundAudio()
            viewModel.updateKeepAwakeState()
        }
    }

    @ViewBuilder
    private func mainBodyContent(palette: ThemePalette) -> some View {
        switch viewModel.screenMode {
        case .folders:
            foldersContentView(palette: palette)
        case .chapters:
            chaptersContentView(palette: palette)
        case .reader:
            readerContentView(palette: palette)
        }
    }

    private func speechResyncPill(palette: ThemePalette) -> some View {
        Button {
            viewModel.resumeAutoFollowSpeech()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path")
                    .font(.system(size: 11, weight: .bold))
                Text("Về đoạn đang đọc")
                    .font(.system(size: 12, weight: .bold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(palette.accent)
            .foregroundStyle(Color.white)
            .clipShape(Capsule())
            .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 3)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Thanh điều khiển nổi Nghe truyện AI + Hẹn giờ tắt (5, 10, 15, 30, 45, 60 phút)
    private func readerFloatingUtilityBar(palette: ThemePalette) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                speechTransportButtons(palette: palette)
                speechVoiceSelectorMenu(palette: palette)
                Spacer(minLength: 4)
                speechSpeedControls(palette: palette)
                speechCloseButton(palette: palette)
            }

            Rectangle()
                .fill(palette.border.opacity(0.65))
                .frame(height: 0.5)

            speechSleepTimerRow(palette: palette)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(palette.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)
    }

    private func speechSleepTimerRow(palette: ThemePalette) -> some View {
        let isActive: Bool = speechManager.isSleepTimerActive
        let iconName: String = isActive ? "timer" : "moon.zzz.fill"
        let labelText: String = isActive ? speechManager.formattedSleepTimerCountdown : "Hẹn giờ"
        let labelColor: Color = isActive ? Color.orange : palette.secondaryText

        return HStack(spacing: 5) {
            Menu {
                ForEach(StorySpeechManager.sleepTimerPresets, id: \.self) { mins in
                    Button {
                        speechManager.setSleepTimer(minutes: mins)
                        viewModel.showToast("Đã hẹn giờ tắt nghe truyện sau \(mins) phút")
                    } label: {
                        Text("\(mins) phút")
                    }
                }
                if isActive {
                    Button(role: .destructive) {
                        speechManager.setSleepTimer(minutes: nil)
                        viewModel.showToast("Đã hủy hẹn giờ tắt nghe truyện")
                    } label: {
                        Text("Tắt hẹn giờ")
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: iconName)
                        .font(.system(size: 11, weight: .bold))
                    Text(labelText)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundStyle(labelColor)
                .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 2)

            HStack(spacing: 4) {
                ForEach(StorySpeechManager.sleepTimerPresets, id: \.self) { mins in
                    sleepTimerPresetButton(minutes: mins, palette: palette)
                }

                if isActive {
                    Button {
                        speechManager.setSleepTimer(minutes: nil)
                        viewModel.showToast("Đã hủy hẹn giờ tắt nghe truyện")
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 20, height: 20)
                            .background(Color.orange.opacity(0.18))
                            .foregroundStyle(Color.orange)
                            .clipShape(Circle())
                    }
                }
            }
        }
    }

    private func sleepTimerPresetButton(minutes: Int, palette: ThemePalette) -> some View {
        let isSelected: Bool = speechManager.isSleepTimerActive && (speechManager.activeSleepTimerMinutes == minutes)
        let bgColor: Color = isSelected ? Color.orange : palette.accent.opacity(0.13)
        let fgColor: Color = isSelected ? Color.white : palette.primaryText

        return Button {
            if isSelected {
                speechManager.setSleepTimer(minutes: nil)
                viewModel.showToast("Đã hủy hẹn giờ tắt nghe truyện")
            } else {
                speechManager.setSleepTimer(minutes: minutes)
                viewModel.showToast("Đã hẹn giờ tắt nghe truyện sau \(minutes) phút")
            }
        } label: {
            Text("\(minutes)p")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(bgColor)
                .foregroundStyle(fgColor)
                .clipShape(Capsule())
        }
    }

    private func speechTransportButtons(palette: ThemePalette) -> some View {
        let isPlayingNow = speechManager.isSpeaking && !speechManager.isPaused
        let playIcon = isPlayingNow ? "pause.fill" : "play.fill"

        return HStack(spacing: 6) {
            Button {
                speechManager.skipBackwardChunk()
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }

            Button {
                viewModel.toggleSpeechPlayback()
            } label: {
                ZStack {
                    if speechManager.isBuffering {
                        ProgressView()
                            .tint(Color.white)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: playIcon)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                }
                .frame(width: 34, height: 34)
                .background(palette.accent)
                .clipShape(Circle())
            }

            Button {
                speechManager.skipForwardChunk()
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }
        }
    }

    private func speechVoiceSelectorMenu(palette: ThemePalette) -> some View {
        let currentChunk = min(speechManager.currentChunkIndex + 1, max(speechManager.totalChunks, 1))
        let totalChunks = max(speechManager.totalChunks, 1)

        return Menu {
            ForEach(StoryVoiceChoice.allCases) { voice in
                Button {
                    speechManager.selectVoice(voice)
                } label: {
                    Text(voice.displayName)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(speechManager.selectedVoiceChoice.shortName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.accent)
                }
                Text("Đoạn \(currentChunk)/\(totalChunks)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private func speechSpeedControls(palette: ThemePalette) -> some View {
        let speedLabel = String(format: "%.1fx", speechManager.playbackSpeedMultiplier)

        return HStack(spacing: 4) {
            Button {
                speechManager.adjustSpeed(delta: -0.1)
            } label: {
                Text("-")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }

            Text(speedLabel)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .frame(width: 34)

            Button {
                speechManager.adjustSpeed(delta: 0.1)
            } label: {
                Text("+")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }
        }
    }

    private func speechCloseButton(palette: ThemePalette) -> some View {
        Button {
            viewModel.stopSpeechPlayback()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Color.secondary.opacity(0.16))
                .foregroundStyle(palette.secondaryText)
                .clipShape(Circle())
        }
    }

    // MARK: - Top Navigation Header (Tách riêng 3 hàm để biên dịch tức thì)
    @ViewBuilder
    private func headerBar(palette: ThemePalette) -> some View {
        if viewModel.screenMode == .reader {
            readerHeaderBar(palette: palette)
        } else if viewModel.screenMode == .chapters {
            minimalChapterOverviewHeaderBar(palette: palette)
        } else if viewModel.screenMode == .folders && !viewModel.canNavigateBack {
            rootLibraryHeaderBar(palette: palette)
        } else {
            subFolderHeaderBar(palette: palette)
        }
    }

    private func appSwitcherMenu(palette: ThemePalette, compact: Bool) -> some View {
        let size: CGFloat = compact ? 28 : 36
        let iconSize: CGFloat = compact ? 12 : 14

        return Menu {
            Button {
                AppHubRouter.shared.switchTo(.youtube)
            } label: {
                Label("Chuyển sang YouTube", systemImage: "play.rectangle.fill")
            }

            Button {
                AppHubRouter.shared.switchTo(.tiktok)
            } label: {
                Label("Chuyển sang TikTok", systemImage: "music.note")
            }

            Button {
                AppHubRouter.shared.switchTo(.facebook)
            } label: {
                Label("Chuyển sang Facebook", systemImage: "f.circle.fill")
            }

            Button {
                AppHubRouter.shared.switchTo(.game)
            } label: {
                Label("Game 2048", systemImage: "number.square.fill")
            }

            Button {
                AppHubRouter.shared.switchTo(.hub)
            } label: {
                Label("Màn hình chọn ứng dụng", systemImage: "square.grid.2x2.fill")
            }

            Divider()

            Button {
                DialerDisguiseManager.shared.activateDisguise(force: true)
            } label: {
                Label("Ẩn sang bàn phím ngay", systemImage: "phone.fill")
            }
        } label: {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: iconSize, weight: .bold))
                .frame(width: size, height: size)
                .background(compact ? palette.accent.opacity(0.14) : palette.cardBackground)
                .foregroundStyle(compact ? palette.accent : palette.primaryText)
                .overlay(
                    Circle()
                        .stroke(compact ? Color.clear : palette.border, lineWidth: compact ? 0 : 1)
                )
                .clipShape(Circle())
        }
    }

    private func minimalChapterOverviewHeaderBar(palette: ThemePalette) -> some View {
        HStack {
            Button {
                Task { await viewModel.navigateBack() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(palette.accent)
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }
            Spacer()
            appSwitcherMenu(palette: palette, compact: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.background)
    }

    private func readerHeaderBar(palette: ThemePalette) -> some View {
        let _ = viewModel.translatedRevisionTrigger

        return HStack(spacing: 5) {
            Button {
                Task { await viewModel.navigateBack() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }

            appSwitcherMenu(palette: palette, compact: true)

            Text(viewModel.selectedChapter?.cleanChapterName ?? "Đang đọc")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(max(viewModel.currentChapterIndex + 1, 1))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryText)

            readerHeaderActionButtons(palette: palette)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(palette.headerBackground)
        .overlay(
            Rectangle()
                .fill(palette.border.opacity(0.7))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    private func readerHeaderActionButtons(palette: ThemePalette) -> some View {
        let scrollIcon = viewModel.isAutoScrolling ? "pause.fill" : "chevron.down.2"
        let scrollBg: Color = viewModel.isAutoScrolling ? palette.accent : palette.accent.opacity(0.14)
        let scrollFg: Color = viewModel.isAutoScrolling ? Color.white : palette.accent

        let speechIcon = speechManager.isSpeaking ? "speaker.wave.2.fill" : "headphones"
        let speechBg: Color = speechManager.isSpeaking ? palette.accent : palette.accent.opacity(0.14)
        let speechFg: Color = speechManager.isSpeaking ? Color.white : palette.accent

        let translateLabel = viewModel.isTranslatingBatch
            ? "\(viewModel.translationProgressCount)/\(viewModel.translationTotalCount)"
            : "Dịch"

        return HStack(spacing: 5) {
            Button {
                viewModel.showDownloaderSheet = true
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(downloader.isWorking ? Color.orange : palette.accent.opacity(0.14))
                    .foregroundStyle(downloader.isWorking ? Color.white : palette.accent)
                    .clipShape(Circle())
            }

            Button {
                viewModel.toggleAutoScroll()
            } label: {
                Image(systemName: scrollIcon)
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(scrollBg)
                    .foregroundStyle(scrollFg)
                    .clipShape(Circle())
            }

            Button {
                viewModel.toggleSpeechPlayback()
            } label: {
                Image(systemName: speechIcon)
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(speechBg)
                    .foregroundStyle(speechFg)
                    .clipShape(Circle())
            }

            Button {
                viewModel.prepareAndOpenTranslationPopup()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .bold))
                    Text(translateLabel)
                        .font(.system(size: 11, weight: .bold))
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange)
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Button {
                viewModel.openTableOfContents()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }

            Button {
                viewModel.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(palette.accent.opacity(0.14))
                    .foregroundStyle(palette.accent)
                    .clipShape(Circle())
            }
        }
    }

    private func rootLibraryHeaderBar(palette: ThemePalette) -> some View {
        let layoutIcon = viewModel.folderLayoutMode == .grid ? "list.bullet" : "square.grid.3x3.fill"

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                appSwitcherMenu(palette: palette, compact: false)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    TextField("Tìm truyện chữ, tác giả...", text: $viewModel.searchQuery)
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryText)
                    if !viewModel.searchQuery.isEmpty {
                        Button {
                            viewModel.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.cardBackground)
                .overlay(
                    Capsule()
                        .stroke(palette.border, lineWidth: 1)
                )
                .clipShape(Capsule())

                Button {
                    viewModel.showDownloaderSheet = true
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(downloader.isWorking ? Color.orange : palette.accent)
                        .foregroundStyle(Color.white)
                        .clipShape(Circle())
                }

                Button {
                    viewModel.folderLayoutMode = (viewModel.folderLayoutMode == .grid) ? .list : .grid
                } label: {
                    Image(systemName: layoutIcon)
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(palette.cardBackground)
                        .foregroundStyle(palette.primaryText)
                        .overlay(Circle().stroke(palette.border, lineWidth: 1))
                        .clipShape(Circle())
                }

                Button {
                    viewModel.showSettingsSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(palette.cardBackground)
                        .foregroundStyle(palette.primaryText)
                        .overlay(Circle().stroke(palette.border, lineWidth: 1))
                        .clipShape(Circle())
                }
            }

            // Hàng chip lọc Thể loại & Trạng thái dịch giống giao diện kho truyện hiện đại
            genreFilterChipsRow(palette: palette)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(palette.headerBackground)
        .overlay(
            Rectangle()
                .fill(palette.border.opacity(0.6))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    private func genreFilterChipsRow(palette: ThemePalette) -> some View {
        let genres = viewModel.availableGenreFilters
        let activeTint: Color = (viewModel.readerTheme == .midnight)
            ? Color(red: 0.68, green: 0.96, blue: 0.16)
            : palette.accent
        let activeText: Color = (viewModel.readerTheme == .midnight) ? Color.black : Color.white

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(genres, id: \.self) { genre in
                    let isSelected = (viewModel.selectedGenreFilter == genre)
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            viewModel.selectedGenreFilter = genre
                        }
                    } label: {
                        Text(genre)
                            .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(isSelected ? activeTint : palette.cardBackground)
                            .foregroundStyle(isSelected ? activeText : palette.primaryText)
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? Color.clear : palette.border, lineWidth: 1)
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func backgroundDownloadStatusBar(palette: ThemePalette) -> some View {
        Button {
            viewModel.showDownloaderSheet = true
        } label: {
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.75)
                    .tint(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Đang tải ngầm (\(downloader.progressCompleted)/\(max(downloader.progressTotal, 1)))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.primaryText)
                    if !downloader.statusText.isEmpty {
                        Text(downloader.statusText)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text("Xem")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.orange)
                    .foregroundStyle(Color.white)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.14))
            .overlay(
                Rectangle()
                    .fill(Color.orange.opacity(0.35))
                    .frame(height: 1),
                alignment: .bottom
            )
        }
        .buttonStyle(.plain)
    }

    private func subFolderHeaderBar(palette: ThemePalette) -> some View {
        let _ = viewModel.translatedRevisionTrigger
        let translatedCount = LocalChapterStorage.shared.translatedCount(in: viewModel.chapters)
        let syncedCount = LocalChapterStorage.shared.driveSyncedCount(in: viewModel.chapters)
        let translateBtnText = viewModel.isTranslatingBatch
            ? "\(viewModel.translationProgressCount)/\(viewModel.translationTotalCount)"
            : "Dịch AI"
        let placeholder = viewModel.screenMode == .folders
            ? "Tìm tên bộ truyện..."
            : "Tìm số chương hoặc tên chương..."

        return VStack(alignment: .leading, spacing: 8) {
            // Hàng 1: Nút quay lại + các nút công cụ (Ảnh bìa, Dịch AI, Tải truyện, Cài đặt)
            HStack(spacing: 8) {
                if viewModel.canNavigateBack {
                    Button {
                        Task { await viewModel.navigateBack() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                            .frame(width: 36, height: 36)
                            .background(palette.accent)
                            .foregroundStyle(Color.white)
                            .clipShape(Circle())
                    }
                }

                Spacer(minLength: 6)

                if viewModel.screenMode == .chapters {
                    PhotosPicker(selection: $selectedFolderCoverPhotoItem, matching: .images) {
                        Group {
                            if viewModel.isUploadingFolderCover {
                                ProgressView()
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "photo.badge.plus")
                                    .font(.system(size: 14, weight: .bold))
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(palette.accent.opacity(0.15))
                        .foregroundStyle(palette.accent)
                        .clipShape(Circle())
                    }
                    .disabled(viewModel.isUploadingFolderCover)
                }

                if viewModel.screenMode == .chapters && !viewModel.chapters.isEmpty {
                    Button {
                        viewModel.prepareAndOpenTranslationPopup()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                            Text(translateBtnText)
                        }
                        .font(.caption.weight(.bold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.orange)
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                    }
                }

                Button {
                    viewModel.showDownloaderSheet = true
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(downloader.isWorking ? Color.orange : palette.accent.opacity(0.15))
                        .foregroundStyle(downloader.isWorking ? Color.white : palette.accent)
                        .clipShape(Circle())
                }

                Button {
                    viewModel.showSettingsSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36)
                        .background(palette.accent.opacity(0.15))
                        .foregroundStyle(palette.accent)
                        .clipShape(Circle())
                }
            }

            // Hàng 2: Tên truyện hiển thị trọn vẹn (tối đa 2 dòng) + dòng thống kê 1 hàng gọn gàng
            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.currentFolder.name)
                    .font(.title3.weight(.heavy))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if viewModel.screenMode == .chapters {
                    Text("\(viewModel.chapters.count) chương • Đã dịch: \(translatedCount) • Lên Drive: \(syncedCount)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Hàng 3: Ô tìm kiếm
            searchFieldBox(placeholder: placeholder, palette: palette)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(palette.headerBackground)
        .overlay(
            Rectangle()
                .fill(palette.border)
                .frame(height: 1),
            alignment: .bottom
        )
    }

    private func searchFieldBox(placeholder: String, palette: ThemePalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.secondaryText)
            TextField(placeholder, text: $viewModel.searchQuery)
                .font(.subheadline)
                .foregroundStyle(palette.primaryText)

            if !viewModel.searchQuery.isEmpty {
                Button {
                    viewModel.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(palette.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Folders View (3-Column Poster Grid & List)
    @ViewBuilder
    private func foldersContentView(palette: ThemePalette) -> some View {
        let _ = viewModel.coverRevisionTrigger
        let _ = viewModel.storyMetadataRevision
        let items = viewModel.filteredFolders

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(viewModel.selectedGenreFilter == "Tất cả" ? "Kho truyện của bạn" : viewModel.selectedGenreFilter)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Text("\(items.count) truyện")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.cardBackground)
                        .overlay(Capsule().stroke(palette.border, lineWidth: 0.8))
                        .clipShape(Capsule())
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                if items.isEmpty {
                    emptyStateView(
                        icon: "books.vertical",
                        title: "Không tìm thấy bộ truyện nào",
                        subtitle: viewModel.selectedGenreFilter == "Tất cả"
                            ? "Hãy vuốt xuống để tải lại hoặc kiểm tra cài đặt Google Drive."
                            : "Thử chọn mục \"Tất cả\" hoặc xóa từ khóa tìm kiếm.",
                        palette: palette
                    )
                } else if viewModel.folderLayoutMode == .grid {
                    let columns = [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)
                    ]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(items) { folder in
                            folderPosterCard(folder: folder, palette: palette)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 20)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { folder in
                            folderListRow(folder: folder, palette: palette)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 20)
                }
            }
        }
        .refreshable {
            await viewModel.refreshCurrentFolder()
        }
    }

    @ViewBuilder
    private func storyCoverThumbnail(folder: DriveItem, palette: ThemePalette) -> some View {
        if let localImage = LocalChapterStorage.shared.loadCachedCoverImage(for: folder.id) {
            Image(uiImage: localImage)
                .resizable()
                .scaledToFill()
        } else if let coverUrl = folder.coverUrl,
                  !coverUrl.hasPrefix("local://"),
                  let url = URL(string: coverUrl) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    defaultCoverPlaceholder(palette: palette)
                }
            }
        } else {
            defaultCoverPlaceholder(palette: palette)
        }
    }

    private func folderPosterCard(folder: DriveItem, palette: ThemePalette) -> some View {
        let saved = viewModel.readingStates[folder.id]
        let meta = StoryMetadataStore.shared.metadata(forFolderId: folder.id)
        let displayTitle = (meta?.title.isEmpty == false) ? meta!.title : folder.name

        let topBadgeInfo: (text: String, isGreen: Bool)? = {
            if let meta {
                if meta.effectiveIsTranslationCompleted {
                    return ("✓ Đã dịch", true)
                }
                if meta.translatedChaptersCount > 0 && meta.totalChaptersCount > 0 {
                    return ("Dịch \(meta.translatedChaptersCount)/\(meta.totalChaptersCount)", false)
                }
                if !meta.status.isEmpty {
                    return (meta.status, false)
                }
            }
            return nil
        }()

        let bottomOverlayText: String? = {
            if let savedChap = saved?.chapterName, !savedChap.isEmpty {
                return savedChap.replacingOccurrences(of: ".txt", with: "")
            }
            if let total = meta?.totalChaptersCount, total > 0 {
                return "\(total) chương"
            }
            if let chapText = meta?.chapterCountText, !chapText.isEmpty {
                return chapText.lowercased().contains("chương") ? chapText : "\(chapText) chương"
            }
            return nil
        }()

        return Button {
            Task { await viewModel.openFolder(folder) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .bottomLeading) {
                        storyCoverThumbnail(folder: folder, palette: palette)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()

                        LinearGradient(
                            colors: [Color.clear, Color.clear, Color.black.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )

                        if let badge = topBadgeInfo {
                            VStack {
                                HStack {
                                    Text(badge.text)
                                        .font(.system(size: 9, weight: .bold))
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(badge.isGreen ? Color.green.opacity(0.88) : Color.black.opacity(0.62))
                                        .foregroundStyle(Color.white)
                                        .clipShape(Capsule())
                                    Spacer(minLength: 2)
                                }
                                Spacer()
                            }
                            .padding(6)
                        }

                        if let bottomText = bottomOverlayText {
                            Text(bottomText)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.95))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 6)
                                .padding(.bottom, 6)
                        }
                    }
                }
                .aspectRatio(0.68, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .stroke(palette.border.opacity(0.6), lineWidth: 0.6)
                )

                Text(displayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private func folderListRow(folder: DriveItem, palette: ThemePalette) -> some View {
        let saved = viewModel.readingStates[folder.id]
        let meta = StoryMetadataStore.shared.metadata(forFolderId: folder.id)
        let displayTitle = (meta?.title.isEmpty == false) ? meta!.title : folder.name

        return Button {
            Task { await viewModel.openFolder(folder) }
        } label: {
            HStack(spacing: 12) {
                storyCoverThumbnail(folder: folder, palette: palette)
                    .frame(width: 62, height: 86)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 5) {
                    Text(displayTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let author = meta?.author, !author.isEmpty {
                        Text(author)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        if let meta, meta.effectiveIsTranslationCompleted {
                            Text("✓ Đã dịch xong")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16))
                                .foregroundStyle(Color.green)
                                .clipShape(Capsule())
                        } else if let meta, meta.translatedChaptersCount > 0, meta.totalChaptersCount > 0 {
                            Text("Dịch \(meta.translatedChaptersCount)/\(meta.totalChaptersCount)")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16))
                                .foregroundStyle(Color.orange)
                                .clipShape(Capsule())
                        }

                        if let savedChap = saved?.chapterName {
                            Label(savedChap.replacingOccurrences(of: ".txt", with: ""), systemImage: "bookmark.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(11)
            .background(palette.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(palette.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private func defaultCoverPlaceholder(palette: ThemePalette) -> some View {
        ZStack {
            LinearGradient(
                colors: [palette.accent.opacity(0.22), palette.border],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "book.closed.fill")
                .font(.system(size: 34))
                .foregroundStyle(palette.accent)
        }
    }

    // MARK: - Chapters List View
    private var activeChapterIdForCurrentList: String? {
        if let selId = viewModel.selectedChapter?.id,
           viewModel.chapters.contains(where: { $0.id == selId }) {
            return selId
        }
        return viewModel.currentStorySavedState?.chapterId
    }

    private func scrollChapterListToTop(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            proxy.scrollTo("CHAPTERS_TOP_ANCHOR", anchor: .top)
        }
    }

    @ViewBuilder
    private func continueReadingChapterCard(savedChapterId: String, palette: ThemePalette) -> some View {
        if let idx = viewModel.chapters.firstIndex(where: { $0.id == savedChapterId }) {
            let chapter = viewModel.chapters[idx]
            let savedPercent: Int = {
                if let st = viewModel.currentStorySavedState, st.chapterId == chapter.id, st.scrollRatio > 0.01 {
                    return min(99, max(1, Int((st.scrollRatio * 100.0).rounded())))
                }
                return 0
            }()

            Button {
                Task { await viewModel.openChapter(chapter) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 34, height: 34)
                        .background(palette.accent)
                        .foregroundStyle(Color.white)
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Đang đọc • Chương \(idx + 1)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(palette.accent)
                            if savedPercent > 0 {
                                Text("\(savedPercent)%")
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.accent.opacity(0.16))
                                    .foregroundStyle(palette.accent)
                                    .clipShape(Capsule())
                            }
                        }

                        Text(chapter.cleanChapterName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.primaryText)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text("Đọc tiếp")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.accent)
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(palette.accent.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(palette.accent, lineWidth: 1.2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func chaptersContentView(palette: ThemePalette) -> some View {
        let _ = viewModel.translatedRevisionTrigger
        let savedChapterId = activeChapterIdForCurrentList
        let isSearching = !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 9) {
                    Color.clear
                        .frame(height: 1)
                        .id("CHAPTERS_TOP_ANCHOR")

                    StoryOverviewCardView(viewModel: viewModel, palette: palette)

                    searchFieldBox(placeholder: "Tìm số chương hoặc tên chương...", palette: palette)
                        .padding(.vertical, 2)

                    if !isSearching, let savedChapterId {
                        continueReadingChapterCard(savedChapterId: savedChapterId, palette: palette)
                            .padding(.bottom, 2)
                    }

                    ForEach(Array(viewModel.filteredChapters.enumerated()), id: \.element.id) { idx, chapter in
                        chapterRowItem(idx: idx, chapter: chapter, savedChapterId: savedChapterId, palette: palette)
                    }
                }
                .padding(14)
            }
            .refreshable {
                await viewModel.refreshCurrentFolder()
            }
            .onAppear {
                scrollChapterListToTop(proxy)
            }
        }
    }

    private func chapterRowItem(idx: Int, chapter: DriveItem, savedChapterId: String?, palette: ThemePalette) -> some View {
        let isActive = (viewModel.selectedChapter?.id == chapter.id) || (savedChapterId == chapter.id)
        let isTranslated = LocalChapterStorage.shared.isChapterTranslated(chapter.id)
        let isSyncedToDrive = LocalChapterStorage.shared.isChapterSyncedToDrive(chapter.id)
        let isCachedOffline = LocalChapterStorage.shared.hasLocalFile(for: chapter.id)

        let savedPercent: Int = {
            if let st = viewModel.currentStorySavedState, st.chapterId == chapter.id, st.scrollRatio > 0.01 {
                return min(99, max(1, Int((st.scrollRatio * 100.0).rounded())))
            }
            return 0
        }()

        let activeSubLabel: String = savedPercent > 0
            ? "Đang đọc dở (\(savedPercent)%) • Đã lưu vị trí"
            : "Đang đọc dở (Đã lưu trong máy)"

        let badgeBg: Color = isActive ? palette.accent : palette.border.opacity(0.45)
        let badgeFg: Color = isActive ? Color.white : palette.secondaryText
        let titleFg: Color = isActive ? palette.accent : palette.primaryText
        let cardBg: Color = isActive ? palette.accent.opacity(0.10) : palette.cardBackground
        let borderFg: Color = isActive ? palette.accent : palette.border

        return Button {
            Task { await viewModel.openChapter(chapter) }
        } label: {
            HStack(spacing: 12) {
                Text("\(idx + 1)")
                    .font(.caption.weight(.bold))
                    .frame(width: 34, height: 34)
                    .background(badgeBg)
                    .foregroundStyle(badgeFg)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 5) {
                    Text(chapter.cleanChapterName)
                        .font(.subheadline.weight(isActive ? .bold : .medium))
                        .foregroundStyle(titleFg)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if isActive || isCachedOffline || isSyncedToDrive || isTranslated {
                        HStack(spacing: 6) {
                            if isActive {
                                Text(activeSubLabel)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                            } else if isCachedOffline {
                                Text("Đã lưu sẵn trong máy")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            if isSyncedToDrive {
                                HStack(spacing: 3) {
                                    Image(systemName: "icloud.fill")
                                    Text("Đã lên Drive")
                                }
                                .font(.system(size: 10, weight: .bold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.16))
                                .foregroundStyle(Color.blue)
                                .clipShape(Capsule())
                            } else if isTranslated {
                                HStack(spacing: 3) {
                                    Image(systemName: "sparkles")
                                    Text("Đã dịch")
                                }
                                .font(.system(size: 10, weight: .bold))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.16))
                                .foregroundStyle(Color.green)
                                .clipShape(Capsule())
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(cardBg)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(borderFg, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .id(chapter.id)
    }

    // MARK: - Reader View
    private func readerParagraphAnchorId(_ lineIndex: Int) -> String {
        "READER_PARA_\(lineIndex)"
    }

    private func buildReaderParagraphs(from raw: String) -> [ReaderParagraphItem] {
        let lines = raw.components(separatedBy: .newlines)
        var items: [ReaderParagraphItem] = []
        items.reserveCapacity(lines.count)
        for (idx, line) in lines.enumerated() {
            var s = line
            if let range = s.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                s.removeSubrange(range)
            }
            s = s.replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { continue }
            items.append(ReaderParagraphItem(id: idx, text: s))
        }
        return items
    }

    private func scrollToActiveSpeechLine(using proxy: ScrollViewProxy, lineIndex: Int?) {
        guard speechManager.isSpeaking, !viewModel.didUserScrollWhileSpeechActive else { return }
        guard let lineIndex else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.45)) {
                if lineIndex < 0 {
                    proxy.scrollTo("READER_TOP_ANCHOR", anchor: .top)
                } else {
                    proxy.scrollTo(readerParagraphAnchorId(lineIndex), anchor: UnitPoint(x: 0.5, y: 0.30))
                }
            }
        }
    }

    private func readerParagraphRow(
        item: ReaderParagraphItem,
        isHighlighted: Bool,
        palette: ThemePalette
    ) -> some View {
        let highlightBg: Color = isHighlighted ? palette.accent.opacity(0.14) : Color.clear
        let highlightBar: Color = isHighlighted ? palette.accent : Color.clear

        return Text(item.text)
            .font(.system(size: viewModel.storyFontSize, weight: .regular, design: .serif))
            .lineSpacing(viewModel.storyFontSize * 0.56)
            .foregroundStyle(palette.primaryText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(highlightBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .fill(highlightBar)
                    .frame(width: 3),
                alignment: .leading
            )
            .animation(.easeInOut(duration: 0.22), value: isHighlighted)
            .id(readerParagraphAnchorId(item.id))
    }

    @ViewBuilder
    private func readerContentView(palette: ThemePalette) -> some View {
        let _ = viewModel.translatedRevisionTrigger
        let paragraphs = buildReaderParagraphs(from: viewModel.chapterContent)
        let activeSpeechLine = speechManager.isSpeaking ? speechManager.activeLineIndex : nil

        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        AutoScrollBridge(
                            chapterId: viewModel.selectedChapter?.id ?? "none",
                            restoreScrollRatio: viewModel.pendingRestoreScrollRatio,
                            restoreScrollOffsetY: viewModel.pendingRestoreScrollOffsetY,
                            restoreToken: viewModel.readerScrollRestoreToken,
                            isScrolling: viewModel.isAutoScrolling,
                            speedPointsPerSecond: viewModel.autoScrollSpeed,
                            onUserDragPause: {
                                viewModel.isAutoScrolling = false
                            },
                            onReachedBottom: {
                                viewModel.isAutoScrolling = false
                                if viewModel.autoNextChapterOnScrollEnd &&
                                    viewModel.currentChapterIndex < viewModel.chapters.count - 1 {
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                                        await viewModel.openNextChapter()
                                        viewModel.isAutoScrolling = true
                                    }
                                }
                            },
                            onScrollProgressChanged: { ratio, offsetY, isUserDragging in
                                viewModel.handleReaderScrollChanged(
                                    ratio: ratio,
                                    offsetY: offsetY,
                                    isUserInteracting: isUserDragging
                                )
                            },
                            onRegisterScrollRatioProvider: { provider in
                                viewModel.liveScrollRatioProvider = provider
                            }
                        )
                        .frame(width: 0, height: 0)

                        Color.clear
                            .frame(height: 1)
                            .id("READER_TOP_ANCHOR")

                        Text(viewModel.selectedChapter?.cleanChapterName ?? "")
                            .font(.system(size: 17, weight: .bold, design: .serif))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 2)

                        if viewModel.isChapterLoading {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .tint(palette.accent)
                                Text("Đang tải nội dung chương...")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 20)
                        }

                        VStack(alignment: .leading, spacing: max(8, viewModel.storyFontSize * 0.42)) {
                            ForEach(paragraphs) { item in
                                readerParagraphRow(
                                    item: item,
                                    isHighlighted: activeSpeechLine == item.id,
                                    palette: palette
                                )
                            }
                        }

                        Divider()
                            .padding(.horizontal, 6)
                            .padding(.top, 12)

                        readerBottomNavigationRow(palette: palette)
                            .padding(.horizontal, 6)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                }
                .id("READER_SCROLL_\(viewModel.selectedChapter?.id ?? "none")")
                .onChange(of: speechManager.activeLineIndex) { newLineIndex in
                    scrollToActiveSpeechLine(using: proxy, lineIndex: newLineIndex)
                }
                .onChange(of: speechManager.activeScrollFollowToken) { _ in
                    scrollToActiveSpeechLine(using: proxy, lineIndex: speechManager.activeLineIndex)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    scrollToActiveSpeechLine(using: proxy, lineIndex: speechManager.activeLineIndex)
                }
            }
        }
    }

    private func readerBottomNavigationRow(palette: ThemePalette) -> some View {
        let hasPrev = viewModel.currentChapterIndex > 0
        let hasNext = viewModel.currentChapterIndex < viewModel.chapters.count - 1
        let prevFg: Color = hasPrev ? palette.primaryText : palette.secondaryText.opacity(0.4)
        let nextBg: Color = hasNext ? palette.accent : palette.border

        return HStack(spacing: 10) {
            Button {
                Task { await viewModel.openPreviousChapter() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.left")
                    Text("Chương trước")
                }
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(palette.cardBackground)
                .foregroundStyle(prevFg)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(palette.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!hasPrev)

            Button {
                viewModel.openTableOfContents()
            } label: {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(palette.cardBackground)
                    .foregroundStyle(palette.accent)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(palette.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            Button {
                Task { await viewModel.openNextChapter() }
            } label: {
                HStack(spacing: 5) {
                    Text("Chương sau")
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(nextBg)
                .foregroundStyle(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!hasNext)
        }
        .padding(.top, 6)
        .padding(.bottom, viewModel.showSpeechControls ? 118 : 26)
    }

    private func formatCleanStoryBody(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        let cleaned = lines.map { line -> String in
            var s = line
            if let range = s.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                s.removeSubrange(range)
            }
            return s.replacingOccurrences(of: "**", with: "")
        }
        return cleaned.joined(separator: "\n")
    }

    // MARK: - Supporting Views
    private var errorBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
            Text(viewModel.errorMessage)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.red)
                .multilineTextAlignment(.leading)
            Spacer()
            Button {
                viewModel.errorMessage = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.red.opacity(0.7))
            }
        }
        .padding(12)
        .background(Color.red.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func loadingStateView(palette: ThemePalette) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
                .scaleEffect(1.3)
                .tint(palette.accent)
            Text("Đang tải dữ liệu truyện...")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(palette.secondaryText)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func emptyStateView(icon: String, title: String, subtitle: String, palette: ThemePalette) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 46))
                .foregroundStyle(palette.accent.opacity(0.7))
                .padding(.top, 60)
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(palette.primaryText)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
    }

    private var toastCapsule: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
            Text(viewModel.toastMessage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.84))
        .clipShape(Capsule())
        .shadow(radius: 8)
    }
}
