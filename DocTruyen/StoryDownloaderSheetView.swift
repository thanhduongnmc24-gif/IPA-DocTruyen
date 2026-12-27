import SwiftUI
import UIKit
import PhotosUI

enum DriveDestinationMode: String, CaseIterable, Identifiable {
    case newFolder = "new"
    case existingFolder = "existing"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newFolder: return "Tạo mới"
        case .existingFolder: return "Có sẵn"
        }
    }
}

struct DownloaderLogItem: Identifiable {
    let id = UUID()
    let fileName: String
    let message: String
    let isSuccess: Bool
}

// MARK: - Singleton quản lý tải truyện chạy ngầm & lưu trạng thái qua các lần tắt app
@MainActor
final class StoryDownloaderManager: ObservableObject {
    static let shared = StoryDownloaderManager()

    let scraper = WebChapterScraperService()

    private enum Keys {
        static let lastUrl = "doctruyen_dl_last_url_v1"
        static let destMode = "doctruyen_dl_dest_mode_v1"
        static let folderId = "doctruyen_dl_folder_id_v1"
        static let newFolderName = "doctruyen_dl_new_folder_v1"
        static let fromChapter = "doctruyen_dl_from_chap_v1"
        static let toChapter = "doctruyen_dl_to_chap_v1"
        static let lastSavedChapter = "doctruyen_dl_last_chap_num_v1"
        static let useNumberPrefix = "doctruyen_dl_use_prefix_v1"
        static let overwriteIfExists = "doctruyen_dl_overwrite_v1"
    }

