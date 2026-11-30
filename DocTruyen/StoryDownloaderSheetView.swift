import SwiftUI
import UIKit
import PhotosUI

enum DriveDestinationMode: String, CaseIterable, Identifiable {
    case newFolder = "new"
    case existingFolder = "existing"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newFolder: return "Tạo thư mục mới"
        case .existingFolder: return "Thư mục có sẵn"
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

    /// Số chương sẽ tải từ ô Từ chương -> Đến chương (tối đa 200 chương mỗi lượt)
    var computedChapterCount: Int {
        guard let from = parsedFromChapter, from > 0 else { return 1 }
        guard let to = parsedToChapter, to >= from else { return 1 }
        return min(200, max(1, to - from + 1))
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

    func resolveTargetDestination() -> (targetFolderId: String, newFolderName: String?)? {
        switch destinationMode {
        case .existingFolder:
            let id = selectedFolderId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else {
                statusText = "⚠️ Vui lòng chọn thư mục bộ truyện trên Drive."
                return nil
            }
            return (id, nil)

        case .newFolder:
            let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                statusText = "⚠️ Vui lòng nhập tên thư mục bộ truyện mới."
                return nil
            }
            return ("", name)
        }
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
                statusText = "🤖 AI Gemini đang phân tích các nút mũi tên & điều hướng trên trang..."
                let learned = try await scraper.scanAndLearnNextButtonWithAI(
                    apiKey: viewModel.geminiApiKey,
                    preferredModel: viewModel.selectedGeminiModel
                )
                learnedRuleRevision += 1
                statusText = "✅ Đã ghi nhớ nút Chương sau cho \(learned.rule.host): \(learned.rule.cssSelector) (\(learned.rule.reason))"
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
                        statusText = "✅ Đã đọc xong (\(result.wordCount) từ) & AI đã nhớ nút Chương sau cho \(learned.rule.host)!"
                        isWorking = false
                        viewModel.updateKeepAwakeState()
                        return
                    }
                }

                statusText = "✅ Đã đọc xong (\(result.wordCount) từ). Bạn có thể kiểm tra rồi bấm \"Lưu lên Drive\"."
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
                statusText = "✅ Đã trích xuất xong (\(result.wordCount) từ). Bấm \"Lưu lên Drive\" để lưu file .txt."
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
        guard let dest = resolveTargetDestination() else { return }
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

                if let prevUrl = previewResult?.url, !prevUrl.isEmpty {
                    urlInput = prevUrl
                }
                if let chNum = parsedFromChapter ?? previewResult?.detectedChapterNumber {
                    lastSavedChapterNumber = chNum
                }

                if let createdFolderId = res.folderId, !createdFolderId.isEmpty {
                    if dest.newFolderName != nil {
                        selectedFolderId = createdFolderId
                        destinationMode = .existingFolder
                    }
                    await viewModel.handleDownloadedChapterUploaded(
                        folderId: createdFolderId,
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
        guard let dest = resolveTargetDestination() else { return }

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
            var currentResult: ScrapedChapterResult?
            var runningNumber = initialManualNum
            var successCount = 0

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
                            statusText = "🤖 Lần đầu gặp \(host) — AI đang quét tìm nút mũi tên / Chương sau..."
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

                        // Lưu ngay link & số chương vừa tải thành công vào UserDefaults để tắt app vẫn nhớ chính xác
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
                    } else {
                        if uploadRes.needsAppsScriptUpgrade {
                            needsScriptUpgradeBanner = true
                        }
                        logs.insert(DownloaderLogItem(fileName: fileName, message: uploadRes.message, isSuccess: false), at: 0)
                        statusText = "⚠️ Dừng ở chương \(index + 1): \(uploadRes.message)"
                        break
                    }

                    if index < totalToFetch - 1 {
                        try? await Task.sleep(nanoseconds: 600_000_000)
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

// MARK: - Giao diện Tải truyện về Drive (đóng/ẩn sheet không hủy tác vụ tải ngầm)
struct StoryDownloaderSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var manager = StoryDownloaderManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showEmbeddedBrowser: Bool = false
    @State private var selectedCoverPhotoItem: PhotosPickerItem?

    private let quickCounts: [Int] = [1, 5, 10, 20, 50]

    private var currentInputHost: String? {
        SiteNextButtonMemory.normalizedHost(from: manager.urlInput)
    }

    private var rememberedRuleForCurrentSite: SiteNextButtonRule? {
        let _ = manager.learnedRuleRevision
        guard let host = currentInputHost else { return nil }
        return SiteNextButtonMemory.shared.rule(forHost: host)
    }

    var body: some View {
        NavigationStack {
            Form {
                urlInputSection
                driveDestinationSection
                downloadOptionsSection
                actionSection

                if manager.previewResult != nil {
                    previewSection
                }

                if !manager.logs.isEmpty {
                    logsSection
                }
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
                        // Chỉ ẩn giao diện — KHÔNG hủy tác vụ tải đang chạy ngầm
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

    // MARK: - Section 1: Nhập Link chương truyện
    private var urlInputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if let lastChap = manager.lastSavedChapterNumber, !manager.urlInput.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.orange)
                        Text("Đã nhớ chương gần nhất: Chương \(lastChap)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                TextField("Dán link chương truyện (https://...)", text: $manager.urlInput)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .padding(10)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 6) {
                    Button {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            manager.urlInput = clip
                            manager.autoDetectStartNumberFromInput()
                        } else {
                            viewModel.showToast("Bộ nhớ tạm đang trống")
                        }
                    } label: {
                        Label("Dán", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)

                    if !manager.urlInput.isEmpty {
                        Button(role: .destructive) {
                            manager.urlInput = ""
                        } label: {
                            Label("Xóa", systemImage: "xmark.circle")
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Spacer(minLength: 4)

                    Button {
                        showEmbeddedBrowser.toggle()
                        if showEmbeddedBrowser && !manager.urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task {
                                try? await manager.scraper.loadURLOnly(manager.urlInput)
                            }
                        }
                    } label: {
                        Label(showEmbeddedBrowser ? "Ẩn web" : "Mở web", systemImage: "safari")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                if let host = currentInputHost {
                    aiNextButtonMemoryCard(host: host)
                }

                if showEmbeddedBrowser {
                    embeddedBrowserBlock
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("1. Đường link chương truyện")
        } footer: {
            Text("App tự lưu link chương tải gần nhất và thư mục hiện tại kể cả khi bạn tắt hẳn app.")
        }
    }

    private func aiNextButtonMemoryCard(host: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let rule = rememberedRuleForCurrentSite {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .foregroundStyle(.green)
                    Text("Đã nhớ nút Chương sau cho \(host)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Text("Selector: \(rule.cssSelector) • \(rule.reason)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Button {
                        manager.startManualAIScanForNextButton(viewModel: viewModel)
                    } label: {
                        Label("AI quét lại", systemImage: "sparkles")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(manager.isWorking)

                    Button(role: .destructive) {
                        SiteNextButtonMemory.shared.deleteRule(forHost: host)
                        manager.learnedRuleRevision += 1
                        viewModel.showToast("Đã xóa bộ nhớ nút Chương sau của \(host)")
                    } label: {
                        Label("Xóa nhớ", systemImage: "trash")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(manager.isWorking)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.orange)
                    Text("Chưa nhớ nút: \(host)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        manager.startManualAIScanForNextButton(viewModel: viewModel)
                    } label: {
                        Text("AI quét")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(manager.isWorking)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
                    Label("Tải lại web", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    manager.startExtractFromCurrentBrowserPage(viewModel: viewModel)
                } label: {
                    Label("Lấy nội dung", systemImage: "text.viewfinder")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(manager.isWorking)
            }

            ScraperWebViewContainer(webView: manager.scraper.webView)
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
        }
    }

    // MARK: - Section 2: Thư mục lưu trên Google Drive
    private var driveDestinationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Nơi lưu", selection: $manager.destinationMode) {
                    ForEach(DriveDestinationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if manager.destinationMode == .newFolder {
                    TextField("Nhập tên thư mục truyện mới...", text: $manager.newFolderName)
                        .font(.subheadline)
                        .padding(10)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("Tự động tạo thư mục con bên trong Drive tổng của phần đọc truyện (nếu trùng tên sẽ lưu tiếp vào thư mục đó).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    if viewModel.rootStoryFolders.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text("Đang tải danh sách thư mục trên Drive tổng...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Picker("Thư mục bộ truyện", selection: $manager.selectedFolderId) {
                            ForEach(viewModel.rootStoryFolders) { folder in
                                Text(folder.name).tag(folder.id)
                            }
                        }
                        .pickerStyle(.menu)

                        if !manager.selectedFolderId.isEmpty {
                            HStack(spacing: 8) {
                                PhotosPicker(selection: $selectedCoverPhotoItem, matching: .images) {
                                    HStack(spacing: 6) {
                                        if viewModel.isUploadingFolderCover {
                                            ProgressView()
                                                .scaleEffect(0.75)
                                        } else {
                                            Image(systemName: "photo.badge.plus")
                                        }
                                        Text(viewModel.isUploadingFolderCover ? "Đang tải ảnh bìa..." : "Nhập ảnh bìa thư mục")
                                            .font(.caption.weight(.bold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(viewModel.isUploadingFolderCover)

                                if (viewModel.screenMode == .chapters || viewModel.screenMode == .reader),
                                   viewModel.currentFolder.id != manager.selectedFolderId,
                                   viewModel.rootStoryFolders.contains(where: { $0.id == viewModel.currentFolder.id }) {
                                    Button {
                                        manager.selectedFolderId = viewModel.currentFolder.id
                                    } label: {
                                        Text("Dùng truyện đang mở")
                                            .font(.caption2.weight(.bold))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                if !viewModel.isCloudOverwriteConfigured {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Chưa cấu hình Link Apps Script (hoặc OAuth Token) để ghi file lên Drive", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                viewModel.showSettingsSheet = true
                            }
                        } label: {
                            Text("Mở Cài đặt để dán Link Apps Script")
                                .font(.caption.weight(.bold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                if manager.needsScriptUpgradeBanner {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Cần cập nhật mã Google Apps Script phiên bản mới", systemImage: "arrow.up.circle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                        Text("Mã Apps Script cũ chưa có lệnh tạo file mới hoặc tải ảnh bìa. Hãy vào Cài đặt -> Copy mã Apps Script mới và bấm Deploy bản mới.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                viewModel.showSettingsSheet = true
                            }
                        } label: {
                            Text("Mở Cài đặt lấy mã Apps Script mới")
                                .font(.caption.weight(.bold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("2. Thư mục lưu trên Google Drive")
        }
    }

    // MARK: - Section 3: Chọn khoảng chương tải (Từ chương X -> Đến chương Y)
    private var downloadOptionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Từ chương")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("1", text: $manager.fromChapterText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.headline.weight(.bold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .frame(maxWidth: .infinity)

                    Image(systemName: "arrow.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.top, 18)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Đến chương")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("5", text: $manager.toChapterText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.headline.weight(.bold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .frame(maxWidth: .infinity)
                }

                if manager.isChapterRangeInvalid {
                    Text("⚠️ Chương kết thúc phải lớn hơn hoặc bằng chương bắt đầu.")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    HStack {
                        Text("Tổng cộng:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(manager.computedChapterCount) chương")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        if let f = manager.parsedFromChapter, let t = manager.parsedToChapter, t >= f {
                            Text("(Chương \(f) → \(t))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickCounts, id: \.self) { count in
                            Button {
                                manager.applyQuickCount(count)
                            } label: {
                                Text(count == 1 ? "1 chương" : "+\(count) chương")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(manager.computedChapterCount == count ? Color.orange : Color.secondary.opacity(0.15))
                                    .foregroundStyle(manager.computedChapterCount == count ? Color.white : Color.primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Toggle("Đánh số đầu file (vd: 0001 - Tên chương.txt)", isOn: $manager.useNumberPrefix)
                    .font(.subheadline)

                Toggle("Ghi đè nếu trùng tên file .txt trên Drive", isOn: $manager.overwriteIfExists)
                    .font(.subheadline)
            }
            .padding(.vertical, 4)
        } header: {
            Text("3. Chọn khoảng chương & file .txt")
        }
    }

    // MARK: - Section 4: Nút thực thi & Trạng thái
    private var actionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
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

                        Text("Bạn có thể bấm \"Ẩn (chạy ngầm)\" ở góc trên để quay ra đọc truyện, app vẫn tiếp tục tải ngầm.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Button(role: .destructive) {
                            manager.stopDownloading(viewModel: viewModel)
                        } label: {
                            Label("Dừng tải", systemImage: "stop.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    let count = manager.computedChapterCount
                    Button {
                        manager.startDownloadAndUploadPipeline(viewModel: viewModel)
                    } label: {
                        Label(
                            count == 1
                                ? "Đọc 1 chương & Lưu .txt lên Drive"
                                : "Tải \(count) chương & Lưu .txt lên Drive",
                            systemImage: "icloud.and.arrow.up.fill"
                        )
                        .font(.subheadline.weight(.bold))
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
                                .font(.subheadline.weight(.semibold))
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
                            .padding(.top, 2)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Section 5: Xem trước & Lưu thủ công
    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tên file .txt:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("Tên file .txt", text: $manager.editableFileName)
                        .font(.subheadline.weight(.semibold))
                        .padding(9)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if let res = manager.previewResult {
                    HStack(spacing: 12) {
                        Label("\(res.wordCount) từ", systemImage: "text.word.spacing")
                        Label("\(manager.editableContent.count) ký tự", systemImage: "character.cursor.ibeam")
                        if rememberedRuleForCurrentSite != nil || res.nextChapterUrl != nil || res.hasSpaNextButton {
                            Label("Có chương sau", systemImage: "arrow.right.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                TextEditor(text: $manager.editableContent)
                    .frame(minHeight: 170, maxHeight: 260)
                    .font(.system(size: 13))
                    .padding(6)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 10) {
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
            .padding(.vertical, 4)
        } header: {
            Text("Xem trước chương đã đọc")
        }
    }

    // MARK: - Section 6: Nhật ký tải
    private var logsSection: some View {
        Section {
            ForEach(manager.logs) { entry in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(entry.isSuccess ? Color.green : Color.orange)
                        .font(.subheadline)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.fileName)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                        Text(entry.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Kết quả tải gần nhất")
        }
    }

    // MARK: - Khởi tạo thư mục (ưu tiên giữ lại thư mục & link đã lưu lần trước)
    private func prepareInitialSelection() async {
        await viewModel.ensureRootStoryFoldersLoaded()

        // Nếu đang tải ngầm hoặc đã nhớ thư mục trước đó -> giữ nguyên không ghi đè
        if manager.isWorking { return }

        if manager.destinationMode == .existingFolder && !manager.selectedFolderId.isEmpty {
            if viewModel.rootStoryFolders.contains(where: { $0.id == manager.selectedFolderId }) {
                return
            }
        }

        if manager.destinationMode == .newFolder && !manager.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }

        if viewModel.screenMode == .chapters || viewModel.screenMode == .reader {
            let currentId = viewModel.currentFolder.id
            if viewModel.rootStoryFolders.contains(where: { $0.id == currentId }) {
                manager.destinationMode = .existingFolder
                manager.selectedFolderId = currentId
                return
            }
        }

        if manager.selectedFolderId.isEmpty, let first = viewModel.rootStoryFolders.first {
            manager.selectedFolderId = first.id
        }
    }
}
