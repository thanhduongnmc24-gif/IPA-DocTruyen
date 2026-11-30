import SwiftUI
import UIKit

private enum DriveDestinationMode: String, CaseIterable, Identifiable {
    case existingFolder = "existing"
    case newFolder = "new"
    case customFolderId = "custom"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .existingFolder: return "Thư mục có sẵn"
        case .newFolder: return "Tạo truyện mới"
        case .customFolderId: return "Link / ID khác"
        }
    }
}

private struct DownloaderLogItem: Identifiable {
    let id = UUID()
    let fileName: String
    let message: String
    let isSuccess: Bool
}

struct StoryDownloaderSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @StateObject private var scraper = WebChapterScraperService()

    @State private var urlInput: String = ""
    @State private var showEmbeddedBrowser: Bool = false

    @State private var destinationMode: DriveDestinationMode = .existingFolder
    @State private var selectedFolderId: String = ""
    @State private var newFolderName: String = ""
    @State private var customFolderInput: String = ""

    @State private var chapterCountToDownload: Int = 1
    @State private var useNumberPrefix: Bool = true
    @State private var startChapterNumberText: String = ""
    @State private var overwriteIfExists: Bool = true

    @State private var isWorking: Bool = false
    @State private var statusText: String = ""
    @State private var progressCompleted: Int = 0
    @State private var progressTotal: Int = 1
    @State private var activeTask: Task<Void, Never>?

    @State private var previewResult: ScrapedChapterResult?
    @State private var editableFileName: String = ""
    @State private var editableContent: String = ""
    @State private var exportedTempFileURL: URL?

    @State private var logs: [DownloaderLogItem] = []
    @State private var needsScriptUpgradeBanner: Bool = false
    @State private var learnedRuleRevision: Int = 0

    private let quickCounts: [Int] = [1, 5, 10, 20, 50]

    private var currentInputHost: String? {
        SiteNextButtonMemory.normalizedHost(from: urlInput)
    }

    private var rememberedRuleForCurrentSite: SiteNextButtonRule? {
        let _ = learnedRuleRevision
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

                if previewResult != nil {
                    previewSection
                }

                if !logs.isEmpty {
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
                    Button("Đóng") {
                        activeTask?.cancel()
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .task {
                await prepareInitialSelection()
            }
            .onDisappear {
                activeTask?.cancel()
            }
        }
    }

    // MARK: - Section 1: Nhập Link chương truyện
    private var urlInputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Dán link chương truyện (https://...)", text: $urlInput)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .padding(10)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 8) {
                    Button {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            urlInput = clip
                            autoDetectStartNumberFromInput()
                        } else {
                            viewModel.showToast("Bộ nhớ tạm đang trống")
                        }
                    } label: {
                        Label("Dán link", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if !urlInput.isEmpty {
                        Button(role: .destructive) {
                            urlInput = ""
                        } label: {
                            Label("Xóa", systemImage: "xmark.circle")
                                .font(.caption.weight(.bold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()

                    Button {
                        showEmbeddedBrowser.toggle()
                        if showEmbeddedBrowser && !urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task {
                                try? await scraper.loadURLOnly(urlInput)
                            }
                        }
                    } label: {
                        Label(showEmbeddedBrowser ? "Ẩn web" : "Mở web", systemImage: "safari")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
            Text("Lần đầu tải nhiều chương từ một trang web mới, AI Gemini sẽ tự động quét tìm nút mũi tên / Chương sau và ghi nhớ riêng cho trang web đó.")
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
                        startManualAIScanForNextButton()
                    } label: {
                        Label("AI quét lại", systemImage: "sparkles")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isWorking)

                    Button(role: .destructive) {
                        SiteNextButtonMemory.shared.deleteRule(forHost: host)
                        learnedRuleRevision += 1
                        viewModel.showToast("Đã xóa bộ nhớ nút Chương sau của \(host)")
                    } label: {
                        Label("Xóa nhớ", systemImage: "trash")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isWorking)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.orange)
                    Text("Chưa nhớ nút Chương sau cho \(host)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        startManualAIScanForNextButton()
                    } label: {
                        Text("AI quét ngay")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isWorking)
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
                            try await scraper.loadURLOnly(urlInput)
                        } catch {
                            statusText = "⚠️ \(error.localizedDescription)"
                        }
                    }
                } label: {
                    Label("Tải link trên web", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    startExtractFromCurrentBrowserPage()
                } label: {
                    Label("Lấy nội dung trang đang mở", systemImage: "text.viewfinder")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isWorking)
            }

            ScraperWebViewContainer(webView: scraper.webView)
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
                Picker("Nơi lưu", selection: $destinationMode) {
                    ForEach(DriveDestinationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if destinationMode == .existingFolder {
                    if viewModel.rootStoryFolders.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.8)
                            Text("Đang tải danh sách thư mục trên Drive...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Picker("Thư mục bộ truyện", selection: $selectedFolderId) {
                            ForEach(viewModel.rootStoryFolders) { folder in
                                Text(folder.name).tag(folder.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                } else if destinationMode == .newFolder {
                    TextField("Nhập tên bộ truyện mới trên Drive...", text: $newFolderName)
                        .font(.subheadline)
                        .padding(10)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text("Sẽ tự động tạo thư mục con mới bên trong thư mục gốc Google Drive của bạn (nếu trùng tên sẽ lưu vào thư mục đã có).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Dán link drive.google.com/drive/folders/... hoặc Folder ID", text: $customFolderInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption)
                        .padding(10)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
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

                if needsScriptUpgradeBanner {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Cần cập nhật mã Google Apps Script phiên bản mới", systemImage: "arrow.up.circle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                        Text("Mã Apps Script cũ của bạn chỉ hỗ trợ ghi đè file có sẵn. Hãy vào Cài đặt -> Copy mã Apps Script mới (đã thêm lệnh tạo file .txt mới) và bấm Deploy bản mới.")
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

    // MARK: - Section 3: Tùy chọn tải & đặt tên file
    private var downloadOptionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Số chương tải liên tiếp:")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(chapterCountToDownload) chương")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.orange)
                    Stepper("", value: $chapterCountToDownload, in: 1...200)
                        .labelsHidden()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickCounts, id: \.self) { count in
                            Button {
                                chapterCountToDownload = count
                            } label: {
                                Text(count == 1 ? "1 chương" : "\(count) chương")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(chapterCountToDownload == count ? Color.orange : Color.secondary.opacity(0.15))
                                    .foregroundStyle(chapterCountToDownload == count ? Color.white : Color.primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Toggle("Đánh số đầu file (vd: 0001 - Tên chương.txt)", isOn: $useNumberPrefix)
                    .font(.subheadline)

                if useNumberPrefix {
                    HStack {
                        Text("Số chương bắt đầu (bỏ trống để tự nhận diện):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        TextField("Tự động", text: $startChapterNumberText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 82)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .font(.subheadline.weight(.semibold))
                    }
                }

                Toggle("Ghi đè nếu trùng tên file .txt trên Drive", isOn: $overwriteIfExists)
                    .font(.subheadline)
            }
            .padding(.vertical, 4)
        } header: {
            Text("3. Tùy chọn file .txt")
        }
    }

    // MARK: - Section 4: Nút thực thi & Trạng thái
    private var actionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if isWorking {
                    VStack(alignment: .leading, spacing: 8) {
                        if progressTotal > 1 {
                            ProgressView(value: Double(progressCompleted), total: Double(max(progressTotal, 1)))
                                .tint(.orange)
                        } else {
                            ProgressView()
                                .tint(.orange)
                        }
                        Text(statusText.isEmpty ? "Đang đọc chương truyện..." : statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)

                        Button(role: .destructive) {
                            activeTask?.cancel()
                            isWorking = false
                            statusText = "Đã dừng quá trình tải."
                        } label: {
                            Label("Dừng tải", systemImage: "stop.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    Button {
                        startDownloadAndUploadPipeline()
                    } label: {
                        Label(
                            chapterCountToDownload == 1
                                ? "Đọc chương & Lưu .txt lên Drive"
                                : "Tải \(chapterCountToDownload) chương & Lưu .txt lên Drive",
                            systemImage: "icloud.and.arrow.up.fill"
                        )
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if chapterCountToDownload == 1 {
                        Button {
                            startPreviewOnly()
                        } label: {
                            Label("Đọc thử & Xem trước nội dung", systemImage: "doc.text.magnifyingglass")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                        .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !statusText.isEmpty {
                        Text(statusText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(statusText.hasPrefix("⚠️") ? .red : .green)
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
                    TextField("Tên file .txt", text: $editableFileName)
                        .font(.subheadline.weight(.semibold))
                        .padding(9)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                if let res = previewResult {
                    HStack(spacing: 12) {
                        Label("\(res.wordCount) từ", systemImage: "text.word.spacing")
                        Label("\(editableContent.count) ký tự", systemImage: "character.cursor.ibeam")
                        if rememberedRuleForCurrentSite != nil || res.nextChapterUrl != nil || res.hasSpaNextButton {
                            Label("Có chương sau", systemImage: "arrow.right.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                TextEditor(text: $editableContent)
                    .frame(minHeight: 170, maxHeight: 260)
                    .font(.system(size: 13))
                    .padding(6)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 10) {
                    Button {
                        uploadPreviewedChapterToDrive()
                    } label: {
                        Label("Lưu lên Drive", systemImage: "icloud.and.arrow.up.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(isWorking || editableContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let fileURL = exportedTempFileURL {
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
            ForEach(logs) { entry in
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

    // MARK: - Logic Helpers
    private func prepareInitialSelection() async {
        await viewModel.ensureRootStoryFoldersLoaded()

        if viewModel.screenMode == .chapters || viewModel.screenMode == .reader {
            let currentId = viewModel.currentFolder.id
            if viewModel.rootStoryFolders.contains(where: { $0.id == currentId }) {
                destinationMode = .existingFolder
                selectedFolderId = currentId
                if startChapterNumberText.isEmpty && !viewModel.chapters.isEmpty {
                    startChapterNumberText = "\(viewModel.chapters.count + 1)"
                }
                return
            }
        }

        if selectedFolderId.isEmpty, let first = viewModel.rootStoryFolders.first {
            selectedFolderId = first.id
        }
    }

    private func autoDetectStartNumberFromInput() {
        if let num = ChapterFilenameBuilder.extractChapterNumber(from: "", url: urlInput) {
            startChapterNumberText = "\(num)"
        }
    }

    private func resolveTargetDestination() -> (targetFolderId: String, newFolderName: String?)? {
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

        case .customFolderId:
            let extracted = DriveInputParser.extractFolderId(from: customFolderInput)
            guard !extracted.isEmpty else {
                statusText = "⚠️ Link hoặc Folder ID Google Drive không hợp lệ."
                return nil
            }
            return (extracted, nil)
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

    private func startManualAIScanForNextButton() {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "🤖 Đang mở trang web để AI quét tìm nút mũi tên / Chương sau..."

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
        }
    }

    private func startPreviewOnly() {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "Đang mở trang web và đọc nội dung chương..."

        let manualStartNum = Int(startChapterNumberText.trimmingCharacters(in: .whitespacesAndNewlines))

        activeTask = Task {
            do {
                let result = try await scraper.loadAndExtract(urlString: trimmedUrl)
                applyPreview(result: result, chapterNumberOverride: manualStartNum)

                // Nếu lần đầu gặp web này và đã có Gemini API Key, tự động quét ghi nhớ nút Chương sau luôn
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
        }
    }

    private func startExtractFromCurrentBrowserPage() {
        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "Đang trích xuất nội dung từ trang web đang mở..."

        let manualStartNum = Int(startChapterNumberText.trimmingCharacters(in: .whitespacesAndNewlines))

        activeTask = Task {
            do {
                let result = try await scraper.extractFromCurrentLoadedPage()
                applyPreview(result: result, chapterNumberOverride: manualStartNum)
                statusText = "✅ Đã trích xuất xong (\(result.wordCount) từ). Bấm \"Lưu lên Drive\" để lưu file .txt."
            } catch is CancellationError {
                statusText = "Đã hủy."
            } catch {
                statusText = "⚠️ \(error.localizedDescription)"
            }
            isWorking = false
        }
    }

    private func uploadPreviewedChapterToDrive() {
        guard let dest = resolveTargetDestination() else { return }
        let fileName = editableFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = editableContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fileName.isEmpty, !content.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        needsScriptUpgradeBanner = false
        statusText = "Đang tải file \(fileName) lên Google Drive..."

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

                if let createdFolderId = res.folderId, !createdFolderId.isEmpty {
                    await viewModel.handleDownloadedChapterUploaded(
                        folderId: createdFolderId,
                        createdNewFolder: dest.newFolderName != nil
                    )
                    if dest.newFolderName != nil {
                        selectedFolderId = createdFolderId
                        destinationMode = .existingFolder
                    }
                }
            } else {
                if res.needsAppsScriptUpgrade {
                    needsScriptUpgradeBanner = true
                }
                logs.insert(DownloaderLogItem(fileName: fileName, message: res.message, isSuccess: false), at: 0)
                statusText = "⚠️ \(res.message)"
            }

            isWorking = false
        }
    }

    private func startDownloadAndUploadPipeline() {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }
        guard let dest = resolveTargetDestination() else { return }

        activeTask?.cancel()
        isWorking = true
        needsScriptUpgradeBanner = false
        progressCompleted = 0
        progressTotal = chapterCountToDownload
        statusText = "Đang đọc chương 1/\(chapterCountToDownload)..."

        let totalToFetch = chapterCountToDownload
        let initialManualNum = Int(startChapterNumberText.trimmingCharacters(in: .whitespacesAndNewlines))
        let createdNewFolderFlag = (dest.newFolderName != nil)

        activeTask = Task {
            var activeTargetFolderId = dest.targetFolderId
            var activeNewFolderName = dest.newFolderName
            var currentResult: ScrapedChapterResult?
            var runningNumber = initialManualNum
            var successCount = 0

            for index in 0..<totalToFetch {
                if Task.isCancelled { break }

                statusText = "Đang đọc chương \(index + 1)/\(totalToFetch)..."

                do {
                    let scraped: ScrapedChapterResult
                    if index == 0 {
                        scraped = try await scraper.loadAndExtract(urlString: trimmedUrl)

                        // Nếu lần đầu gặp web này và đã có Gemini API Key -> AI quét tìm & ghi nhớ nút Chương sau ngay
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
                            onStatusUpdate: { note in
                                statusText = note
                                learnedRuleRevision += 1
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

                    statusText = "Đang lưu \(fileName) lên Google Drive (\(index + 1)/\(totalToFetch))..."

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

                        if let resolvedFolderId = uploadRes.folderId, !resolvedFolderId.isEmpty {
                            activeTargetFolderId = resolvedFolderId
                            activeNewFolderName = nil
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
                    if createdNewFolderFlag {
                        selectedFolderId = activeTargetFolderId
                        destinationMode = .existingFolder
                    }
                }
                if !statusText.hasPrefix("⚠️") {
                    statusText = "✅ Hoàn tất! Đã tải và lưu \(successCount)/\(totalToFetch) chương (.txt) lên Google Drive."
                }
                viewModel.showToast("Đã tải xong \(successCount) chương lên Drive!")
            }

            isWorking = false
        }
    }
}