    @Published var urlInput: String {
        didSet { UserDefaults.standard.set(urlInput, forKey: Keys.lastUrl) }
    }
    @Published var introUrlInput: String = ""
    @Published var destinationMode: DriveDestinationMode {
        didSet { UserDefaults.standard.set(destinationMode.rawValue, forKey: Keys.destMode) }
    }
    @Published var selectedFolderId: String {
        didSet { UserDefaults.standard.set(selectedFolderId, forKey: Keys.folderId) }
    }
    @Published var newFolderName: String {
        didSet { UserDefaults.standard.set(newFolderName, forKey: Keys.newFolderName) }
    }
    @Published var fromChapterText: String {
        didSet { UserDefaults.standard.set(fromChapterText, forKey: Keys.fromChapter) }
    }
    @Published var toChapterText: String {
        didSet { UserDefaults.standard.set(toChapterText, forKey: Keys.toChapter) }
    }
    @Published var lastSavedChapterNumber: Int? {
        didSet {
            if let num = lastSavedChapterNumber {
                UserDefaults.standard.set(num, forKey: Keys.lastSavedChapter)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.lastSavedChapter)
            }
        }
    }
    @Published var useNumberPrefix: Bool {
        didSet { UserDefaults.standard.set(useNumberPrefix, forKey: Keys.useNumberPrefix) }
    }
    @Published var overwriteIfExists: Bool {
        didSet { UserDefaults.standard.set(overwriteIfExists, forKey: Keys.overwriteIfExists) }
    }

    @Published var isWorking: Bool = false
    @Published var isFetchingIntro: Bool = false
    @Published var statusText: String = ""
    @Published var progressCompleted: Int = 0
    @Published var progressTotal: Int = 1

    @Published var previewResult: ScrapedChapterResult?
    @Published var editableFileName: String = ""
    @Published var editableContent: String = ""
    @Published var exportedTempFileURL: URL?

    @Published var logs: [DownloaderLogItem] = []
    @Published var needsScriptUpgradeBanner: Bool = false
    @Published var learnedRuleRevision: Int = 0
    @Published var historyRevision: Int = 0
    @Published var selectedHistoryFolderId: String = ""

    private var activeTask: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        self.urlInput = d.string(forKey: Keys.lastUrl) ?? ""
        if let rawMode = d.string(forKey: Keys.destMode),
           let mode = DriveDestinationMode(rawValue: rawMode) {
            self.destinationMode = mode
        } else {
            self.destinationMode = .newFolder
        }
        self.selectedFolderId = d.string(forKey: Keys.folderId) ?? ""
        self.newFolderName = d.string(forKey: Keys.newFolderName) ?? ""
        self.fromChapterText = d.string(forKey: Keys.fromChapter) ?? "1"
        self.toChapterText = d.string(forKey: Keys.toChapter) ?? "5"
        if d.object(forKey: Keys.lastSavedChapter) != nil {
            let v = d.integer(forKey: Keys.lastSavedChapter)
            self.lastSavedChapterNumber = v > 0 ? v : nil
        } else {
            self.lastSavedChapterNumber = nil
        }
        if d.object(forKey: Keys.useNumberPrefix) != nil {
            self.useNumberPrefix = d.bool(forKey: Keys.useNumberPrefix)
        } else {
            self.useNumberPrefix = true
        }
        if d.object(forKey: Keys.overwriteIfExists) != nil {
            self.overwriteIfExists = d.bool(forKey: Keys.overwriteIfExists)
        } else {
            self.overwriteIfExists = true
        }
    }

    var parsedFromChapter: Int? {
        Int(fromChapterText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var parsedToChapter: Int? {
        Int(toChapterText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Số chương sẽ tải từ ô Từ chương -> Đến chương (KHÔNG giới hạn 200 chương)
    var computedChapterCount: Int {
        guard let from = parsedFromChapter, from > 0 else { return 1 }
        guard let to = parsedToChapter, to >= from else { return 1 }
        return max(1, to - from + 1)
    }

    var isChapterRangeInvalid: Bool {
        if let from = parsedFromChapter, let to = parsedToChapter, to < from {
            return true
        }
        return false
    }

    func applyQuickCount(_ count: Int) {
        let start = max(1, parsedFromChapter ?? 1)
        fromChapterText = "\(start)"
        toChapterText = "\(start + max(1, count) - 1)"
    }

    func applyHistoryEntry(_ entry: DownloadHistoryEntry, viewModel: AppViewModel, showToastNotice: Bool = true) {
        selectedHistoryFolderId = entry.folderId
        urlInput = entry.lastChapterUrl
        destinationMode = .existingFolder
        selectedFolderId = entry.folderId
        let ch = max(1, entry.lastChapterNumber)
        lastSavedChapterNumber = ch
        fromChapterText = "\(ch)"
        toChapterText = "\(ch)"
        if showToastNotice {
            viewModel.showToast("Đã điền chương cuối (\(entry.folderName) • Ch. \(ch))")
        }
    }

    func autoDetectStartNumberFromInput() {
        if let num = ChapterFilenameBuilder.extractChapterNumber(from: "", url: urlInput), num > 0 {
            let oldCount = computedChapterCount
            fromChapterText = "\(num)"
            if let currentTo = parsedToChapter, currentTo < num {
                toChapterText = "\(num + max(1, oldCount) - 1)"
            }
        }
    }

    func stopDownloading(viewModel: AppViewModel) {
        activeTask?.cancel()
        activeTask = nil
        isWorking = false
        statusText = "Đã dừng quá trình tải."
        viewModel.updateKeepAwakeState()
    }

    func resolveTargetDestination(viewModel: AppViewModel) -> (targetFolderId: String, newFolderName: String?, displayFolderName: String)? {
        switch destinationMode {
        case .existingFolder:
            let id = selectedFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else {
                statusText = "⚠️ Vui lòng chọn thư mục bộ truyện trên Drive."
                return nil
            }
            let name = viewModel.rootStoryFolders.first(where: { $0.id == id })?.name ?? "Truyện Drive"
            return (id, nil, name)

        case .newFolder:
            let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                statusText = "⚠️ Vui lòng nhập tên thư mục bộ truyện mới."
                return nil
            }
            return ("", name, name)
        }
    }

    private func recordDownloadHistory(
        folderId: String,
        folderName: String,
        chapterUrl: String,
        chapterNumber: Int,
        chapterTitle: String
    ) {
        guard !folderId.isEmpty, !chapterUrl.isEmpty else { return }
        let entry = DownloadHistoryEntry(
            folderId: folderId,
            folderName: folderName.isEmpty ? "Truyện Drive" : folderName,
            lastChapterUrl: chapterUrl,
            lastChapterNumber: max(1, chapterNumber),
            lastChapterTitle: chapterTitle,
            updatedAt: Date().timeIntervalSince1970
        )
        DownloadHistoryStore.shared.save(entry)
        selectedHistoryFolderId = folderId
        historyRevision += 1
    }

    private func writeTempTxtFile(fileName: String, content: String) -> URL? {
        let safeName = ChapterFilenameBuilder.sanitizeFilenameComponent(fileName)
        let finalName = safeName.lowercased().hasSuffix(".txt") ? safeName : "\(safeName).txt"
        let tempUrl = FileManager.default.temporaryDirectory.appendingPathComponent(finalName)
        do {
            try content.write(to: tempUrl, atomically: true, encoding: .utf8)
            return tempUrl
        } catch {
            return nil
        }
    }

    private func applyPreview(result: ScrapedChapterResult, chapterNumberOverride: Int?) {
        let resolvedNum = chapterNumberOverride ?? result.detectedChapterNumber
        let fileName = ChapterFilenameBuilder.buildFileName(
            rawTitle: result.title,
            chapterNumber: resolvedNum,
            useNumberPrefix: useNumberPrefix
        )
        let fullTxt = ChapterFilenameBuilder.buildFinalTxtContent(
            title: result.title,
            body: result.content
        )
        previewResult = result
        editableFileName = fileName
        editableContent = fullTxt
        exportedTempFileURL = writeTempTxtFile(fileName: fileName, content: fullTxt)
    }

    func startManualAIScanForNextButton(viewModel: AppViewModel) {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "🤖 Đang mở trang web để AI quét tìm nút mũi tên / Chương sau..."
        viewModel.updateKeepAwakeState()

        activeTask = Task {
            do {
                if scraper.currentLoadedURLString != trimmedUrl {
                    try await scraper.loadURLOnly(trimmedUrl)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
                statusText = "🤖 AI Gemini đang phân tích các nút mũi tên & điều hướng..."
                let learned = try await scraper.scanAndLearnNextButtonWithAI(
                    apiKey: viewModel.geminiApiKey,
                    preferredModel: viewModel.selectedGeminiModel
                )
                learnedRuleRevision += 1
                statusText = "✅ Đã ghi nhớ nút Chương sau cho \(learned.rule.host): \(learned.rule.cssSelector)"
                viewModel.showToast("AI đã ghi nhớ nút Chương sau cho \(learned.rule.host)!")
            } catch is CancellationError {
                statusText = "Đã hủy quét AI."
            } catch {
                statusText = "⚠️ \(error.localizedDescription)"
            }
            isWorking = false
            viewModel.updateKeepAwakeState()
        }
    }

    func startStandaloneIntroDownload(viewModel: AppViewModel) {
        let trimmedIntro = introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIntro.isEmpty else { return }
        guard let dest = resolveTargetDestination(viewModel: viewModel) else { return }

        let cleanKey = viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            statusText = "⚠️ Chưa nhập Gemini API Key trong Cài đặt nên AI chưa thể dịch giới thiệu."
            return
        }

        isFetchingIntro = true
        needsScriptUpgradeBanner = false
        statusText = "🤖 Đang quét trang giới thiệu & dịch bằng AI..."

        Task {
            let okFolderId = await fetchTranslateAndUploadIntro(
                introUrl: trimmedIntro,
                targetFolderId: dest.targetFolderId,
                newFolderName: dest.newFolderName,
                displayFolderName: dest.displayFolderName,
                viewModel: viewModel
            )
            if let okFolderId, !okFolderId.isEmpty {
                if dest.newFolderName != nil {
                    selectedFolderId = okFolderId
                    destinationMode = .existingFolder
                }
                await viewModel.handleDownloadedChapterUploaded(
                    folderId: okFolderId,
                    createdNewFolder: dest.newFolderName != nil
                )
            }
            isFetchingIntro = false
        }
    }

    func fetchTranslateAndUploadIntro(
        introUrl: String,
        targetFolderId: String,
        newFolderName: String?,
        displayFolderName: String,
        viewModel: AppViewModel
    ) async -> String? {
        let cleanKey = viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return nil }

        do {
            let rawText = try await scraper.loadAndExtractStoryIntroRawText(urlString: introUrl)
            statusText = "🤖 AI Gemini đang dịch thông tin giới thiệu truyện..."
            let extracted = try await GeminiService.shared.extractAndTranslateStoryMetadata(
                pageUrl: introUrl,
                rawPageText: rawText,
                apiKey: cleanKey,
                preferredModel: viewModel.selectedGeminiModel
            )

            let meta = StoryMetadata(
                folderId: targetFolderId,
                sourceUrl: introUrl,
                title: extracted.title.isEmpty ? displayFolderName : extracted.title,
                author: extracted.author,
                genres: extracted.genres,
                chapterCountText: extracted.chapterCount,
                status: extracted.status,
                synopsis: extracted.synopsis,
                updatedAt: Date().timeIntervalSince1970
            )
            let txtContent = meta.formattedTxtContent()

            statusText = "☁️ Đang lưu \(StoryMetadata.introFileName) lên Google Drive..."
            let uploadRes = await DriveService.shared.uploadTextFileToDrive(
                targetFolderId: targetFolderId,
                parentFolderId: viewModel.activeRootFolderId,
                newFolderName: newFolderName,
                fileName: StoryMetadata.introFileName,
                content: txtContent,
                overwriteIfExists: true,
                appsScriptWebAppUrl: viewModel.driveAppsScriptUrl,
                accessToken: viewModel.driveAccessToken
            )

            if uploadRes.success {
                let finalFolderId = uploadRes.folderId ?? targetFolderId
                if !finalFolderId.isEmpty {
                    let savedMeta = StoryMetadata(
                        folderId: finalFolderId,
                        sourceUrl: introUrl,
                        title: meta.title,
                        author: meta.author,
                        genres: meta.genres,
                        chapterCountText: meta.chapterCountText,
                        status: meta.status,
                        synopsis: meta.synopsis,
                        updatedAt: Date().timeIntervalSince1970
                    )
                    StoryMetadataStore.shared.save(savedMeta)
                    viewModel.storyMetadataRevision += 1
                }
                logs.insert(DownloaderLogItem(fileName: StoryMetadata.introFileName, message: "Đã dịch & lưu giới thiệu lên Drive", isSuccess: true), at: 0)
                statusText = "✅ Đã lưu \(StoryMetadata.introFileName) lên Google Drive!"
                viewModel.showToast("Đã lưu 0000 - Giới thiệu.txt!")
                return finalFolderId
            } else {
                if uploadRes.needsAppsScriptUpgrade {
                    needsScriptUpgradeBanner = true
                }
                logs.insert(DownloaderLogItem(fileName: StoryMetadata.introFileName, message: uploadRes.message, isSuccess: false), at: 0)
                statusText = "⚠️ Không lưu được \(StoryMetadata.introFileName): \(uploadRes.message)"
                return nil
            }
        } catch {
            logs.insert(DownloaderLogItem(fileName: StoryMetadata.introFileName, message: error.localizedDescription, isSuccess: false), at: 0)
            statusText = "⚠️ Lỗi quét giới thiệu: \(error.localizedDescription)"
            return nil
        }
    }

    func startPreviewOnly(viewModel: AppViewModel) {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "Đang mở trang web và đọc nội dung chương..."
        viewModel.updateKeepAwakeState()

        let manualStartNum = parsedFromChapter

        activeTask = Task {
            do {
                let result = try await scraper.loadAndExtract(urlString: trimmedUrl)
                applyPreview(result: result, chapterNumberOverride: manualStartNum)

                if let host = SiteNextButtonMemory.normalizedHost(from: result.url),
                   SiteNextButtonMemory.shared.rule(forHost: host) == nil,
                   !viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    statusText = "🤖 Lần đầu gặp \(host) — AI đang quét ghi nhớ nút Chương sau..."
                    if let learned = try? await scraper.scanAndLearnNextButtonWithAI(
                        apiKey: viewModel.geminiApiKey,
                        preferredModel: viewModel.selectedGeminiModel
                    ) {
                        learnedRuleRevision += 1
                        statusText = "✅ Đã đọc xong (\(result.wordCount) từ) & nhớ nút Chương sau (\(learned.rule.host))"
                        isWorking = false
                        viewModel.updateKeepAwakeState()
                        return
                    }
                }

                statusText = "✅ Đã đọc xong (\(result.wordCount) từ). Kiểm tra rồi bấm \"Lưu lên Drive\"."
            } catch is CancellationError {
                statusText = "Đã hủy đọc chương."
            } catch {
                statusText = "⚠️ \(error.localizedDescription)"
            }
            isWorking = false
            viewModel.updateKeepAwakeState()
        }
    }

    func startExtractFromCurrentBrowserPage(viewModel: AppViewModel) {
        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "Đang trích xuất nội dung từ trang web đang mở..."
        viewModel.updateKeepAwakeState()

        let manualStartNum = parsedFromChapter

        activeTask = Task {
            do {
                let result = try await scraper.extractFromCurrentLoadedPage()
                applyPreview(result: result, chapterNumberOverride: manualStartNum)
                if !result.url.isEmpty {
                    urlInput = result.url
                }
                statusText = "✅ Đã trích xuất xong (\(result.wordCount) từ)."
            } catch is CancellationError {
                statusText = "Đã hủy."
            } catch {
                statusText = "⚠️ \(error.localizedDescription)"
            }
            isWorking = false
            viewModel.updateKeepAwakeState()
        }
    }

    func uploadPreviewedChapterToDrive(viewModel: AppViewModel) {
        guard let dest = resolveTargetDestination(viewModel: viewModel) else { return }
        let fileName = editableFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = editableContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fileName.isEmpty, !content.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        needsScriptUpgradeBanner = false
        statusText = "Đang tải file \(fileName) lên Google Drive..."
        viewModel.updateKeepAwakeState()

        activeTask = Task {
            let res = await DriveService.shared.uploadTextFileToDrive(
                targetFolderId: dest.targetFolderId,
                parentFolderId: viewModel.activeRootFolderId,
                newFolderName: dest.newFolderName,
                fileName: fileName,
                content: content,
                overwriteIfExists: overwriteIfExists,
                appsScriptWebAppUrl: viewModel.driveAppsScriptUrl,
                accessToken: viewModel.driveAccessToken
            )

            if res.success {
                let finalName = res.fileName ?? fileName
                logs.insert(DownloaderLogItem(fileName: finalName, message: res.message, isSuccess: true), at: 0)
                statusText = "✅ \(res.message): \(finalName)"
                viewModel.showToast("Đã lưu \(finalName) lên Google Drive!")

                let savedUrl = (previewResult?.url.isEmpty == false) ? previewResult!.url : urlInput
                if !savedUrl.isEmpty { urlInput = savedUrl }
                let chNum = parsedFromChapter ?? previewResult?.detectedChapterNumber ?? 1
                lastSavedChapterNumber = chNum

                let resolvedFolderId = res.folderId ?? dest.targetFolderId
                let resolvedFolderName = res.folderName ?? dest.displayFolderName
                if !resolvedFolderId.isEmpty {
                    recordDownloadHistory(
                        folderId: resolvedFolderId,
                        folderName: resolvedFolderName,
                        chapterUrl: savedUrl,
                        chapterNumber: chNum,
                        chapterTitle: previewResult?.title ?? finalName
                    )
                    if dest.newFolderName != nil {
                        selectedFolderId = resolvedFolderId
                        destinationMode = .existingFolder
                    }
                    await viewModel.handleDownloadedChapterUploaded(
                        folderId: resolvedFolderId,
                        createdNewFolder: dest.newFolderName != nil
                    )
                }
            } else {
                if res.needsAppsScriptUpgrade {
                    needsScriptUpgradeBanner = true
                }
                logs.insert(DownloaderLogItem(fileName: fileName, message: res.message, isSuccess: false), at: 0)
                statusText = "⚠️ \(res.message)"
            }

            isWorking = false
            viewModel.updateKeepAwakeState()
        }
    }

    func startDownloadAndUploadPipeline(viewModel: AppViewModel) {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }
        if isChapterRangeInvalid {
            statusText = "⚠️ Số chương kết thúc phải lớn hơn hoặc bằng số chương bắt đầu."
            return
        }
        guard let dest = resolveTargetDestination(viewModel: viewModel) else { return }

        // Không còn giới hạn 200 chương!
        let totalToFetch = computedChapterCount
        let initialManualNum = parsedFromChapter
        let createdNewFolderFlag = (dest.newFolderName != nil)

        activeTask?.cancel()
        isWorking = true
        needsScriptUpgradeBanner = false
        progressCompleted = 0
        progressTotal = totalToFetch
        statusText = "Đang đọc chương 1/\(totalToFetch)..."
        viewModel.updateKeepAwakeState()

        activeTask = Task {
            var activeTargetFolderId = dest.targetFolderId
            var activeNewFolderName = dest.newFolderName
            var activeFolderDisplayName = dest.displayFolderName
            var currentResult: ScrapedChapterResult?
            var runningNumber = initialManualNum
            var successCount = 0
            var visitedURLKeys = Set<String>()
            var visitedContentFingerprints = Set<String>()

            // Nếu có dán link giới thiệu truyện -> tự động quét, dịch và lưu 0000 - Giới thiệu.txt trước
            let pendingIntro = introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pendingIntro.isEmpty && !viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let resolvedIntroFolderId = await fetchTranslateAndUploadIntro(
                    introUrl: pendingIntro,
                    targetFolderId: activeTargetFolderId,
                    newFolderName: activeNewFolderName,
                    displayFolderName: activeFolderDisplayName,
                    viewModel: viewModel
                ), !resolvedIntroFolderId.isEmpty {
                    activeTargetFolderId = resolvedIntroFolderId
                    activeNewFolderName = nil
                    selectedFolderId = resolvedIntroFolderId
                    destinationMode = .existingFolder
                }
            }

            for index in 0..<totalToFetch {
                if Task.isCancelled { break }

                let displayChapLabel = runningNumber.map { "chương \($0)" } ?? "chương \(index + 1)"
                statusText = "Đang đọc \(displayChapLabel) (\(index + 1)/\(totalToFetch))..."

                do {
                    let scraped: ScrapedChapterResult
                    if index == 0 {
                        scraped = try await scraper.loadAndExtract(urlString: trimmedUrl)

                        if let host = SiteNextButtonMemory.normalizedHost(from: scraped.url),
                           SiteNextButtonMemory.shared.rule(forHost: host) == nil,
                           !viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            statusText = "🤖 Lần đầu gặp \(host) — AI đang quét tìm nút Chương sau..."
                            if let _ = try? await scraper.scanAndLearnNextButtonWithAI(
                                apiKey: viewModel.geminiApiKey,
                                preferredModel: viewModel.selectedGeminiModel
                            ) {
                                learnedRuleRevision += 1
                            }
                        }
                    } else if let prev = currentResult {
                        scraped = try await scraper.navigateToNextChapterAndExtract(
                            from: prev,
                            geminiApiKey: viewModel.geminiApiKey,
                            preferredModel: viewModel.selectedGeminiModel,
                            onStatusUpdate: { [weak self] note in
                                self?.statusText = note
                                self?.learnedRuleRevision += 1
                            }
                        )
                    } else {
                        break
                    }

                    let scrapedUrlKey = WebChapterScraperService.comparableURLKey(scraped.url)
                    let normalizedBody = scraped.content
                        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let contentFp = "\(scraped.title.lowercased())|\(normalizedBody.prefix(240))|\(normalizedBody.suffix(120))|\(normalizedBody.count)"

                    if index > 0 {
                        let isDuplicateUrl = !scrapedUrlKey.isEmpty && visitedURLKeys.contains(scrapedUrlKey)
                        let isDuplicateBody = !normalizedBody.isEmpty && visitedContentFingerprints.contains(contentFp)
                        if isDuplicateUrl || isDuplicateBody {
                            let msg = "Phát hiện lặp lại chương đã tải (\(scraped.title)). Đã tự dừng để tránh tải trùng."
                            logs.insert(DownloaderLogItem(fileName: scraped.title, message: msg, isSuccess: false), at: 0)
                            statusText = "⚠️ Dừng ở chương \(index + 1): \(msg)"
                            break
                        }
                        if let prevUrl = currentResult?.url,
                           let backwardReason = WebChapterScraperService.backwardChapterReason(fromURL: prevUrl, toURL: scraped.url) {
                            logs.insert(DownloaderLogItem(fileName: scraped.title, message: backwardReason, isSuccess: false), at: 0)
                            statusText = "⚠️ Dừng ở chương \(index + 1): \(backwardReason)"
                            break
                        }
                    }

                    if !scrapedUrlKey.isEmpty {
                        visitedURLKeys.insert(scrapedUrlKey)
                    }
                    if !normalizedBody.isEmpty {
                        visitedContentFingerprints.insert(contentFp)
                    }

                    currentResult = scraped
                    let chapterNumForThisFile: Int?
                    if let rNum = runningNumber {
                        chapterNumForThisFile = rNum
                        runningNumber = rNum + 1
                    } else if let detected = scraped.detectedChapterNumber {
                        chapterNumForThisFile = detected
                        runningNumber = detected + 1
                    } else {
                        chapterNumForThisFile = nil
                    }

                    let fileName = ChapterFilenameBuilder.buildFileName(
                        rawTitle: scraped.title,
                        chapterNumber: chapterNumForThisFile,
                        useNumberPrefix: useNumberPrefix
                    )
                    let fullTxt = ChapterFilenameBuilder.buildFinalTxtContent(
                        title: scraped.title,
                        body: scraped.content
                    )

                    if totalToFetch == 1 || index == totalToFetch - 1 {
                        previewResult = scraped
                        editableFileName = fileName
                        editableContent = fullTxt
                        exportedTempFileURL = writeTempTxtFile(fileName: fileName, content: fullTxt)
                    }

                    statusText = "Đang lưu \(fileName) lên Drive (\(index + 1)/\(totalToFetch))..."

                    let uploadRes = await DriveService.shared.uploadTextFileToDrive(
                        targetFolderId: activeTargetFolderId,
                        parentFolderId: viewModel.activeRootFolderId,
                        newFolderName: activeNewFolderName,
                        fileName: fileName,
                        content: fullTxt,
                        overwriteIfExists: overwriteIfExists,
                        appsScriptWebAppUrl: viewModel.driveAppsScriptUrl,
                        accessToken: viewModel.driveAccessToken
                    )

                    if uploadRes.success {
                        successCount += 1
                        progressCompleted = index + 1
                        let savedName = uploadRes.fileName ?? fileName
                        logs.insert(DownloaderLogItem(fileName: savedName, message: uploadRes.message, isSuccess: true), at: 0)

                        if !scraped.url.isEmpty {
                            urlInput = scraped.url
                        }
                        if let chNum = chapterNumForThisFile {
                            lastSavedChapterNumber = chNum
                            fromChapterText = "\(chNum)"
                            if let curTo = parsedToChapter, curTo < chNum {
                                toChapterText = "\(chNum)"
                            }
                        }

                        if let resolvedFolderId = uploadRes.folderId, !resolvedFolderId.isEmpty {
                            activeTargetFolderId = resolvedFolderId
                            activeNewFolderName = nil
                            selectedFolderId = resolvedFolderId
                            destinationMode = .existingFolder
                        }
                        if let resolvedFolderName = uploadRes.folderName, !resolvedFolderName.isEmpty {
                            activeFolderDisplayName = resolvedFolderName
                        }

                        // Lưu lịch sử chương cuối cùng theo từng bộ truyện
                        if !activeTargetFolderId.isEmpty {
                            recordDownloadHistory(
                                folderId: activeTargetFolderId,
                                folderName: activeFolderDisplayName,
                                chapterUrl: scraped.url.isEmpty ? urlInput : scraped.url,
                                chapterNumber: chapterNumForThisFile ?? (index + 1),
                                chapterTitle: scraped.title
                            )
                        }
                    } else {
                        if uploadRes.needsAppsScriptUpgrade {
                            needsScriptUpgradeBanner = true
                        }
                        logs.insert(DownloaderLogItem(fileName: fileName, message: uploadRes.message, isSuccess: false), at: 0)
                        statusText = "⚠️ Dừng ở chương \(index + 1): \(uploadRes.message)"
                        break
                    }

                    if index < totalToFetch - 1 {
                        try? await Task.sleep(nanoseconds: 550_000_000)
                    }
                } catch is CancellationError {
                    statusText = "Đã dừng tải (đã lưu \(successCount)/\(totalToFetch) chương)."
                    break
                } catch {
                    statusText = "⚠️ Chương \(index + 1): \(error.localizedDescription)"
                    logs.insert(DownloaderLogItem(fileName: "Chương \(index + 1)", message: error.localizedDescription, isSuccess: false), at: 0)
                    break
                }
            }

            if successCount > 0 {
                if !activeTargetFolderId.isEmpty {
                    await viewModel.handleDownloadedChapterUploaded(
                        folderId: activeTargetFolderId,
                        createdNewFolder: createdNewFolderFlag
                    )
                }
                if !statusText.hasPrefix("⚠️") {
                    statusText = "✅ Hoàn tất! Đã tải và lưu \(successCount)/\(totalToFetch) chương (.txt) lên Google Drive."
                }
                viewModel.showToast("Đã tải xong \(successCount) chương lên Drive!")
            }

            isWorking = false
            viewModel.updateKeepAwakeState()
        }
    }
}

