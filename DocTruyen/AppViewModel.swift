import Foundation
import SwiftUI
import UIKit

/// Hàng đợi bất đồng bộ chuyên trách đẩy và ghi đè các chương đã dịch lên Google Drive ở nền.
/// Giúp các luồng dịch AI (Dual-Worker) dịch liên tục chương tiếp theo ngay lập tức mà không bao giờ phải đứng chờ Google Drive.
private actor BackgroundDriveOverwriteQueue {
    struct UploadJob {
        let fileId: String
        let newFileName: String?
        let content: String
        let apiKey: String
        let appsScriptWebAppUrl: String
        let accessToken: String
    }

    private var activeUploads: Int = 0
    private let maxConcurrentUploads: Int = 2
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquireSlot() async {
        if activeUploads < maxConcurrentUploads {
            activeUploads += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeUploads = max(0, activeUploads - 1)
        }
    }

    func performOverwrite(_ job: UploadJob) async -> DriveOverwriteResult {
        await acquireSlot()
        defer { releaseSlot() }

        let result = await DriveService.shared.overwriteRemoteDriveFile(
            fileId: job.fileId,
            newFileName: job.newFileName,
            content: job.content,
            apiKey: job.apiKey,
            appsScriptWebAppUrl: job.appsScriptWebAppUrl,
            accessToken: job.accessToken
        )
        try? await Task.sleep(nanoseconds: 200_000_000)
        return result
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    enum ScreenMode {
        case folders
        case chapters
        case reader
    }

    enum FolderLayoutMode: String {
        case list
        case grid
    }

    // MARK: - Storage Keys
    private let readingStateStorageKey = "DOC_TRUYEN_READING_STATES_SWIFT_V2"
    private let geminiApiKeyStorageKey = "DOC_TRUYEN_GEMINI_API_KEY"
    private let geminiPromptStorageKey = "DOC_TRUYEN_GEMINI_PROMPT"
    private let geminiModelStorageKey = "DOC_TRUYEN_GEMINI_MODEL"
    private let autoFallbackStorageKey = "DOC_TRUYEN_GEMINI_AUTO_FALLBACK"
    private let skipAlreadyTranslatedStorageKey = "DOC_TRUYEN_SKIP_ALREADY_TRANSLATED"
    private let driveApiKeyOverrideStorageKey = "DOC_TRUYEN_DRIVE_API_KEY_OVERRIDE"
    private let driveFolderIdOverrideStorageKey = "DOC_TRUYEN_DRIVE_FOLDER_ID_OVERRIDE"
    private let driveAccessTokenStorageKey = "DOC_TRUYEN_DRIVE_ACCESS_TOKEN"
    private let driveAppsScriptUrlStorageKey = "DOC_TRUYEN_DRIVE_APPS_SCRIPT_URL"
    private let fontSizeStorageKey = "DOC_TRUYEN_STORY_FONT_SIZE"
    private let readerThemeStorageKey = "DOC_TRUYEN_READER_THEME"
    private let autoScrollSpeedStorageKey = "DOC_TRUYEN_AUTO_SCROLL_SPEED"
    private let autoNextOnScrollEndStorageKey = "DOC_TRUYEN_AUTO_NEXT_ON_SCROLL_END"
    private let lastTranslatedFolderIdStorageKey = "DOC_TRUYEN_LAST_TRANSLATED_FOLDER_ID"

    // MARK: - Navigation & Data State
    @Published var screenMode: ScreenMode = .folders
    @Published var folderLayoutMode: FolderLayoutMode = .grid
    @Published var folderStack: [FolderNode] = []
    @Published var folders: [DriveItem] = []
    @Published var chapters: [DriveItem] = []
    @Published var selectedChapter: DriveItem?
    @Published var chapterContent: String = ""
    @Published var searchQuery: String = ""

    @Published var readerScrollResetToken: Int = 0
    @Published var readerScrollRestoreToken: Int = 0
    @Published var pendingRestoreScrollRatio: Double = 0.0
    @Published var pendingRestoreScrollOffsetY: Double = 0.0

    @Published var tocScrollResetToken: Int = 0
    @Published var coverRevisionTrigger: Int = 0

    @Published var isLoading: Bool = false
    @Published var isChapterLoading: Bool = false
    @Published var errorMessage: String = ""
    @Published var toastMessage: String = ""

    // MARK: - Reader Settings & State
    @Published var storyFontSize: Double = 20 {
        didSet { UserDefaults.standard.set(storyFontSize, forKey: fontSizeStorageKey) }
    }
    @Published var readerTheme: ReaderTheme = .sepia {
        didSet { UserDefaults.standard.set(readerTheme.rawValue, forKey: readerThemeStorageKey) }
    }
    @Published var tocVisible: Bool = false
    @Published var tocStartIndex: Int = 0
    @Published var nextSwipePromptVisible: Bool = false
    @Published var readingStates: [String: StoryReadingState] = [:]
    @Published var lastReadingFolderId: String?

    // MARK: - Auto-Scroll & Text-to-Speech (Nghe truyện)
    @Published var isAutoScrolling: Bool = false {
        didSet {
            updateKeepAwakeState()
            if !isAutoScrolling && screenMode == .reader {
                saveReadingProgress()
            }
        }
    }
    @Published var showAutoScrollControls: Bool = false
    /// Tốc độ cuộn tính bằng point/giây (15 -> 160 pt/s, mặc định 45 pt/s)
    @Published var autoScrollSpeed: Double = 45 {
        didSet { UserDefaults.standard.set(autoScrollSpeed, forKey: autoScrollSpeedStorageKey) }
    }
    @Published var autoNextChapterOnScrollEnd: Bool = true {
        didSet { UserDefaults.standard.set(autoNextChapterOnScrollEnd, forKey: autoNextOnScrollEndStorageKey) }
    }
    @Published var showSpeechControls: Bool = false
    @Published var currentReaderScrollRatio: Double = 0.0
    @Published var currentReaderScrollOffsetY: Double = 0.0
    @Published var didUserScrollWhileSpeechActive: Bool = false
    var liveScrollRatioProvider: (() -> Double)?
    private var lastScrollPersistTimestamp: TimeInterval = 0
    private var lastPersistedRatioValue: Double = 0.0
    private var lastPersistedOffsetYValue: Double = 0.0

    // MARK: - AI Gemini Translation Settings & Batch State
    @Published var geminiApiKey: String = "" {
        didSet { UserDefaults.standard.set(geminiApiKey, forKey: geminiApiKeyStorageKey) }
    }
    @Published var translationPrompt: String = DefaultPrompts.standardNovelPolish {
        didSet { UserDefaults.standard.set(translationPrompt, forKey: geminiPromptStorageKey) }
    }
    @Published var selectedGeminiModel: GeminiModelChoice = .flash35Lite {
        didSet { UserDefaults.standard.set(selectedGeminiModel.rawValue, forKey: geminiModelStorageKey) }
    }
    @Published var autoSwitchTo31OnQuota: Bool = true {
        didSet { UserDefaults.standard.set(autoSwitchTo31OnQuota, forKey: autoFallbackStorageKey) }
    }
    @Published var skipAlreadyTranslatedInBatch: Bool = true {
        didSet { UserDefaults.standard.set(skipAlreadyTranslatedInBatch, forKey: skipAlreadyTranslatedStorageKey) }
    }

    // MARK: - Google Drive Configuration & Cloud Write Sync
    @Published var driveApiKeyOverride: String = "" {
        didSet { UserDefaults.standard.set(driveApiKeyOverride, forKey: driveApiKeyOverrideStorageKey) }
    }
    @Published var driveFolderIdOverride: String = "" {
        didSet {
            if DriveInputParser.isAppsScriptUrl(driveFolderIdOverride) {
                let normalized = DriveInputParser.normalizeAppsScriptUrl(driveFolderIdOverride)
                driveAppsScriptUrl = normalized
                driveFolderIdOverride = ""
                UserDefaults.standard.set("", forKey: driveFolderIdOverrideStorageKey)
                showToast("Đã tự động nhận diện Link Apps Script và giữ nguyên thư mục truyện!")
                return
            }
            UserDefaults.standard.set(driveFolderIdOverride, forKey: driveFolderIdOverrideStorageKey)
        }
    }
    @Published var driveAppsScriptUrl: String = "" {
        didSet {
            let normalized = DriveInputParser.normalizeAppsScriptUrl(driveAppsScriptUrl)
            if normalized != driveAppsScriptUrl {
                driveAppsScriptUrl = normalized
                return
            }
            UserDefaults.standard.set(driveAppsScriptUrl, forKey: driveAppsScriptUrlStorageKey)
        }
    }
    @Published var driveAccessToken: String = "" {
        didSet { UserDefaults.standard.set(driveAccessToken, forKey: driveAccessTokenStorageKey) }
    }

    // MARK: - Modals, Background Translation & Background Drive Sync State
    @Published var showSettingsSheet: Bool = false
    @Published var showDownloaderSheet: Bool = false
    @Published var rootStoryFolders: [DriveItem] = []
    @Published var showTranslationPopup: Bool = false
    @Published var translateFromChapterIndex: Int = 0
    @Published var translateToChapterIndex: Int = 0
    @Published var isTranslatingBatch: Bool = false
    @Published var translationProgressCount: Int = 0
    @Published var translationTotalCount: Int = 0
    @Published var translationCurrentChapterTitle: String = ""
    @Published var translationStatusNote: String = ""
    @Published var translatedRevisionTrigger: Int = 0

    @Published var isSyncingToDrive: Bool = false
    @Published var driveSyncProgressCount: Int = 0
    @Published var driveSyncTotalCount: Int = 0
    @Published var driveSyncStatusNote: String = ""

    // MARK: - In-Memory Caches & Tasks
    private var folderCache: [String: (mode: ScreenMode, folders: [DriveItem], chapters: [DriveItem])] = [:]
    private var chapterContentCache: [String: String] = [:]
    private var prefetchingIds: Set<String> = []
    private var fetchingCoverFolderIds: Set<String> = []
    private var fetchingIntroFolderIds: Set<String> = []
    private var translationTask: Task<Void, Never>?
    private var driveSyncTask: Task<Void, Never>?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private let driveUploadQueue = BackgroundDriveOverwriteQueue()

    private let maxConcurrentTranslationWorkers: Int = 2

    let tocWindowSize = 50

    var bundledDriveApiKey: String {
        let secret = GeneratedSecrets.googleDriveApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            return secret
        }
        let raw = (Bundle.main.object(forInfoDictionaryKey: "GoogleDriveAPIKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty || raw == "__GOOGLE_DRIVE_API_KEY__" || raw.hasPrefix("$(") {
            return ""
        }
        return raw
    }

    var bundledRootFolderId: String {
        let secret = GeneratedSecrets.googleDriveFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            let parsed = DriveInputParser.extractFolderId(from: secret)
            if !parsed.isEmpty { return parsed }
        }
        let raw = (Bundle.main.object(forInfoDictionaryKey: "GoogleDriveFolderID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty || raw == "__GOOGLE_DRIVE_FOLDER_ID__" || raw.hasPrefix("$(") {
            return ""
        }
        return DriveInputParser.extractFolderId(from: raw)
    }

    var isDriveConfiguredViaSecrets: Bool {
        !bundledDriveApiKey.isEmpty && !bundledRootFolderId.isEmpty
    }

    var isCloudOverwriteConfigured: Bool {
        !driveAppsScriptUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !driveAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var activeDriveApiKey: String {
        let override = driveApiKeyOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        return bundledDriveApiKey
    }

    var activeRootFolderId: String {
        let override = DriveInputParser.extractFolderId(from: driveFolderIdOverride)
        if !override.isEmpty { return override }
        return bundledRootFolderId
    }

    var currentFolder: FolderNode {
        folderStack.last ?? FolderNode(id: activeRootFolderId, name: "")
    }

    var currentChapterIndex: Int {
        guard let selectedChapter else { return -1 }
        return chapters.firstIndex(where: { $0.id == selectedChapter.id }) ?? -1
    }

    var currentStorySavedState: StoryReadingState? {
        readingStates[currentFolder.id]
    }

    var availableGenreFilters: [String] {
        let _ = storyMetadataRevision
        let allMeta = StoryMetadataStore.shared.allMetadata()
        var genreCounts: [String: Int] = [:]
        for folder in folders {
            if let meta = allMeta[folder.id] {
                for g in meta.genreList {
                    genreCounts[g, default: 0] += 1
                }
            }
        }
        let sortedGenres = genreCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
            }
            .map { $0.key }
        return ["Tất cả"] + sortedGenres
    }

    var filteredFolders: [DriveItem] {
        let _ = storyMetadataRevision
        let allMeta = StoryMetadataStore.shared.allMetadata()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeGenre = selectedGenreFilter

        return folders.filter { folder in
            let meta = allMeta[folder.id]

            if !q.isEmpty {
                let matchName = folder.name.lowercased().contains(q)
                let matchTitle = meta?.title.lowercased().contains(q) ?? false
                let matchAuthor = meta?.author.lowercased().contains(q) ?? false
                if !matchName && !matchTitle && !matchAuthor {
                    return false
                }
            }

            if activeGenre == "Tất cả" {
                return true
            } else if activeGenre == "Đã dịch xong" {
                return meta?.effectiveIsTranslationCompleted == true
            } else if activeGenre == "Chưa dịch xong" {
                return meta?.effectiveIsTranslationCompleted != true
            } else {
                return meta?.genreList.contains(where: { $0.caseInsensitiveCompare(activeGenre) == .orderedSame }) ?? false
            }
        }
    }

    var filteredChapters: [DriveItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return chapters }
        return chapters.filter { $0.cleanChapterName.lowercased().contains(q) }
    }

    var currentTocSlice: [DriveItem] {
        guard !chapters.isEmpty else { return [] }
        let start = max(0, min(tocStartIndex, chapters.count - 1))
        let end = min(start + tocWindowSize, chapters.count)
        return Array(chapters[start..<end])
    }

    var orderedUntranslatedChapters: [DriveItem] {
        guard !chapters.isEmpty else { return [] }
        let startIdx = max(0, currentChapterIndex)
        let forwardSlice = Array(chapters[startIdx..<chapters.count])
        let backwardSlice = startIdx > 0 ? Array(chapters[0..<startIdx]) : []
        let combined = forwardSlice + backwardSlice
        return combined.filter { !LocalChapterStorage.shared.isChapterTranslated($0.id) }
    }

    init() {
        loadUserPreferences()
        StorySpeechManager.shared.onChapterFinished = { [weak self] in
            Task { @MainActor in
                await self?.handleSpeechChapterFinished()
            }
        }
        StorySpeechManager.shared.onError = { [weak self] message in
            Task { @MainActor in
                self?.showToast(message)
            }
        }
        StorySpeechManager.shared.onSleepTimerExpired = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.showSpeechControls = false
                self.didUserScrollWhileSpeechActive = false
                self.saveReadingProgress()
                self.updateKeepAwakeState()
                self.showToast("Đã tự động tắt nghe truyện theo hẹn giờ")
            }
        }
        StorySpeechManager.shared.onChunkRatioProgressed = { [weak self] chunkRatio in
            Task { @MainActor in
                guard let self, self.screenMode == .reader else { return }
                // Khi đang nghe truyện mà người dùng không tự cuộn đi chỗ khác, tự động lưu lại tỷ lệ đoạn đang nghe
                if !self.didUserScrollWhileSpeechActive && abs(chunkRatio - self.currentReaderScrollRatio) >= 0.004 {
                    self.currentReaderScrollRatio = chunkRatio
                    self.saveReadingProgress(scrollRatioOverride: chunkRatio, scrollOffsetYOverride: 0.0)
                }
            }
        }
        StorySpeechManager.shared.onUserSkippedChunk = { [weak self] in
            Task { @MainActor in
                self?.didUserScrollWhileSpeechActive = false
            }
        }

        // Tự động lưu ngay vị trí đang đọc mỗi khi người dùng thoát ra màn hình chính, khóa máy hoặc chuyển app
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.screenMode == .reader else { return }
                if let liveRatio = self.liveScrollRatioProvider?(), liveRatio > 0.005 {
                    self.currentReaderScrollRatio = liveRatio
                }
                self.saveReadingProgress()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.screenMode == .reader else { return }
                if let liveRatio = self.liveScrollRatioProvider?(), liveRatio > 0.005 {
                    self.currentReaderScrollRatio = liveRatio
                }
                self.saveReadingProgress()
            }
        }

        Task {
            await initializeApp()
        }
    }

    private func loadUserPreferences() {
        let defaults = UserDefaults.standard

        if let savedKey = defaults.string(forKey: geminiApiKeyStorageKey) {
            geminiApiKey = savedKey
        }
        if let savedPrompt = defaults.string(forKey: geminiPromptStorageKey), !savedPrompt.isEmpty {
            translationPrompt = savedPrompt
        } else {
            translationPrompt = DefaultPrompts.standardNovelPolish
        }
        if let savedModelRaw = defaults.string(forKey: geminiModelStorageKey),
           let model = GeminiModelChoice(rawValue: savedModelRaw) {
            selectedGeminiModel = model
        }
        if defaults.object(forKey: autoFallbackStorageKey) != nil {
            autoSwitchTo31OnQuota = defaults.bool(forKey: autoFallbackStorageKey)
        }
        if defaults.object(forKey: skipAlreadyTranslatedStorageKey) != nil {
            skipAlreadyTranslatedInBatch = defaults.bool(forKey: skipAlreadyTranslatedStorageKey)
        }
        if let savedLastTransId = defaults.string(forKey: lastTranslatedFolderIdStorageKey) {
            lastTranslatedStoryFolderId = savedLastTransId
        }
        if let savedDriveKey = defaults.string(forKey: driveApiKeyOverrideStorageKey) {
            driveApiKeyOverride = savedDriveKey
        }
        if let savedScriptUrl = defaults.string(forKey: driveAppsScriptUrlStorageKey) {
            driveAppsScriptUrl = DriveInputParser.normalizeAppsScriptUrl(savedScriptUrl)
        }
        if let savedDriveFolder = defaults.string(forKey: driveFolderIdOverrideStorageKey) {
            if DriveInputParser.isAppsScriptUrl(savedDriveFolder) {
                if driveAppsScriptUrl.isEmpty {
                    driveAppsScriptUrl = DriveInputParser.normalizeAppsScriptUrl(savedDriveFolder)
                }
                driveFolderIdOverride = ""
                defaults.set("", forKey: driveFolderIdOverrideStorageKey)
            } else if DriveInputParser.extractFolderId(from: savedDriveFolder).isEmpty {
                driveFolderIdOverride = ""
                defaults.set("", forKey: driveFolderIdOverrideStorageKey)
            } else {
                driveFolderIdOverride = savedDriveFolder
            }
        }
        if let savedToken = defaults.string(forKey: driveAccessTokenStorageKey) {
            driveAccessToken = savedToken
        }
        let savedFontSize = defaults.double(forKey: fontSizeStorageKey)
        if savedFontSize >= 13 && savedFontSize <= 34 {
            storyFontSize = savedFontSize
        }
        if let savedThemeRaw = defaults.string(forKey: readerThemeStorageKey),
           let theme = ReaderTheme(rawValue: savedThemeRaw) {
            readerTheme = theme
        }
        let savedScrollSpeed = defaults.double(forKey: autoScrollSpeedStorageKey)
        if savedScrollSpeed >= 15 && savedScrollSpeed <= 160 {
            autoScrollSpeed = savedScrollSpeed
        }
        if defaults.object(forKey: autoNextOnScrollEndStorageKey) != nil {
            autoNextChapterOnScrollEnd = defaults.bool(forKey: autoNextOnScrollEndStorageKey)
        }
    }

    func updateKeepAwakeState() {
        let active = isTranslatingBatch || isSyncingToDrive || isAutoScrolling || StorySpeechManager.shared.isSpeaking || StoryDownloaderManager.shared.isWorking
        UIApplication.shared.isIdleTimerDisabled = active

        if active {
            if backgroundTaskId == .invalid {
                backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "DocTruyenCloudSync") { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        if self.backgroundTaskId != .invalid {
                            UIApplication.shared.endBackgroundTask(self.backgroundTaskId)
                            self.backgroundTaskId = .invalid
                        }
                    }
                }
            }
        } else {
            if backgroundTaskId != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskId)
                backgroundTaskId = .invalid
            }
        }
    }

    func resetPromptToDefault() {
        translationPrompt = DefaultPrompts.standardNovelPolish
        showToast("Đã khôi phục câu lệnh dịch mặc định")
    }

    func applyCustomDriveSettingsAndReload() async {
        if DriveInputParser.isAppsScriptUrl(driveFolderIdOverride) {
            driveAppsScriptUrl = DriveInputParser.normalizeAppsScriptUrl(driveFolderIdOverride)
            driveFolderIdOverride = ""
        }
        folderCache.removeAll()
        LocalChapterStorage.shared.clearFolderDiskCache()
        LocalChapterStorage.shared.clearCoverCache()
        let rootNode = FolderNode(id: activeRootFolderId, name: "")
        folderStack = [rootNode]
        _ = await loadFolder(rootNode, forceRefreshFromDrive: true)
        showToast("Đã cập nhật kết nối Google Drive")
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self.toastMessage == message {
                self.toastMessage = ""
            }
        }
    }

    // MARK: - Reading State Persistence (Lưu đầy đủ cả chương lẫn vị trí đang đọc giữa chương)
    private func loadPersistedReadingData() -> PersistedReadingData {
        guard let data = UserDefaults.standard.data(forKey: readingStateStorageKey),
              var decoded = try? JSONDecoder().decode(PersistedReadingData.self, from: data) else {
            return PersistedReadingData(states: [:], lastReadingFolderId: nil)
        }
        decoded.states = decoded.states.filter { key, state in
            let validKey = !DriveInputParser.extractFolderId(from: key).isEmpty
            let validStack = state.folderStack.allSatisfy { !DriveInputParser.extractFolderId(from: $0.id).isEmpty }
            return validKey && validStack
        }
        if let lastId = decoded.lastReadingFolderId, decoded.states[lastId] == nil {
            decoded.lastReadingFolderId = nil
        }
        return decoded
    }

    private func persistReadingData() {
        let payload = PersistedReadingData(states: readingStates, lastReadingFolderId: lastReadingFolderId)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: readingStateStorageKey)
        }
    }

    func saveReadingProgress(
        paragraphIndex: Int = 0,
        chapterOverride: DriveItem? = nil,
        scrollRatioOverride: Double? = nil,
        scrollOffsetYOverride: Double? = nil
    ) {
        guard let chapter = chapterOverride ?? selectedChapter else { return }
        let storyFolderId = currentFolder.id
        guard !storyFolderId.isEmpty else { return }

        let ratioToSave = min(1.0, max(0.0, scrollRatioOverride ?? currentReaderScrollRatio))
        let offsetYToSave = max(0.0, scrollOffsetYOverride ?? currentReaderScrollOffsetY)

        let state = StoryReadingState(
            folderId: storyFolderId,
            folderStack: folderStack,
            chapterId: chapter.id,
            chapterName: chapter.cleanChapterName,
            paragraphIndex: paragraphIndex,
            scrollRatio: ratioToSave,
            scrollOffsetY: offsetYToSave,
            savedAt: Date().timeIntervalSince1970
        )
        readingStates[storyFolderId] = state
        lastReadingFolderId = storyFolderId
        lastPersistedRatioValue = ratioToSave
        lastPersistedOffsetYValue = offsetYToSave
        lastScrollPersistTimestamp = Date().timeIntervalSince1970
        persistReadingData()
    }

    // MARK: - App Initialization & Instant Offline Restore (Khôi phục đúng chương & đúng vị trí đang đọc giữa chương)
    func initializeApp() async {
        let rootNode = FolderNode(id: activeRootFolderId, name: "")
        folderStack = [rootNode]

        let saved = loadPersistedReadingData()
        readingStates = saved.states
        lastReadingFolderId = saved.lastReadingFolderId

        if let lastId = saved.lastReadingFolderId,
           let lastState = saved.states[lastId],
           let lastFolder = lastState.folderStack.last,
           !lastFolder.id.isEmpty {
            folderStack = lastState.folderStack

            if let diskFolder = LocalChapterStorage.shared.loadFolderSnapshotFromDisk(folderId: lastFolder.id),
               !diskFolder.chapters.isEmpty,
               let savedChapter = diskFolder.chapters.first(where: { $0.id == lastState.chapterId }),
               let localChapterText = LocalChapterStorage.shared.readChapterContent(chapterId: savedChapter.id),
               !localChapterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {

                let cachedTuple: (mode: ScreenMode, folders: [DriveItem], chapters: [DriveItem]) = (.chapters, [], diskFolder.chapters)
                folderCache[lastFolder.id] = cachedTuple
                chapterContentCache[savedChapter.id] = localChapterText

                chapters = diskFolder.chapters
                folders = []
                selectedChapter = savedChapter
                chapterContent = localChapterText
                currentReaderScrollRatio = lastState.scrollRatio
                currentReaderScrollOffsetY = lastState.scrollOffsetY
                pendingRestoreScrollRatio = lastState.scrollRatio
                pendingRestoreScrollOffsetY = lastState.scrollOffsetY
                screenMode = .reader
                readerScrollRestoreToken += 1

                if let idx = diskFolder.chapters.firstIndex(where: { $0.id == savedChapter.id }) {
                    tocStartIndex = computeTocStart(for: idx)
                    prefetchNextChapter(after: idx)
                }
                return
            }

            if let loaded = await loadFolder(lastFolder, silent: true),
               !loaded.chapters.isEmpty,
               let savedChapter = loaded.chapters.first(where: { $0.id == lastState.chapterId }) {
                chapters = loaded.chapters
                folders = []
                screenMode = .chapters
                await openChapter(savedChapter)
                return
            }
        }

        folderStack = [rootNode]
        _ = await loadFolder(rootNode)
    }

    func refreshCurrentFolder() async {
        if screenMode == .folders {
            folderCache.removeAll()
            LocalChapterStorage.shared.clearFolderDiskCache()
        } else {
            folderCache.removeValue(forKey: currentFolder.id)
            LocalChapterStorage.shared.clearFolderDiskCache(folderId: currentFolder.id)
        }
        _ = await loadFolder(currentFolder, forceRefreshFromDrive: true)
        showToast("Đã đồng bộ dữ liệu mới nhất từ Google Drive")
    }

    func ensureRootStoryFoldersLoaded(forceRefresh: Bool = false) async {
        if !forceRefresh && !rootStoryFolders.isEmpty {
            return
        }
        if !forceRefresh && screenMode == .folders && currentFolder.id == activeRootFolderId && !folders.isEmpty {
            rootStoryFolders = folders
            return
        }
        let rootId = activeRootFolderId
        guard !rootId.isEmpty else { return }
        if !forceRefresh, let cached = folderCache[rootId], !cached.folders.isEmpty {
            rootStoryFolders = cached.folders
            return
        }
        if let loaded = await loadFolder(FolderNode(id: rootId, name: ""), silent: true, forceRefreshFromDrive: forceRefresh),
           !loaded.folders.isEmpty {
            rootStoryFolders = loaded.folders
        }
    }


    @Published var isUploadingFolderCover: Bool = false

    func uploadFolderCoverImage(folderId: String, rawImageData: Data) async -> (Bool, String) {
        let cleanId = folderId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            return (false, "Không xác định được thư mục truyện.")
        }

        // Nén & thu gọn ảnh bìa tối đa 900px để tải nhanh và nhẹ trên Drive
        let jpegData: Data
        if let uiImage = UIImage(data: rawImageData) {
            let maxDim: CGFloat = 900
            let size = uiImage.size
            let scale = min(1.0, maxDim / max(size.width, size.height, 1))
            let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            let resized = renderer.image { _ in
                uiImage.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            jpegData = resized.jpegData(compressionQuality: 0.82) ?? rawImageData
        } else {
            jpegData = rawImageData
        }

        isUploadingFolderCover = true
        defer { isUploadingFolderCover = false }

        let res = await DriveService.shared.uploadCoverImageToDrive(
            targetFolderId: cleanId,
            parentFolderId: activeRootFolderId,
            fileName: "cover.jpg",
            imageData: jpegData,
            mimeType: "image/jpeg",
            overwriteIfExists: true,
            appsScriptWebAppUrl: driveAppsScriptUrl,
            accessToken: driveAccessToken
        )

        if res.success {
            _ = LocalChapterStorage.shared.saveCachedCoverImageData(jpegData, for: cleanId)
            let localCover = "local://cover/\(cleanId)"
            if let idx = folders.firstIndex(where: { $0.id == cleanId }) {
                folders[idx].coverUrl = localCover
            }
            if let idx = rootStoryFolders.firstIndex(where: { $0.id == cleanId }) {
                rootStoryFolders[idx].coverUrl = localCover
            }
            coverRevisionTrigger += 1
            showToast("Đã cập nhật ảnh bìa truyện lên Drive!")
            return (true, res.message)
        } else {
            showToast(res.message)
            return (false, res.message)
        }
    }

    func handleDownloadedChapterUploaded(folderId: String, createdNewFolder: Bool) async {
        let rootId = activeRootFolderId
        if createdNewFolder && !rootId.isEmpty {
            folderCache.removeValue(forKey: rootId)
            LocalChapterStorage.shared.clearFolderDiskCache(folderId: rootId)
        }
        if !folderId.isEmpty {
            folderCache.removeValue(forKey: folderId)
            LocalChapterStorage.shared.clearFolderDiskCache(folderId: folderId)
        }

        if createdNewFolder {
            await ensureRootStoryFoldersLoaded(forceRefresh: true)
        }

        if screenMode == .folders && currentFolder.id == rootId && createdNewFolder {
            _ = await loadFolder(currentFolder, forceRefreshFromDrive: true)
        } else if (screenMode == .chapters || screenMode == .reader) && currentFolder.id == folderId {
            _ = await loadFolder(currentFolder, silent: screenMode == .reader, forceRefreshFromDrive: true)
        }
    }

    private func loadAndCacheStoryIntroFile(_ introFile: DriveItem, forFolderId folderId: String, fallbackTitle: String) {
        let apiKey = activeDriveApiKey
        let scriptUrl = driveAppsScriptUrl
        let token = driveAccessToken

        Task {
            let content: String?
            if let local = LocalChapterStorage.shared.readChapterContent(chapterId: introFile.id),
               !local.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content = local
            } else if let remote = try? await DriveService.shared.downloadTextFile(
                fileId: introFile.id,
                apiKey: apiKey,
                appsScriptWebAppUrl: scriptUrl,
                accessToken: token
            ) {
                try? LocalChapterStorage.shared.overwriteChapterFile(
                    chapterId: introFile.id,
                    chapterName: introFile.name,
                    content: remote,
                    markAsTranslated: false,
                    markAsSyncedToDrive: true,
                    updatedChapterTitle: nil
                )
                content = remote
            } else {
                content = nil
            }

            if let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let parsed = StoryMetadata.parse(fromTxtContent: content, folderId: folderId, fallbackTitle: fallbackTitle)
                StoryMetadataStore.shared.save(parsed)
                self.storyMetadataRevision += 1
            }
        }
    }

    func confirmStoryTranslationCompleted(
        folderId: String,
        folderName: String,
        isCompleted: Bool,
        translatedCount: Int,
        totalCount: Int
    ) async {
        guard !folderId.isEmpty else { return }
        isSyncingStoryIntroStatus = true
        defer { isSyncingStoryIntroStatus = false }

        var meta = StoryMetadataStore.shared.metadata(forFolderId: folderId) ?? StoryMetadata(
            folderId: folderId,
            title: folderName,
            chapterCountText: totalCount > 0 ? "\(totalCount)" : ""
        )
        if meta.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.title = folderName
        }
        meta.isTranslationCompleted = isCompleted
        meta.translatedChaptersCount = isCompleted ? max(translatedCount, totalCount) : translatedCount
        if totalCount > 0 {
            meta.totalChaptersCount = totalCount
            if meta.chapterCountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                meta.chapterCountText = "\(totalCount)"
            }
        }
        meta.updatedAt = Date().timeIntervalSince1970

        StoryMetadataStore.shared.save(meta)
        storyMetadataRevision += 1

        if isCloudOverwriteConfigured {
            let txt = meta.formattedTxtContent()
            let res = await DriveService.shared.uploadTextFileToDrive(
                targetFolderId: folderId,
                parentFolderId: activeRootFolderId,
                newFolderName: nil,
                fileName: StoryMetadata.introFileName,
                content: txt,
                overwriteIfExists: true,
                appsScriptWebAppUrl: driveAppsScriptUrl,
                accessToken: driveAccessToken
            )
            if res.success {
                showToast(isCompleted ? "Đã xác nhận dịch xong & lưu lên Drive!" : "Đã cập nhật trạng thái dịch lên Drive!")
            } else {
                showToast("Đã lưu trạng thái trên máy (chưa đẩy được lên Drive)")
            }
        } else {
            showToast(isCompleted ? "Đã xác nhận dịch xong!" : "Đã bỏ đánh dấu dịch xong")
        }
    }

    func syncTranslationProgressToIntroFile(
        folderId: String,
        folderName: String,
        chaptersList: [DriveItem]
    ) async {
        guard !folderId.isEmpty, !chaptersList.isEmpty else { return }
        let total = chaptersList.count
        let localTranslated = LocalChapterStorage.shared.translatedCount(in: chaptersList)
        let existing = StoryMetadataStore.shared.metadata(forFolderId: folderId)
        let bestTranslated = min(total, max(localTranslated, existing?.translatedChaptersCount ?? 0))
        let isDone = (bestTranslated >= total) || (existing?.isTranslationCompleted == true)

        var meta = existing ?? StoryMetadata(
            folderId: folderId,
            title: folderName,
            chapterCountText: "\(total)"
        )
        if meta.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.title = folderName
        }
        meta.translatedChaptersCount = isDone ? total : bestTranslated
        meta.totalChaptersCount = total
        meta.isTranslationCompleted = isDone
        meta.updatedAt = Date().timeIntervalSince1970

        StoryMetadataStore.shared.save(meta)
        storyMetadataRevision += 1

        if isCloudOverwriteConfigured {
            _ = await DriveService.shared.uploadTextFileToDrive(
                targetFolderId: folderId,
                parentFolderId: activeRootFolderId,
                newFolderName: nil,
                fileName: StoryMetadata.introFileName,
                content: meta.formattedTxtContent(),
                overwriteIfExists: true,
                appsScriptWebAppUrl: driveAppsScriptUrl,
                accessToken: driveAccessToken
            )
        }
    }

    private func ensureRootFolderMetadataLoaded(for targetFolders: [DriveItem]) {
        let missing = targetFolders.filter { item in
            StoryMetadataStore.shared.metadata(forFolderId: item.id) == nil &&
            !fetchingIntroFolderIds.contains(item.id)
        }
        guard !missing.isEmpty else { return }
        for item in missing {
            fetchingIntroFolderIds.insert(item.id)
        }

        let apiKey = activeDriveApiKey
        let scriptUrl = driveAppsScriptUrl
        let token = driveAccessToken

        Task {
            let batchSize = 3
            for start in stride(from: 0, to: missing.count, by: batchSize) {
                let end = min(start + batchSize, missing.count)
                let slice = Array(missing[start..<end])

                await withTaskGroup(of: (String, StoryMetadata?).self) { group in
                    for folderItem in slice {
                        group.addTask {
                            guard let files = try? await DriveService.shared.listChildren(
                                folderId: folderItem.id,
                                apiKey: apiKey,
                                appsScriptWebAppUrl: scriptUrl,
                                extraQuery: "mimeType != 'application/vnd.google-apps.folder' and name contains '0000'",
                                pageSize: 5
                            ),
                            let introFile = files.first(where: { $0.isIntroMetadataFile }),
                            let text = try? await DriveService.shared.downloadTextFile(
                                fileId: introFile.id,
                                apiKey: apiKey,
                                appsScriptWebAppUrl: scriptUrl,
                                accessToken: token
                            ),
                            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                return (folderItem.id, nil)
                            }
                            let parsed = StoryMetadata.parse(
                                fromTxtContent: text,
                                folderId: folderItem.id,
                                fallbackTitle: folderItem.name
                            )
                            return (folderItem.id, parsed)
                        }
                    }

                    for await (folderId, parsedMeta) in group {
                        self.fetchingIntroFolderIds.remove(folderId)
                        if let parsedMeta {
                            StoryMetadataStore.shared.save(parsedMeta)
                            self.storyMetadataRevision += 1
                        }
                    }
                }

                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    private func ensureFolderCoversLoaded(for targetFolders: [DriveItem], parentFolderId: String) {
        ensureRootFolderMetadataLoaded(for: targetFolders)
        let missingFolders = targetFolders.filter { item in
            !LocalChapterStorage.shared.hasCachedCoverImage(for: item.id) &&
            !fetchingCoverFolderIds.contains(item.id)
        }
        guard !missingFolders.isEmpty else { return }

        for item in missingFolders {
            fetchingCoverFolderIds.insert(item.id)
        }

        let apiKey = activeDriveApiKey
        let scriptUrl = driveAppsScriptUrl

        Task {
            let batchSize = 3
            for start in stride(from: 0, to: missingFolders.count, by: batchSize) {
                let end = min(start + batchSize, missingFolders.count)
                let slice = Array(missingFolders[start..<end])

                await withTaskGroup(of: (String, String?).self) { group in
                    for folderItem in slice {
                        group.addTask {
                            let resolved = await DriveService.shared.fetchAndCacheFolderCover(
                                folderId: folderItem.id,
                                apiKey: apiKey,
                                appsScriptWebAppUrl: scriptUrl
                            )
                            return (folderItem.id, resolved)
                        }
                    }

                    for await (folderId, coverLink) in group {
                        self.fetchingCoverFolderIds.remove(folderId)
                        if let coverLink {
                            if let idx = self.folders.firstIndex(where: { $0.id == folderId }) {
                                self.folders[idx].coverUrl = coverLink
                            }
                            self.coverRevisionTrigger += 1
                        }
                    }
                }

                if !self.folders.isEmpty && self.currentFolder.id == parentFolderId {
                    self.folderCache[parentFolderId] = (.folders, self.folders, [])
                    LocalChapterStorage.shared.saveFolderSnapshotToDisk(
                        folderId: parentFolderId,
                        isChaptersMode: false,
                        folders: self.folders,
                        chapters: []
                    )
                }

                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    func loadFolder(
        _ folder: FolderNode,
        silent: Bool = false,
        forceRefreshFromDrive: Bool = false
    ) async -> (mode: ScreenMode, folders: [DriveItem], chapters: [DriveItem])? {
        errorMessage = ""
        tocVisible = false
        nextSwipePromptVisible = false
        searchQuery = ""

        let cleanFolderId = DriveInputParser.extractFolderId(from: folder.id)
        let targetFolderId = cleanFolderId.isEmpty ? activeRootFolderId : cleanFolderId

        if !forceRefreshFromDrive {
            if let cached = folderCache[targetFolderId], (!cached.folders.isEmpty || !cached.chapters.isEmpty) {
                if !silent {
                    screenMode = cached.mode
                    folders = cached.folders
                    chapters = cached.chapters
                    if cached.mode == .folders {
                        if targetFolderId == activeRootFolderId {
                            rootStoryFolders = cached.folders
                        }
                        ensureFolderCoversLoaded(for: cached.folders, parentFolderId: targetFolderId)
                    }
                }
                return cached
            }

            if let diskCached = LocalChapterStorage.shared.loadFolderSnapshotFromDisk(folderId: targetFolderId) {
                let mode: ScreenMode = diskCached.isChaptersMode ? .chapters : .folders
                let cleanDiskChapters = diskCached.chapters.filter { !$0.isIntroMetadataFile }
                let tuple = (mode: mode, folders: diskCached.folders, chapters: cleanDiskChapters)
                folderCache[targetFolderId] = tuple
                if !silent {
                    screenMode = mode
                    folders = diskCached.folders
                    chapters = cleanDiskChapters
                    if mode == .folders {
                        if targetFolderId == activeRootFolderId {
                            rootStoryFolders = diskCached.folders
                        }
                        ensureFolderCoversLoaded(for: diskCached.folders, parentFolderId: targetFolderId)
                    }
                }
                return tuple
            }
        }

        if !silent {
            isLoading = true
        }
        defer {
            if !silent {
                isLoading = false
            }
        }

        do {
            let children = try await DriveService.shared.listChildren(
                folderId: targetFolderId,
                apiKey: activeDriveApiKey,
                appsScriptWebAppUrl: driveAppsScriptUrl
            )
            let allTxtFiles = children.filter { $0.isTextFile }
            let introFile = allTxtFiles.first(where: { $0.isIntroMetadataFile })
            let txtFiles = allTxtFiles.filter { !$0.isIntroMetadataFile }
            let childFolders = children.filter { $0.isFolder }

            if let introFile {
                loadAndCacheStoryIntroFile(introFile, forFolderId: targetFolderId, fallbackTitle: folder.name)
            }

            if let coverCandidate = children.first(where: { !$0.isFolder && !$0.isTextFile }) {
                let apiKey = activeDriveApiKey
                Task {
                    if await DriveService.shared.downloadAndCacheCoverFile(
                        coverCandidate,
                        forFolderId: targetFolderId,
                        apiKey: apiKey
                    ) {
                        self.coverRevisionTrigger += 1
                    }
                }
            }

            if !txtFiles.isEmpty {
                let result: (mode: ScreenMode, folders: [DriveItem], chapters: [DriveItem]) = (.chapters, [], txtFiles)
                folderCache[targetFolderId] = result
                LocalChapterStorage.shared.saveFolderSnapshotToDisk(
                    folderId: targetFolderId,
                    isChaptersMode: true,
                    folders: [],
                    chapters: txtFiles
                )
                if !silent {
                    screenMode = .chapters
                    folders = []
                    chapters = txtFiles
                }
                return result
            }

            let result: (mode: ScreenMode, folders: [DriveItem], chapters: [DriveItem]) = (.folders, childFolders, [])
            if !childFolders.isEmpty {
                folderCache[targetFolderId] = result
                LocalChapterStorage.shared.saveFolderSnapshotToDisk(
                    folderId: targetFolderId,
                    isChaptersMode: false,
                    folders: childFolders,
                    chapters: []
                )
            }
            if targetFolderId == activeRootFolderId {
                rootStoryFolders = childFolders
            }
            if !silent {
                screenMode = .folders
                folders = childFolders
                chapters = []
                ensureFolderCoversLoaded(for: childFolders, parentFolderId: targetFolderId)
            }
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func openFolder(_ item: DriveItem) async {
        selectedChapter = nil
        let node = FolderNode(id: item.id, name: item.name)
        folderStack.append(node)
        _ = await loadFolder(node)
    }

    var canNavigateBack: Bool {
        screenMode == .reader || folderStack.count > 1
    }

    func navigateBack() async {
        errorMessage = ""
        tocVisible = false
        nextSwipePromptVisible = false

        if screenMode == .reader {
            if let liveRatio = liveScrollRatioProvider?(), liveRatio > 0.005 {
                currentReaderScrollRatio = liveRatio
            }
            saveReadingProgress()
            isAutoScrolling = false
            showAutoScrollControls = false
            StorySpeechManager.shared.stop()
            showSpeechControls = false
            screenMode = .chapters
            return
        }

        guard folderStack.count > 1 else { return }
        folderStack.removeLast()
        if let parent = folderStack.last {
            _ = await loadFolder(parent)
        }
    }

    // MARK: - Chapter Reading & Local File Caching
    func fetchChapterText(_ chapter: DriveItem, forceRemote: Bool = false) async throws -> String {
        if !forceRemote {
            if let localSaved = LocalChapterStorage.shared.readChapterContent(chapterId: chapter.id),
               !localSaved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chapterContentCache[chapter.id] = localSaved
                return localSaved
            }
            if let cached = chapterContentCache[chapter.id],
               !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return cached
            }
        }

        let downloaded = try await DriveService.shared.downloadTextFile(
            fileId: chapter.id,
            apiKey: activeDriveApiKey,
            appsScriptWebAppUrl: driveAppsScriptUrl,
            accessToken: driveAccessToken
        )

        chapterContentCache[chapter.id] = downloaded
        LocalChapterStorage.shared.saveOriginalChapterIfNeeded(chapterId: chapter.id, content: downloaded)

        if !LocalChapterStorage.shared.isChapterTranslated(chapter.id) {
            try? LocalChapterStorage.shared.overwriteChapterFile(
                chapterId: chapter.id,
                chapterName: chapter.name,
                content: downloaded,
                markAsTranslated: false
            )
        }
        return downloaded
    }

    private func fetchSourceTextForTranslation(_ chapter: DriveItem) async throws -> String {
        if let rawOriginal = LocalChapterStorage.shared.readOriginalChapterContent(chapterId: chapter.id),
           !rawOriginal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return rawOriginal
        }
        if !LocalChapterStorage.shared.isChapterTranslated(chapter.id),
           let localUntranslated = LocalChapterStorage.shared.readChapterContent(chapterId: chapter.id),
           !localUntranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            LocalChapterStorage.shared.saveOriginalChapterIfNeeded(chapterId: chapter.id, content: localUntranslated)
            return localUntranslated
        }
        return try await fetchChapterText(chapter, forceRemote: true)
    }

    func openChapter(_ chapter: DriveItem) async {
        // Nếu đang ở màn hình đọc của chương cũ và chuyển sang chương khác, lưu lại vị trí chương cũ hoặc cập nhật chương mới
        errorMessage = ""
        selectedChapter = chapter
        tocVisible = false
        nextSwipePromptVisible = false
        didUserScrollWhileSpeechActive = false

        // Kiểm tra xem chương vừa bấm mở có phải là chương đang đọc dở đã lưu vị trí giữa chương hay không
        let existingSavedState: StoryReadingState? = {
            if let saved = readingStates[currentFolder.id], saved.chapterId == chapter.id {
                return saved
            }
            return nil
        }()
        let restoreRatio = existingSavedState?.scrollRatio ?? 0.0
        let restoreOffsetY = existingSavedState?.scrollOffsetY ?? 0.0

        currentReaderScrollRatio = restoreRatio
        currentReaderScrollOffsetY = restoreOffsetY
        pendingRestoreScrollRatio = restoreRatio
        pendingRestoreScrollOffsetY = restoreOffsetY

        if let localSaved = LocalChapterStorage.shared.readChapterContent(chapterId: chapter.id),
           !localSaved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chapterContentCache[chapter.id] = localSaved
            chapterContent = localSaved
            screenMode = .reader
            readerScrollRestoreToken += 1

            if let idx = chapters.firstIndex(where: { $0.id == chapter.id }) {
                tocStartIndex = computeTocStart(for: idx)
                prefetchNextChapter(after: idx)
            }
            saveReadingProgress(
                paragraphIndex: 0,
                chapterOverride: chapter,
                scrollRatioOverride: restoreRatio,
                scrollOffsetYOverride: restoreOffsetY
            )
            return
        }

        if let cached = chapterContentCache[chapter.id],
           !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chapterContent = cached
            screenMode = .reader
            readerScrollRestoreToken += 1

            if let idx = chapters.firstIndex(where: { $0.id == chapter.id }) {
                tocStartIndex = computeTocStart(for: idx)
                prefetchNextChapter(after: idx)
            }
            saveReadingProgress(
                paragraphIndex: 0,
                chapterOverride: chapter,
                scrollRatioOverride: restoreRatio,
                scrollOffsetYOverride: restoreOffsetY
            )
            return
        }

        screenMode = .reader
        isChapterLoading = true
        chapterContent = "Đang tải nội dung \(chapter.cleanChapterName)..."
        do {
            let text = try await fetchChapterText(chapter)
            if selectedChapter?.id == chapter.id {
                chapterContent = text
                pendingRestoreScrollRatio = restoreRatio
                pendingRestoreScrollOffsetY = restoreOffsetY
                readerScrollRestoreToken += 1
            }

            if let idx = chapters.firstIndex(where: { $0.id == chapter.id }) {
                tocStartIndex = computeTocStart(for: idx)
                prefetchNextChapter(after: idx)
            }
            saveReadingProgress(
                paragraphIndex: 0,
                chapterOverride: chapter,
                scrollRatioOverride: restoreRatio,
                scrollOffsetYOverride: restoreOffsetY
            )
        } catch {
            errorMessage = error.localizedDescription
            if selectedChapter?.id == chapter.id {
                chapterContent = "Không tải được nội dung chương: \(error.localizedDescription)"
            }
        }
        isChapterLoading = false
    }

    func openNextChapter() async {
        let idx = currentChapterIndex
        guard idx >= 0, idx + 1 < chapters.count else { return }
        let nextChap = chapters[idx + 1]
        // Khi chủ động bấm sang chương sau, mở chương sau từ đầu (0.0)
        if var state = readingStates[currentFolder.id], state.chapterId == nextChap.id {
            state.scrollRatio = 0.0
            state.scrollOffsetY = 0.0
            readingStates[currentFolder.id] = state
        }
        await openChapter(nextChap)
    }

    func openPreviousChapter() async {
        let idx = currentChapterIndex
        guard idx > 0 else { return }
        let prevChap = chapters[idx - 1]
        if var state = readingStates[currentFolder.id], state.chapterId == prevChap.id {
            state.scrollRatio = 0.0
            state.scrollOffsetY = 0.0
            readingStates[currentFolder.id] = state
        }
        await openChapter(prevChap)
    }

    private func prefetchNextChapter(after index: Int) {
        guard index + 1 < chapters.count else { return }
        let nextChap = chapters[index + 1]
        guard !LocalChapterStorage.shared.hasLocalFile(for: nextChap.id),
              chapterContentCache[nextChap.id] == nil,
              !prefetchingIds.contains(nextChap.id) else { return }

        prefetchingIds.insert(nextChap.id)
        Task {
            _ = try? await fetchChapterText(nextChap)
            prefetchingIds.remove(nextChap.id)
        }
    }

    // MARK: - TOC Pagination
    private func computeTocStart(for index: Int) -> Int {
        guard index >= 0 else { return 0 }
        let pageIndex = index / tocWindowSize
        return pageIndex * tocWindowSize
    }

    func openTableOfContents() {
        let idx = currentChapterIndex >= 0
            ? currentChapterIndex
            : (chapters.firstIndex(where: { $0.id == currentStorySavedState?.chapterId }) ?? 0)
        tocStartIndex = computeTocStart(for: idx)
        tocScrollResetToken += 1
        tocVisible = true
    }

    func nextTocPage() {
        let maxStart = max(chapters.count - tocWindowSize, 0)
        tocStartIndex = min(tocStartIndex + tocWindowSize, maxStart)
        tocScrollResetToken += 1
    }

    func prevTocPage() {
        tocStartIndex = max(tocStartIndex - tocWindowSize, 0)
        tocScrollResetToken += 1
    }

    // MARK: - Chọn bộ truyện mục tiêu để dịch (có thể khác truyện đang đọc)
    @Published var translationTargetFolderId: String = ""
    @Published var translationTargetFolderName: String = ""
    @Published var translationTargetChapters: [DriveItem] = []
    @Published var isLoadingTranslationTargetChapters: Bool = false
    @Published var storyMetadataRevision: Int = 0
    @Published var selectedGenreFilter: String = "Tất cả"
    @Published var isSyncingStoryIntroStatus: Bool = false
    @Published var lastTranslatedStoryFolderId: String = "" {
        didSet { UserDefaults.standard.set(lastTranslatedStoryFolderId, forKey: lastTranslatedFolderIdStorageKey) }
    }

    var activeTranslationFolderId: String {
        translationTargetFolderId.isEmpty ? currentFolder.id : translationTargetFolderId
    }

    var activeTranslationStoryName: String {
        if translationTargetFolderId.isEmpty || translationTargetFolderId == currentFolder.id {
            return currentFolder.name
        }
        return translationTargetFolderName.isEmpty ? currentFolder.name : translationTargetFolderName
    }

    var activeTranslationChapters: [DriveItem] {
        if translationTargetFolderId.isEmpty || translationTargetFolderId == currentFolder.id {
            return chapters
        }
        return translationTargetChapters
    }

    func selectTranslationTargetFolder(folderId: String) async {
        let cleanId = folderId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }

        translationTargetFolderId = cleanId
        lastTranslatedStoryFolderId = cleanId

        if cleanId == currentFolder.id {
            translationTargetFolderName = currentFolder.name
            translationTargetChapters = chapters
            let curIdx = max(0, min(currentChapterIndex, max(chapters.count - 1, 0)))
            translateFromChapterIndex = curIdx
            translateToChapterIndex = curIdx
            translationStatusNote = ""
            return
        }

        if let matched = rootStoryFolders.first(where: { $0.id == cleanId }) {
            translationTargetFolderName = matched.name
        }

        // Thử đọc cache RAM trước
        if let cached = folderCache[cleanId], !cached.chapters.isEmpty {
            translationTargetChapters = cached.chapters
            let firstUntranslated = cached.chapters.firstIndex(where: { !LocalChapterStorage.shared.isChapterTranslated($0.id) }) ?? 0
            translateFromChapterIndex = firstUntranslated
            translateToChapterIndex = firstUntranslated
            translationStatusNote = ""
            return
        }

        // Thử đọc snapshot trên ổ đĩa trước để hiển thị ngay
        if let disk = LocalChapterStorage.shared.loadFolderSnapshotFromDisk(folderId: cleanId), !disk.chapters.isEmpty {
            translationTargetChapters = disk.chapters
            let firstUntranslated = disk.chapters.firstIndex(where: { !LocalChapterStorage.shared.isChapterTranslated($0.id) }) ?? 0
            translateFromChapterIndex = firstUntranslated
            translateToChapterIndex = firstUntranslated
        }

        isLoadingTranslationTargetChapters = true
        defer { isLoadingTranslationTargetChapters = false }

        do {
            let items = try await DriveService.shared.listChildren(
                folderId: cleanId,
                apiKey: activeDriveApiKey,
                appsScriptWebAppUrl: driveAppsScriptUrl
            )
            let loadedChapters = items.filter { $0.isTextFile && !$0.isIntroMetadataFile }
            translationTargetChapters = loadedChapters
            folderCache[cleanId] = (.chapters, [], loadedChapters)
            LocalChapterStorage.shared.saveFolderSnapshotToDisk(
                folderId: cleanId,
                isChaptersMode: true,
                folders: [],
                chapters: loadedChapters
            )
            let firstUntranslated = loadedChapters.firstIndex(where: { !LocalChapterStorage.shared.isChapterTranslated($0.id) }) ?? 0
            translateFromChapterIndex = firstUntranslated
            translateToChapterIndex = firstUntranslated
            translationStatusNote = ""
        } catch {
            translationStatusNote = "⚠️ Không tải được danh sách chương: \(error.localizedDescription)"
        }
    }

    // MARK: - Gemini Translation
    func prepareAndOpenTranslationPopup() {
        showTranslationPopup = true

        if isTranslatingBatch {
            return
        }

        translationStatusNote = ""
        let rememberedId = lastTranslatedStoryFolderId.trimmingCharacters(in: .whitespacesAndNewlines)

        if !rememberedId.isEmpty {
            Task {
                await ensureRootStoryFoldersLoaded()
                if rootStoryFolders.contains(where: { $0.id == rememberedId }) || rememberedId == currentFolder.id {
                    await selectTranslationTargetFolder(folderId: rememberedId)
                } else {
                    translationTargetFolderId = currentFolder.id
                    translationTargetFolderName = currentFolder.name
                    translationTargetChapters = chapters
                    let currentIdx = max(0, min(currentChapterIndex, max(chapters.count - 1, 0)))
                    translateFromChapterIndex = currentIdx
                    translateToChapterIndex = currentIdx
                }
            }
            return
        }

        translationTargetFolderId = currentFolder.id
        translationTargetFolderName = currentFolder.name
        translationTargetChapters = chapters
        let currentIdx = max(0, min(currentChapterIndex, max(chapters.count - 1, 0)))
        translateFromChapterIndex = currentIdx
        translateToChapterIndex = currentIdx
    }

    func cancelBatchTranslation() {
        translationTask?.cancel()
        isTranslatingBatch = false
        updateKeepAwakeState()
        translationStatusNote = "Đã dừng tiến trình dịch."
    }

    @discardableResult
    func startAutoTranslateAllUntranslatedInBackground() -> Bool {
        let targetChapters = activeTranslationChapters
        guard !targetChapters.isEmpty else { return false }
        if !activeTranslationFolderId.isEmpty {
            lastTranslatedStoryFolderId = activeTranslationFolderId
        }

        let untranslatedTarget: [DriveItem]
        if activeTranslationFolderId == currentFolder.id {
            untranslatedTarget = orderedUntranslatedChapters
        } else {
            untranslatedTarget = targetChapters.filter { !LocalChapterStorage.shared.isChapterTranslated($0.id) }
        }
        let unsyncedTranslated = LocalChapterStorage.shared.unsyncedTranslatedChapters(in: targetChapters)

        if untranslatedTarget.isEmpty {
            if !unsyncedTranslated.isEmpty && isCloudOverwriteConfigured {
                Task {
                    await syncAllTranslatedChaptersToDrive(
                        onlyUnsynced: true,
                        customChapters: targetChapters,
                        customStoryTitle: activeTranslationStoryName
                    )
                }
                showToast("Tất cả chương đã dịch! Đang tự động ghi đè bù \(unsyncedTranslated.count) chương lên Drive...")
                return true
            }
            showToast("Tất cả \(targetChapters.count) chương trong truyện đều đã được dịch!")
            return false
        }

        let cleanKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            translationStatusNote = "⚠️ Bạn chưa nhập Gemini API Key! Hãy nhập API Key bên dưới."
            return false
        }

        runTranslationPipeline(
            targetSlice: untranslatedTarget,
            cleanKey: cleanKey,
            shouldSkipTranslated: true,
            modeLabel: "Dịch ngầm tốc độ cao (2 luồng)"
        )
        showToast("Đang dịch song song 2 luồng & ghi đè ngầm \(untranslatedTarget.count) chương...")
        return true
    }

    func startBatchTranslation() {
        let targetChapters = activeTranslationChapters
        guard !targetChapters.isEmpty else { return }
        if !activeTranslationFolderId.isEmpty {
            lastTranslatedStoryFolderId = activeTranslationFolderId
        }
        let startIdx = max(0, min(translateFromChapterIndex, translateToChapterIndex))
        let endIdx = min(targetChapters.count - 1, max(translateFromChapterIndex, translateToChapterIndex))

        let cleanKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetSlice = Array(targetChapters[startIdx...endIdx])

        let hasUntranslatedInSlice = targetSlice.contains { !LocalChapterStorage.shared.isChapterTranslated($0.id) }
        if (hasUntranslatedInSlice || !skipAlreadyTranslatedInBatch) && cleanKey.isEmpty {
            translationStatusNote = "⚠️ Bạn chưa nhập Gemini API Key! Hãy nhập API Key bên dưới."
            return
        }

        runTranslationPipeline(
            targetSlice: targetSlice,
            cleanKey: cleanKey,
            shouldSkipTranslated: skipAlreadyTranslatedInBatch,
            modeLabel: "Dịch song song 2 luồng"
        )
    }

    private func runTranslationPipeline(
        targetSlice: [DriveItem],
        cleanKey: String,
        shouldSkipTranslated: Bool,
        modeLabel: String
    ) {
        translationTask?.cancel()
        isTranslatingBatch = true
        updateKeepAwakeState()

        translationTotalCount = targetSlice.count
        translationProgressCount = 0
        translationStatusNote = "Đang khởi tạo \(modeLabel.lowercased()) (\(targetSlice.count) chương)..."
        let targetFolderId = activeTranslationFolderId
        let currentStoryTitle = activeTranslationStoryName

        translationTask = Task {
            var translatedSuccessCount = 0
            var cloudSuccessCount = 0
            var switchedModelNotice = ""
            var lastDriveWarning = ""
            var failedChaptersForRetry: [DriveItem] = []
            var pendingUploadTasks: [Task<Void, Never>] = []

            let enqueueBackgroundDriveOverwrite: (String, String?, String) -> Void = { [weak self] fileId, newTitle, content in
                guard let self, self.isCloudOverwriteConfigured else { return }
                let job = BackgroundDriveOverwriteQueue.UploadJob(
                    fileId: fileId,
                    newFileName: newTitle,
                    content: content,
                    apiKey: self.activeDriveApiKey,
                    appsScriptWebAppUrl: self.driveAppsScriptUrl,
                    accessToken: self.driveAccessToken
                )
                let uploadTask = Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    let res = await self.driveUploadQueue.performOverwrite(job)
                    if res.success {
                        LocalChapterStorage.shared.markChapterSyncedToDrive(fileId, synced: true)
                        cloudSuccessCount += 1
                        self.translatedRevisionTrigger += 1
                    } else {
                        lastDriveWarning = res.message
                    }
                }
                pendingUploadTasks.append(uploadTask)
            }

            var nextIndex = 0
            let workerCount = min(maxConcurrentTranslationWorkers, max(1, targetSlice.count))

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<workerCount {
                    group.addTask { @MainActor in
                        while !Task.isCancelled {
                            guard nextIndex < targetSlice.count else { break }
                            let currentOffset = nextIndex
                            nextIndex += 1
                            let chapter = targetSlice[currentOffset]

                            let alreadyTranslatedLocally = LocalChapterStorage.shared.isChapterTranslated(chapter.id)
                            let alreadySyncedToDrive = LocalChapterStorage.shared.isChapterSyncedToDrive(chapter.id)

                            if alreadyTranslatedLocally && shouldSkipTranslated {
                                if let localTranslatedText = LocalChapterStorage.shared.readChapterContent(chapterId: chapter.id),
                                   !localTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {

                                    if !alreadySyncedToDrive && self.isCloudOverwriteConfigured {
                                        let savedTitle = LocalChapterStorage.shared.customTitle(for: chapter.id)
                                            ?? ChapterTitleExtractor.extractUpdatedChapterTitle(
                                                rawFileName: chapter.name,
                                                storyTitle: currentStoryTitle,
                                                chapterContent: localTranslatedText
                                            )
                                        enqueueBackgroundDriveOverwrite(chapter.id, savedTitle, localTranslatedText)
                                    } else if alreadySyncedToDrive {
                                        cloudSuccessCount += 1
                                    }

                                    translatedSuccessCount += 1
                                    self.translationProgressCount += 1
                                    self.translatedRevisionTrigger += 1
                                    continue
                                }
                            }

                            self.translationCurrentChapterTitle = chapter.cleanChapterName
                            self.translationStatusNote = "Đang dịch song song (\(self.translationProgressCount + 1)/\(targetSlice.count)): \(chapter.cleanChapterName)..."

                            let outcomeTuple = await self.translateSingleChapterLocally(
                                chapter: chapter,
                                storyTitle: currentStoryTitle,
                                apiKey: cleanKey,
                                switchedModelNotice: &switchedModelNotice,
                                lastDriveWarning: &lastDriveWarning
                            )

                            if let (translatedText, extractedNewTitle) = outcomeTuple {
                                translatedSuccessCount += 1
                                enqueueBackgroundDriveOverwrite(chapter.id, extractedNewTitle, translatedText)
                            } else {
                                failedChaptersForRetry.append(chapter)
                            }

                            self.translationProgressCount += 1
                            self.translatedRevisionTrigger += 1
                        }
                    }
                }
            }

            if !failedChaptersForRetry.isEmpty && !Task.isCancelled {
                translationStatusNote = "Đang tự động thử lại \(failedChaptersForRetry.count) chương bị nghẽn mạng..."
                try? await Task.sleep(nanoseconds: 2_000_000_000)

                for (retryIdx, chapter) in failedChaptersForRetry.enumerated() {
                    if Task.isCancelled { break }
                    translationCurrentChapterTitle = chapter.cleanChapterName
                    translationStatusNote = "Thử lại (\(retryIdx + 1)/\(failedChaptersForRetry.count)): \(chapter.cleanChapterName)..."

                    if let (translatedText, extractedNewTitle) = await translateSingleChapterLocally(
                        chapter: chapter,
                        storyTitle: currentStoryTitle,
                        apiKey: cleanKey,
                        switchedModelNotice: &switchedModelNotice,
                        lastDriveWarning: &lastDriveWarning
                    ) {
                        translatedSuccessCount += 1
                        translatedRevisionTrigger += 1
                        enqueueBackgroundDriveOverwrite(chapter.id, extractedNewTitle, translatedText)
                    }
                }
            }

            if !pendingUploadTasks.isEmpty && !Task.isCancelled {
                translationStatusNote = "Đang hoàn tất đồng bộ các chương vừa dịch lên Google Drive..."
                for task in pendingUploadTasks {
                    if Task.isCancelled { break }
                    await task.value
                }
            }

            if isCloudOverwriteConfigured && !Task.isCancelled && !isSyncingToDrive {
                let remainingUnsynced = LocalChapterStorage.shared.unsyncedTranslatedChapters(in: targetFolderId == currentFolder.id ? chapters : translationTargetChapters)
                if !remainingUnsynced.isEmpty {
                    for (idx, unsyncedChap) in remainingUnsynced.enumerated() {
                        if Task.isCancelled { break }
                        guard let localText = LocalChapterStorage.shared.readChapterContent(chapterId: unsyncedChap.id),
                              !localText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            continue
                        }
                        translationCurrentChapterTitle = unsyncedChap.cleanChapterName
                        translationStatusNote = "Đang ghi đè bù lên Drive (\(idx + 1)/\(remainingUnsynced.count)): \(unsyncedChap.cleanChapterName)..."

                        let newTitle = LocalChapterStorage.shared.customTitle(for: unsyncedChap.id)
                            ?? ChapterTitleExtractor.extractUpdatedChapterTitle(
                                rawFileName: unsyncedChap.name,
                                storyTitle: currentStoryTitle,
                                chapterContent: localText
                            )

                        let job = BackgroundDriveOverwriteQueue.UploadJob(
                            fileId: unsyncedChap.id,
                            newFileName: newTitle,
                            content: localText,
                            apiKey: activeDriveApiKey,
                            appsScriptWebAppUrl: driveAppsScriptUrl,
                            accessToken: driveAccessToken
                        )
                        let res = await driveUploadQueue.performOverwrite(job)
                        if res.success {
                            LocalChapterStorage.shared.markChapterSyncedToDrive(unsyncedChap.id, synced: true)
                            cloudSuccessCount += 1
                            translatedRevisionTrigger += 1
                        } else {
                            lastDriveWarning = res.message
                        }
                    }
                }
            }

            let updatedTargetList = (targetFolderId == currentFolder.id) ? chapters : translationTargetChapters
            if !updatedTargetList.isEmpty && !targetFolderId.isEmpty {
                folderCache[targetFolderId] = (.chapters, [], updatedTargetList)
                LocalChapterStorage.shared.saveFolderSnapshotToDisk(
                    folderId: targetFolderId,
                    isChaptersMode: true,
                    folders: [],
                    chapters: updatedTargetList
                )
                await syncTranslationProgressToIntroFile(
                    folderId: targetFolderId,
                    folderName: currentStoryTitle,
                    chaptersList: updatedTargetList
                )
            }

            isTranslatingBatch = false
            updateKeepAwakeState()

            if !Task.isCancelled {
                let totalUnsyncedLeft = LocalChapterStorage.shared.unsyncedTranslatedChapters(in: chapters).count
                if isCloudOverwriteConfigured {
                    if totalUnsyncedLeft == 0 {
                        translationStatusNote = "✅ Hoàn tất! Đã dịch & ghi đè đầy đủ \(translatedSuccessCount)/\(targetSlice.count) chương lên Google Drive!\(switchedModelNotice)"
                    } else {
                        translationStatusNote = "⚠️ Đã dịch \(translatedSuccessCount)/\(targetSlice.count) chương, còn \(totalUnsyncedLeft) chương chờ lên Drive (\(lastDriveWarning))."
                    }
                } else {
                    translationStatusNote = "✅ Đã dịch & lưu \(translatedSuccessCount)/\(targetSlice.count) chương vào bộ nhớ máy!\(switchedModelNotice)"
                }
                showToast("Đã xử lý xong \(translatedSuccessCount)/\(targetSlice.count) chương!")
            }
        }
    }

    private func translateSingleChapterLocally(
        chapter: DriveItem,
        storyTitle: String,
        apiKey: String,
        switchedModelNotice: inout String,
        lastDriveWarning: inout String
    ) async -> (translatedText: String, extractedNewTitle: String?)? {
        do {
            let sourceText = try await fetchSourceTextForTranslation(chapter)

            let outcome = try await GeminiService.shared.translateChapterContent(
                rawContent: sourceText,
                customInstruction: translationPrompt,
                apiKey: apiKey,
                preferredModel: selectedGeminiModel,
                autoFallbackWhenQuotaExceeded: autoSwitchTo31OnQuota
            )

            if outcome.didAutoSwitchToFallback {
                selectedGeminiModel = outcome.usedModelChoice
                switchedModelNotice = " (Đã tự động chuyển sang \(outcome.usedModelChoice.shortBadge))"
            }

            let extractedNewTitle = ChapterTitleExtractor.extractUpdatedChapterTitle(
                rawFileName: chapter.name,
                storyTitle: storyTitle,
                chapterContent: outcome.translatedText
            )

            let cleanedTranslatedText = ChapterTitleExtractor.stripDuplicateLeadingHeaderLines(
                from: outcome.translatedText,
                storyTitle: storyTitle,
                chapterTitle: extractedNewTitle ?? chapter.cleanChapterName,
                rawFileName: chapter.name
            )

            try LocalChapterStorage.shared.overwriteChapterFile(
                chapterId: chapter.id,
                chapterName: chapter.name,
                content: cleanedTranslatedText,
                markAsTranslated: true,
                markAsSyncedToDrive: false,
                updatedChapterTitle: extractedNewTitle
            )

            chapterContentCache[chapter.id] = cleanedTranslatedText

            if let newTitle = extractedNewTitle {
                if let globalIdx = chapters.firstIndex(where: { $0.id == chapter.id }) {
                    chapters[globalIdx].name = "\(newTitle).txt"
                }
                if let targetIdx = translationTargetChapters.firstIndex(where: { $0.id == chapter.id }) {
                    translationTargetChapters[targetIdx].name = "\(newTitle).txt"
                }
                if selectedChapter?.id == chapter.id {
                    selectedChapter?.name = "\(newTitle).txt"
                }
            }

            if selectedChapter?.id == chapter.id {
                chapterContent = cleanedTranslatedText
            }

            return (cleanedTranslatedText, extractedNewTitle)
        } catch {
            lastDriveWarning = error.localizedDescription
            return nil
        }
    }

    // MARK: - Đồng bộ đẩy toàn bộ chương đã dịch lên Google Drive
    func syncAllTranslatedChaptersToDrive(
        onlyUnsynced: Bool = false,
        customChapters: [DriveItem]? = nil,
        customStoryTitle: String? = nil
    ) async {
        let sourceChapters = customChapters ?? chapters
        let targetList: [DriveItem]
        if onlyUnsynced {
            targetList = LocalChapterStorage.shared.unsyncedTranslatedChapters(in: sourceChapters)
        } else {
            targetList = sourceChapters.filter { LocalChapterStorage.shared.isChapterTranslated($0.id) }
        }

        guard !targetList.isEmpty else {
            showToast("Tất cả chương đã dịch đều đã được ghi đè lên Google Drive!")
            return
        }
        guard isCloudOverwriteConfigured else {
            showToast("Hãy dán Link Apps Script hoặc OAuth Token trước.")
            return
        }

        driveSyncTask?.cancel()
        isSyncingToDrive = true
        updateKeepAwakeState()

        driveSyncTotalCount = targetList.count
        driveSyncProgressCount = 0
        driveSyncStatusNote = "Đang ghi đè ngầm \(targetList.count) chương lên Drive..."
        let currentStoryTitle = customStoryTitle ?? currentFolder.name

        driveSyncTask = Task {
            var syncedCount = 0
            var lastErrorMsg = ""
            var nextIdx = 0
            let workers = min(2, max(1, targetList.count))

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<workers {
                    group.addTask { @MainActor in
                        while !Task.isCancelled {
                            guard nextIdx < targetList.count else { break }
                            let idx = nextIdx
                            nextIdx += 1
                            let chap = targetList[idx]

                            guard let localText = LocalChapterStorage.shared.readChapterContent(chapterId: chap.id),
                                  !localText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                self.driveSyncProgressCount += 1
                                continue
                            }

                            self.driveSyncStatusNote = "Đang ghi đè (\(self.driveSyncProgressCount + 1)/\(targetList.count)): \(chap.cleanChapterName)"

                            let newTitle = LocalChapterStorage.shared.customTitle(for: chap.id)
                                ?? ChapterTitleExtractor.extractUpdatedChapterTitle(
                                    rawFileName: chap.name,
                                    storyTitle: currentStoryTitle,
                                    chapterContent: localText
                                )

                            let job = BackgroundDriveOverwriteQueue.UploadJob(
                                fileId: chap.id,
                                newFileName: newTitle,
                                content: localText,
                                apiKey: self.activeDriveApiKey,
                                appsScriptWebAppUrl: self.driveAppsScriptUrl,
                                accessToken: self.driveAccessToken
                            )

                            let res = await self.driveUploadQueue.performOverwrite(job)
                            if res.success {
                                LocalChapterStorage.shared.markChapterSyncedToDrive(chap.id, synced: true)
                                syncedCount += 1
                                self.translatedRevisionTrigger += 1
                            } else {
                                lastErrorMsg = res.message
                            }

                            self.driveSyncProgressCount += 1
                        }
                    }
                }
            }

            isSyncingToDrive = false
            updateKeepAwakeState()

            if !Task.isCancelled {
                if syncedCount == targetList.count {
                    driveSyncStatusNote = "✅ Đã ghi đè đủ \(syncedCount)/\(targetList.count) chương lên Google Drive!"
                    showToast("Đã ghi đè \(syncedCount)/\(targetList.count) chương lên Drive!")
                } else {
                    driveSyncStatusNote = "⚠️ Đã ghi đè \(syncedCount)/\(targetList.count) chương. Lỗi: \(lastErrorMsg)"
                    showToast("Đã ghi đè \(syncedCount)/\(targetList.count) chương lên Drive")
                }
            }
        }
    }

    func cancelDriveSync() {
        driveSyncTask?.cancel()
        isSyncingToDrive = false
        updateKeepAwakeState()
        driveSyncStatusNote = "Đã dừng đồng bộ Google Drive."
    }

    func restoreOriginalFromDrive(for chapter: DriveItem) async {
        isChapterLoading = true
        defer { isChapterLoading = false }
        do {
            LocalChapterStorage.shared.removeTranslatedOverride(chapterId: chapter.id)
            chapterContentCache.removeValue(forKey: chapter.id)
            let original = try await fetchChapterText(chapter, forceRemote: true)
            if selectedChapter?.id == chapter.id {
                chapterContent = original
                pendingRestoreScrollRatio = 0.0
                pendingRestoreScrollOffsetY = 0.0
                readerScrollRestoreToken += 1
            }
            translatedRevisionTrigger += 1
            showToast("Đã khôi phục bản gốc từ Google Drive")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Điều khiển Tự động cuộn, Lưu vị trí đọc & Nghe truyện
    func toggleAutoScroll() {
        if isAutoScrolling {
            isAutoScrolling = false
            saveReadingProgress()
        } else {
            if StorySpeechManager.shared.isSpeaking {
                StorySpeechManager.shared.stop()
                showSpeechControls = false
            }
            showAutoScrollControls = true
            isAutoScrolling = true
        }
    }

    func stopAutoScroll() {
        isAutoScrolling = false
        showAutoScrollControls = false
        saveReadingProgress()
    }

    func adjustAutoScrollSpeed(delta: Double) {
        autoScrollSpeed = min(160, max(15, autoScrollSpeed + delta))
    }

    func handleReaderScrollChanged(ratio: Double, offsetY: Double, isUserInteracting: Bool) {
        let previousRatio = currentReaderScrollRatio
        currentReaderScrollRatio = ratio
        currentReaderScrollOffsetY = offsetY

        if isUserInteracting && StorySpeechManager.shared.isSpeaking && abs(ratio - previousRatio) > 0.008 {
            didUserScrollWhileSpeechActive = true
        }

        // Lưu tự động vị trí cuộn vào bộ nhớ máy khi người đọc cuộn trang hoặc đang bật tự động cuộn
        guard screenMode == .reader, isUserInteracting || isAutoScrolling else { return }
        let now = Date().timeIntervalSince1970
        let ratioDelta = abs(ratio - lastPersistedRatioValue)
        let offsetDelta = abs(offsetY - lastPersistedOffsetYValue)

        if (now - lastScrollPersistTimestamp >= 0.75) && (ratioDelta >= 0.006 || offsetDelta >= 28.0) {
            saveReadingProgress(scrollRatioOverride: ratio, scrollOffsetYOverride: offsetY)
        }
    }

    func toggleSpeechPlayback() {
        let speech = StorySpeechManager.shared
        let activeRatio = liveScrollRatioProvider?() ?? currentReaderScrollRatio
        currentReaderScrollRatio = activeRatio
        saveReadingProgress(scrollRatioOverride: activeRatio, scrollOffsetYOverride: currentReaderScrollOffsetY)

        if speech.isSpeaking {
            if didUserScrollWhileSpeechActive {
                didUserScrollWhileSpeechActive = false
                speech.jumpToScrollRatio(activeRatio)
                showSpeechControls = true
            } else {
                speech.togglePlayPause()
                showSpeechControls = true
            }
        } else {
            isAutoScrolling = false
            showAutoScrollControls = false
            showSpeechControls = true
            didUserScrollWhileSpeechActive = false
            let title = selectedChapter?.cleanChapterName ?? ""
            speech.startSpeaking(title: title, text: chapterContent, fromScrollRatio: activeRatio)
            updateKeepAwakeState()
        }
    }

    func resumeAutoFollowSpeech() {
        didUserScrollWhileSpeechActive = false
        StorySpeechManager.shared.requestScrollSync()
    }

    func stopSpeechPlayback() {
        saveReadingProgress()
        StorySpeechManager.shared.stop()
        showSpeechControls = false
        didUserScrollWhileSpeechActive = false
        updateKeepAwakeState()
    }

    func handleSpeechChapterFinished() async {
        let idx = currentChapterIndex
        guard idx >= 0, idx + 1 < chapters.count else {
            StorySpeechManager.shared.setSleepTimer(minutes: nil)
            showToast("Đã đọc xong chương cuối cùng!")
            showSpeechControls = false
            updateKeepAwakeState()
            return
        }
        let nextChap = chapters[idx + 1]
        if var state = readingStates[currentFolder.id], state.chapterId == nextChap.id {
            state.scrollRatio = 0.0
            state.scrollOffsetY = 0.0
            readingStates[currentFolder.id] = state
        }
        await openChapter(nextChap)
        if screenMode == .reader && !chapterContent.isEmpty && !isChapterLoading {
            currentReaderScrollRatio = 0.0
            currentReaderScrollOffsetY = 0.0
            didUserScrollWhileSpeechActive = false
            let title = selectedChapter?.cleanChapterName ?? ""
            StorySpeechManager.shared.startSpeaking(title: title, text: chapterContent, fromScrollRatio: 0.0)
            updateKeepAwakeState()
        }
    }
}