// MARK: - Giao diện Tải truyện về Drive (Thiết kế gọn gàng dạng thẻ, bỏ giới hạn 200 chương, có combobox lịch sử & link giới thiệu)
struct StoryDownloaderSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var manager = StoryDownloaderManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showEmbeddedBrowser: Bool = false
    @State private var showPreviewEditor: Bool = false
    @State private var selectedCoverPhotoItem: PhotosPickerItem?

    private let quickCounts: [Int] = [1, 10, 50, 100, 500]

    private var currentInputHost: String? {
        SiteNextButtonMemory.normalizedHost(from: manager.urlInput)
    }

    private var rememberedRuleForCurrentSite: SiteNextButtonRule? {
        let _ = manager.learnedRuleRevision
        guard let host = currentInputHost else { return nil }
        return SiteNextButtonMemory.shared.rule(forHost: host)
    }

    private var downloadHistoryEntries: [DownloadHistoryEntry] {
        let _ = manager.historyRevision
        return DownloadHistoryStore.shared.allEntries()
    }

    private var selectedFolderDisplayName: String {
        if let f = viewModel.rootStoryFolders.first(where: { $0.id == manager.selectedFolderId }) {
            return f.name
        }
        return viewModel.rootStoryFolders.isEmpty ? "Đang tải..." : "Chọn thư mục truyện"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if !downloadHistoryEntries.isEmpty {
                        historyComboboxCard
                    }

                    urlAndAISectionCard
                    driveDestinationCard
                    introLinkCard
                    chapterRangeCard
                    actionAndStatusCard

                    if manager.previewResult != nil {
                        previewCard
                    }

                    if !manager.logs.isEmpty {
                        logsCard
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Tải truyện về Drive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Ẩn bàn phím") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(manager.isWorking ? "Ẩn (chạy ngầm)" : "Đóng") {
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .task {
                await prepareInitialSelection()
            }
            .onChange(of: selectedCoverPhotoItem) { newItem in
                guard let newItem else { return }
                let folderId = manager.selectedFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !folderId.isEmpty else {
                    viewModel.showToast("Hãy chọn một thư mục truyện có sẵn trước khi tải ảnh bìa.")
                    selectedCoverPhotoItem = nil
                    return
                }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let (ok, msg) = await viewModel.uploadFolderCoverImage(folderId: folderId, rawImageData: data)
                        if !ok && msg.contains("uploadImage") {
                            manager.needsScriptUpgradeBanner = true
                        }
                    } else {
                        viewModel.showToast("Không đọc được file ảnh vừa chọn.")
                    }
                    selectedCoverPhotoItem = nil
                }
            }
        }
    }

    // MARK: - Card 0: Combobox Lịch sử chương cuối cùng của truyện đã tải
    private var historyComboboxCard: some View {
        let selectedEntry = downloadHistoryEntries.first(where: { $0.folderId == manager.selectedHistoryFolderId })
            ?? downloadHistoryEntries.first

        return HStack(spacing: 9) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.orange)

            Menu {
                ForEach(downloadHistoryEntries) { entry in
                    Button {
                        manager.applyHistoryEntry(entry, viewModel: viewModel)
                    } label: {
                        Text("\(entry.folderName) • Ch. \(entry.lastChapterNumber)")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    DownloadHistoryStore.shared.clearAll()
                    manager.selectedHistoryFolderId = ""
                    manager.historyRevision += 1
                    viewModel.showToast("Đã xóa lịch sử tải truyện")
                } label: {
                    Label("Xóa tất cả lịch sử", systemImage: "trash")
                }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Lịch sử chương cuối đã tải")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(selectedEntry.map { "\($0.folderName) • Ch. \($0.lastChapterNumber)" } ?? "Chọn truyện đã tải")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.orange)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 1: Link chương & AI Nút Chương sau
    private var urlAndAISectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Link chương bắt đầu", systemImage: "link")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    compactIconPill(icon: "doc.on.clipboard", label: "Dán", tint: Color.accentColor) {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            manager.urlInput = clip
                            manager.autoDetectStartNumberFromInput()
                        } else {
                            viewModel.showToast("Bộ nhớ tạm đang trống")
                        }
                    }

                    if !manager.urlInput.isEmpty {
                        compactIconPill(icon: "xmark", label: nil, tint: .red) {
                            manager.urlInput = ""
                        }
                    }

                    compactIconPill(icon: "safari", label: showEmbeddedBrowser ? "Ẩn" : "Web", tint: .blue) {
                        showEmbeddedBrowser.toggle()
                        if showEmbeddedBrowser && !manager.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { try? await manager.scraper.loadURLOnly(manager.urlInput) }
                        }
                    }
                }
            }

            TextField("Dán link chương truyện (https://...)", text: $manager.urlInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .onChange(of: manager.urlInput) { _ in
                    manager.autoDetectStartNumberFromInput()
                }

            if let host = currentInputHost {
                compactAINextButtonBar(host: host)
            }

            if showEmbeddedBrowser {
                embeddedBrowserBlock
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func compactAINextButtonBar(host: String) -> some View {
        HStack(spacing: 6) {
            if let rule = rememberedRuleForCurrentSite {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.green)

                Text("\(host) (\(rule.cssSelector))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button {
                    manager.startManualAIScanForNextButton(viewModel: viewModel)
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                }
                .disabled(manager.isWorking)

                Button(role: .destructive) {
                    SiteNextButtonMemory.shared.deleteRule(forHost: host)
                    manager.learnedRuleRevision += 1
                    viewModel.showToast("Đã xóa bộ nhớ nút Chương sau của \(host)")
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.red.opacity(0.14))
                        .foregroundStyle(.red)
                        .clipShape(Capsule())
                }
                .disabled(manager.isWorking)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.orange)

                Text("Chưa nhớ nút Chương sau • \(host)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button {
                    manager.startManualAIScanForNextButton(viewModel: viewModel)
                } label: {
                    Text("AI quét")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                .disabled(manager.isWorking)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var embeddedBrowserBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    Task {
                        do {
                            try await manager.scraper.loadURLOnly(manager.urlInput)
                        } catch {
                            manager.statusText = "⚠️ \(error.localizedDescription)"
                        }
                    }
                } label: {
                    Label("Tải lại", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    manager.startExtractFromCurrentBrowserPage(viewModel: viewModel)
                } label: {
                    Label("Lấy nội dung trang đang mở", systemImage: "text.viewfinder")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(manager.isWorking)
            }

            ScraperWebViewContainer(webView: manager.scraper.webView)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
        }
    }

    // MARK: - Card 2: Thư mục lưu trên Google Drive & Ảnh bìa
    private var driveDestinationCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Thư mục Drive", systemImage: "folder.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Nơi lưu", selection: $manager.destinationMode) {
                    ForEach(DriveDestinationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 170)
            }

            if manager.destinationMode == .existingFolder {
                Menu {
                    ForEach(viewModel.rootStoryFolders) { folder in
                        Button {
                            manager.selectedFolderId = folder.id
                        } label: {
                            Text(folder.name)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "books.vertical.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                        Text(selectedFolderDisplayName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            } else {
                TextField("Nhập tên thư mục bộ truyện mới...", text: $manager.newFolderName)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedCoverPhotoItem, matching: .images) {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 12, weight: .bold))
                        Text("Ảnh bìa thư mục")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.13))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .disabled(manager.destinationMode == .newFolder || manager.selectedFolderId.isEmpty)

                if viewModel.screenMode == .chapters || viewModel.screenMode == .reader {
                    Button {
                        let curId = viewModel.currentFolder.id
                        if viewModel.rootStoryFolders.contains(where: { $0.id == curId }) {
                            manager.destinationMode = .existingFolder
                            manager.selectedFolderId = curId
                            viewModel.showToast("Đã chọn thư mục: \(viewModel.currentFolder.name)")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "book.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("Truyện đang mở")
                                .font(.system(size: 12, weight: .bold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.orange.opacity(0.14))
                        .foregroundStyle(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }

            if !viewModel.isCloudOverwriteConfigured {
                warningBox(
                    title: "Chưa cấu hình Link Apps Script để ghi file lên Drive",
                    buttonTitle: "Mở Cài đặt dán Link Apps Script"
                )
            }

            if manager.needsScriptUpgradeBanner {
                warningBox(
                    title: "Cần cập nhật mã Apps Script mới trong Cài đặt & bấm Deploy bản mới",
                    buttonTitle: "Lấy mã Apps Script mới"
                )
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 2.5: Link giới thiệu truyện -> Lưu 0000 - Giới thiệu.txt
    private var introLinkCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Link giới thiệu truyện (tùy chọn)", systemImage: "text.book.closed.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    compactIconPill(icon: "doc.on.clipboard", label: "Dán", tint: Color.accentColor) {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            manager.introUrlInput = clip
                        }
                    }
                    if !manager.introUrlInput.isEmpty {
                        compactIconPill(icon: "xmark", label: nil, tint: .red) {
                            manager.introUrlInput = ""
                        }
                    }
                }
            }

            TextField("Dán link trang giới thiệu -> AI quét & dịch thành 0000 - Giới thiệu.txt", text: $manager.introUrlInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            if !manager.introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    manager.startStandaloneIntroDownload(viewModel: viewModel)
                } label: {
                    HStack(spacing: 6) {
                        if manager.isFetchingIntro {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .bold))
                        }
                        Text(manager.isFetchingIntro ? "Đang quét, dịch & lưu 0000 - Giới thiệu.txt..." : "Quét, Dịch & Lưu 0000 - Giới thiệu.txt")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.blue)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .disabled(manager.isWorking || manager.isFetchingIntro)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 3: Khoảng chương (Từ -> Đến, KHÔNG giới hạn 200)
    private var chapterRangeCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Khoảng chương tải", systemImage: "list.number")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Tổng: \(manager.computedChapterCount) chương")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Từ chương")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("1", text: $manager.fromChapterText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 16)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Đến chương")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("5", text: $manager.toChapterText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickCounts, id: \.self) { step in
                        Button {
                            manager.applyQuickCount(step)
                        } label: {
                            Text(step == 1 ? "1 chương" : "+\(step)")
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(manager.computedChapterCount == step ? Color.orange : Color(.tertiarySystemBackground))
                                .foregroundStyle(manager.computedChapterCount == step ? Color.white : Color.primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Toggle("Đánh số 0001", isOn: $manager.useNumberPrefix)
                    .font(.caption.weight(.semibold))
                    .toggleStyle(.switch)
                Toggle("Ghi đè trùng", isOn: $manager.overwriteIfExists)
                    .font(.caption.weight(.semibold))
                    .toggleStyle(.switch)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 4: Thực thi & Trạng thái
    private var actionAndStatusCard: some View {
        let count = manager.computedChapterCount
        let fromNum = manager.parsedFromChapter ?? 1
        let toNum = manager.parsedToChapter ?? fromNum

        return VStack(alignment: .leading, spacing: 9) {
            if manager.isWorking {
                VStack(alignment: .leading, spacing: 8) {
                    if manager.progressTotal > 1 {
                        ProgressView(value: Double(manager.progressCompleted), total: Double(max(manager.progressTotal, 1)))
                            .tint(.orange)
                    } else {
                        ProgressView()
                            .tint(.orange)
                    }
                    Text(manager.statusText.isEmpty ? "Đang đọc chương truyện..." : manager.statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)

                    Button(role: .destructive) {
                        manager.stopDownloading(viewModel: viewModel)
                    } label: {
                        Label("Dừng tải", systemImage: "stop.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button {
                    manager.startDownloadAndUploadPipeline(viewModel: viewModel)
                } label: {
                    Label(
                        count == 1
                            ? "Đọc chương \(fromNum) & Lưu .txt lên Drive"
                            : "Tải \(count) chương (\(fromNum) → \(toNum)) lên Drive",
                        systemImage: "icloud.and.arrow.up.fill"
                    )
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(manager.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manager.isChapterRangeInvalid)

                if count == 1 {
                    Button {
                        manager.startPreviewOnly(viewModel: viewModel)
                    } label: {
                        Label("Đọc thử & Xem trước nội dung", systemImage: "doc.text.magnifyingglass")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .disabled(manager.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !manager.statusText.isEmpty {
                    Text(manager.statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(manager.statusText.hasPrefix("⚠️") ? .red : .green)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 5: Xem trước chương
    private var previewCard: some View {
        DisclosureGroup(isExpanded: $showPreviewEditor) {
            VStack(alignment: .leading, spacing: 9) {
                TextField("Tên file .txt", text: $manager.editableFileName)
                    .font(.caption.weight(.bold))
                    .padding(8)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                TextEditor(text: $manager.editableContent)
                    .frame(minHeight: 150, maxHeight: 230)
                    .font(.system(size: 13))
                    .padding(6)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 8) {
                    Button {
                        manager.uploadPreviewedChapterToDrive(viewModel: viewModel)
                    } label: {
                        Label("Lưu lên Drive", systemImage: "icloud.and.arrow.up.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(manager.isWorking || manager.editableContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let fileURL = manager.exportedTempFileURL {
                        ShareLink(item: fileURL) {
                            Label("Lưu .txt máy", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                    .foregroundStyle(.blue)
                Text("Xem trước: \(manager.editableFileName)")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 6: Nhật ký tải
    private var logsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Kết quả tải gần nhất (\(manager.logs.count))")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            ForEach(manager.logs.prefix(15)) { entry in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(entry.isSuccess ? Color.green : Color.orange)
                        .font(.caption)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.fileName)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                        Text(entry.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func warningBox(title: String, buttonTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.orange)
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    viewModel.showSettingsSheet = true
                }
            } label: {
                Text(buttonTitle)
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func compactIconPill(icon: String, label: String?, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                if let label {
                    Text(label)
                        .font(.system(size: 11, weight: .bold))
                }
            }
            .padding(.horizontal, label == nil ? 8 : 9)
            .padding(.vertical, 5)
            .background(tint.opacity(0.14))
            .foregroundStyle(tint)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func prepareInitialSelection() async {
        await viewModel.ensureRootStoryFoldersLoaded()

        if manager.selectedFolderId.isEmpty {
            if let latest = DownloadHistoryStore.shared.allEntries().first {
                manager.applyHistoryEntry(latest, viewModel: viewModel, showToastNotice: false)
            } else if viewModel.screenMode == .chapters || viewModel.screenMode == .reader,
                      viewModel.rootStoryFolders.contains(where: { $0.id == viewModel.currentFolder.id }) {
                manager.destinationMode = .existingFolder
                manager.selectedFolderId = viewModel.currentFolder.id
            } else if let first = viewModel.rootStoryFolders.first {
                manager.selectedFolderId = first.id
            }
        }
    }
}
