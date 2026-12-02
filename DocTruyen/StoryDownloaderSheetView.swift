import SwiftUI
import PhotosUI
import UIKit

private enum DriveDestinationMode: String, CaseIterable, Identifiable {
    case existingFolder = "existing"
    case newFolder = "new"
    case customFolderId = "custom"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .existingFolder: return "Có sẵn"
        case .newFolder: return "Tạo mới"
        case .customFolderId: return "ID khác"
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

    // Chọn khoảng Từ chương X -> Đến chương Y (KHÔNG giới hạn 200 chương)
    @State private var fromChapterText: String = "1"
    @State private var toChapterText: String = "1"
    @State private var useNumberPrefix: Bool = true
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
    @State private var showPreviewEditor: Bool = false

    @State private var logs: [DownloaderLogItem] = []
    @State private var needsScriptUpgradeBanner: Bool = false
    @State private var learnedRuleRevision: Int = 0
    @State private var historyRevision: Int = 0
    @State private var selectedHistoryFolderId: String = ""

    // Ảnh bìa thư mục
    @State private var selectedCoverPhotoItem: PhotosPickerItem?
    @State private var isUploadingCover: Bool = false
    @State private var introUrlInput: String = ""
    @State private var isFetchingIntro: Bool = false

    private let quickAddSteps: [Int] = [1, 10, 50, 100, 500]

    private var currentInputHost: String? {
        SiteNextButtonMemory.normalizedHost(from: urlInput)
    }

    private var rememberedRuleForCurrentSite: SiteNextButtonRule? {
        let _ = learnedRuleRevision
        guard let host = currentInputHost else { return nil }
        return SiteNextButtonMemory.shared.rule(forHost: host)
    }

    private var downloadHistoryEntries: [DownloadHistoryEntry] {
        let _ = historyRevision
        return DownloadHistoryStore.shared.allEntries()
    }

    private var parsedFromChapter: Int {
        max(1, Int(fromChapterText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1)
    }

    private var parsedToChapter: Int {
        max(parsedFromChapter, Int(toChapterText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? parsedFromChapter)
    }

    private var calculatedTotalChapters: Int {
        max(1, parsedToChapter - parsedFromChapter + 1)
    }

    private var selectedFolderDisplayName: String {
        if let f = viewModel.rootStoryFolders.first(where: { $0.id == selectedFolderId }) {
            return f.name
        }
        return viewModel.rootStoryFolders.isEmpty ? "Đang tải..." : "Chọn thư mục truyện"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !downloadHistoryEntries.isEmpty {
                        historyComboboxCard
                    }

                    urlAndAISectionCard
                    driveDestinationCard
                    introLinkCard
                    chapterRangeCard
                    actionAndStatusCard

                    if previewResult != nil {
                        previewCard
                    }

                    if !logs.isEmpty {
                        logsCard
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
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
            .onChange(of: selectedCoverPhotoItem) { newItem in
                guard let newItem else { return }
                Task { await handleCoverPhotoSelected(newItem) }
            }
            .onDisappear {
                activeTask?.cancel()
            }
        }
    }

    // MARK: - Card 0: Combobox Lịch sử chương cuối cùng của truyện đã tải
    private var historyComboboxCard: some View {
        let selectedEntry = downloadHistoryEntries.first(where: { $0.folderId == selectedHistoryFolderId })
            ?? downloadHistoryEntries.first

        return HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.orange)

            Menu {
                ForEach(downloadHistoryEntries) { entry in
                    Button {
                        applyHistoryEntry(entry)
                    } label: {
                        Text("\(entry.folderName) • Ch. \(entry.lastChapterNumber)")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    DownloadHistoryStore.shared.clearAll()
                    selectedHistoryFolderId = ""
                    historyRevision += 1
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
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 1: Link chương & AI Nút Chương sau
    private var urlAndAISectionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Link chương bắt đầu", systemImage: "link")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    compactIconPill(icon: "doc.on.clipboard", label: "Dán", tint: .accentColor) {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            urlInput = clip
                            autoDetectStartNumberFromInput()
                        } else {
                            viewModel.showToast("Bộ nhớ tạm đang trống")
                        }
                    }

                    if !urlInput.isEmpty {
                        compactIconPill(icon: "xmark", label: nil, tint: .red) {
                            urlInput = ""
                        }
                    }

                    compactIconPill(icon: "safari", label: showEmbeddedBrowser ? "Ẩn" : "Web", tint: .blue) {
                        showEmbeddedBrowser.toggle()
                        if showEmbeddedBrowser && !urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { try? await scraper.loadURLOnly(urlInput) }
                        }
                    }
                }
            }

            TextField("Dán link chương truyện (https://...)", text: $urlInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .onChange(of: urlInput) { _ in
                    autoDetectStartNumberFromInput()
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
                    startManualAIScanForNextButton()
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                }
                .disabled(isWorking)

                Button(role: .destructive) {
                    SiteNextButtonMemory.shared.deleteRule(forHost: host)
                    learnedRuleRevision += 1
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
                .disabled(isWorking)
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
                    startManualAIScanForNextButton()
                } label: {
                    Text("AI quét")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                .disabled(isWorking)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(.tertiarySystemBackground))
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
                    Label("Tải lại", systemImage: "arrow.clockwise")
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
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
        }
    }

    // MARK: - Card 2: Thư mục lưu trên Google Drive & Ảnh bìa
    private var driveDestinationCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Thư mục lưu Drive", systemImage: "folder.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Nơi lưu", selection: $destinationMode) {
                    ForEach(DriveDestinationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)
            }

            if destinationMode == .existingFolder {
                Menu {
                    ForEach(viewModel.rootStoryFolders) { folder in
                        Button {
                            selectedFolderId = folder.id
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
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            } else if destinationMode == .newFolder {
                TextField("Nhập tên thư mục bộ truyện mới...", text: $newFolderName)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                TextField("Dán link drive.google.com/drive/folders/... hoặc ID", text: $customFolderInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedCoverPhotoItem, matching: .images) {
                    HStack(spacing: 5) {
                        if isUploadingCover {
                            ProgressView()
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 12, weight: .bold))
                        }
                        Text(isUploadingCover ? "Đang tải bìa..." : "Ảnh bìa thư mục")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.13))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .disabled(isUploadingCover || destinationMode == .newFolder)

                if viewModel.screenMode == .chapters || viewModel.screenMode == .reader {
                    Button {
                        selectCurrentlyOpenStoryFolder()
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

            if needsScriptUpgradeBanner {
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

    // MARK: - Card 2.5: Link giới thiệu truyện -> Lưu 0000 - Giới thiệu.txt lên Drive
    private var introLinkCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Link giới thiệu truyện (tùy chọn)", systemImage: "text.book.closed.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    compactIconPill(icon: "doc.on.clipboard", label: "Dán", tint: .accentColor) {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            introUrlInput = clip
                        }
                    }
                    if !introUrlInput.isEmpty {
                        compactIconPill(icon: "xmark", label: nil, tint: .red) {
                            introUrlInput = ""
                        }
                    }
                }
            }

            TextField("Dán link trang giới thiệu để AI quét & dịch -> 0000 - Giới thiệu.txt", text: $introUrlInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            if !introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    startStandaloneIntroDownload()
                } label: {
                    HStack(spacing: 6) {
                        if isFetchingIntro {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .bold))
                        }
                        Text(isFetchingIntro ? "Đang quét, dịch & lưu 0000 - Giới thiệu.txt..." : "Quét, Dịch & Lưu 0000 - Giới thiệu.txt")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.blue)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .disabled(isWorking || isFetchingIntro)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Card 3: Khoảng chương (Từ -> Đến, KHÔNG giới hạn 200)
    private var chapterRangeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Khoảng chương tải", systemImage: "list.number")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Tổng: \(calculatedTotalChapters) chương")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Từ chương")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("1", text: $fromChapterText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .onChange(of: fromChapterText) { _ in
                            if let fromVal = Int(fromChapterText),
                               let toVal = Int(toChapterText),
                               toVal < fromVal {
                                toChapterText = "\(fromVal)"
                            }
                        }
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 16)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Đến chương")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("1", text: $toChapterText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickAddSteps, id: \.self) { step in
                        Button {
                            let start = parsedFromChapter
                            let targetEnd = (step == 1) ? start : (start + step - 1)
                            fromChapterText = "\(start)"
                            toChapterText = "\(targetEnd)"
                        } label: {
                            Text(step == 1 ? "1 chương" : "+\(step)")
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(calculatedTotalChapters == step ? Color.orange : Color(.tertiarySystemBackground))
                                .foregroundStyle(calculatedTotalChapters == step ? Color.white : Color.primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Toggle("Đánh số 0001", isOn: $useNumberPrefix)
                    .font(.caption.weight(.semibold))
                    .toggleStyle(.switch)
                Toggle("Ghi đè trùng", isOn: $overwriteIfExists)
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
        VStack(alignment: .leading, spacing: 9) {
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
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Button {
                    startDownloadAndUploadPipeline()
                } label: {
                    Label(
                        calculatedTotalChapters == 1
                            ? "Đọc chương \(parsedFromChapter) & Lưu .txt lên Drive"
                            : "Tải \(calculatedTotalChapters) chương (\(parsedFromChapter) → \(parsedToChapter)) lên Drive",
                        systemImage: "icloud.and.arrow.up.fill"
                    )
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if calculatedTotalChapters == 1 {
                    Button {
                        startPreviewOnly()
                    } label: {
                        Label("Đọc thử & Xem trước nội dung", systemImage: "doc.text.magnifyingglass")
                            .font(.caption.weight(.bold))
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
                TextField("Tên file .txt", text: $editableFileName)
                    .font(.caption.weight(.bold))
                    .padding(8)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                TextEditor(text: $editableContent)
                    .frame(minHeight: 150, maxHeight: 230)
                    .font(.system(size: 13))
                    .padding(6)
                    .background(Color(.tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 8) {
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
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                    .foregroundStyle(.blue)
                Text("Xem trước: \(editableFileName)")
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
            Text("Kết quả tải gần nhất (\(logs.count))")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            ForEach(logs.prefix(15)) { entry in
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

    // MARK: - Logic Helpers
    private func prepareInitialSelection() async {
        await viewModel.ensureRootStoryFoldersLoaded()

        if let latest = DownloadHistoryStore.shared.allEntries().first, urlInput.isEmpty {
            applyHistoryEntry(latest, showToastNotice: false)
            return
        }

        if viewModel.screenMode == .chapters || viewModel.screenMode == .reader {
            let currentId = viewModel.currentFolder.id
            if viewModel.rootStoryFolders.contains(where: { $0.id == currentId }) {
                destinationMode = .existingFolder
                selectedFolderId = currentId
                let nextNum = max(1, viewModel.chapters.count + 1)
                fromChapterText = "\(nextNum)"
                toChapterText = "\(nextNum)"
                return
            }
        }

        if selectedFolderId.isEmpty, let first = viewModel.rootStoryFolders.first {
            selectedFolderId = first.id
        }
    }

    private func applyHistoryEntry(_ entry: DownloadHistoryEntry, showToastNotice: Bool = true) {
        selectedHistoryFolderId = entry.folderId
        urlInput = entry.lastChapterUrl
        destinationMode = .existingFolder
        selectedFolderId = entry.folderId
        let ch = max(1, entry.lastChapterNumber)
        fromChapterText = "\(ch)"
        toChapterText = "\(ch)"
        if showToastNotice {
            viewModel.showToast("Đã điền chương cuối (\(entry.folderName) • Ch. \(ch))")
        }
    }

    private func selectCurrentlyOpenStoryFolder() {
        let currentId = viewModel.currentFolder.id
        if viewModel.rootStoryFolders.contains(where: { $0.id == currentId }) {
            destinationMode = .existingFolder
            selectedFolderId = currentId
            viewModel.showToast("Đã chọn thư mục: \(viewModel.currentFolder.name)")
        } else {
            destinationMode = .customFolderId
            customFolderInput = currentId
        }
    }

    private func autoDetectStartNumberFromInput() {
        if let num = ChapterFilenameBuilder.extractChapterNumber(from: "", url: urlInput) {
            fromChapterText = "\(num)"
            if let currentTo = Int(toChapterText), currentTo < num {
                toChapterText = "\(num)"
            }
        }
    }

    private func resolveTargetDestination() -> (targetFolderId: String, newFolderName: String?, displayFolderName: String)? {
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

        case .customFolderId:
            let extracted = DriveInputParser.extractFolderId(from: customFolderInput)
            guard !extracted.isEmpty else {
                statusText = "⚠️ Link hoặc Folder ID Google Drive không hợp lệ."
                return nil
            }
            return (extracted, nil, "Thư mục Drive")
        }
    }

    private func handleCoverPhotoSelected(_ item: PhotosPickerItem) async {
        guard let dest = resolveTargetDestination(), !dest.targetFolderId.isEmpty else {
            statusText = "⚠️ Vui lòng chọn thư mục có sẵn trước khi tải ảnh bìa."
            selectedCoverPhotoItem = nil
            return
        }

        isUploadingCover = true
        defer {
            isUploadingCover = false
            selectedCoverPhotoItem = nil
        }

        guard let rawData = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: rawData),
              let jpegData = uiImage.jpegData(compressionQuality: 0.85) else {
            statusText = "⚠️ Không đọc được ảnh đã chọn."
            return
        }

        // Lưu cache cục bộ ngay để hiện liền
        _ = LocalChapterStorage.shared.saveCachedCoverImageData(jpegData, for: dest.targetFolderId)
        viewModel.coverRevisionTrigger += 1

        let res = await DriveService.shared.uploadImageDataToDrive(
            folderId: dest.targetFolderId,
            fileName: "cover.jpg",
            imageData: jpegData,
            mimeType: "image/jpeg",
            appsScriptWebAppUrl: viewModel.driveAppsScriptUrl,
            accessToken: viewModel.driveAccessToken
        )

        if res.success {
            statusText = "✅ Đã tải ảnh bìa lên thư mục Drive!"
            viewModel.showToast("Đã cập nhật ảnh bìa thư mục!")
        } else {
            if res.needsAppsScriptUpgrade {
                needsScriptUpgradeBanner = true
            }
            statusText = "⚠️ Đã lưu ảnh bìa trên máy, chưa đẩy lên Drive: \(res.message)"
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
        showPreviewEditor = true
    }

    private func startManualAIScanForNextButton() {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "🤖 Đang mở trang web để AI quét tìm nút Chương sau..."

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
                statusText = "✅ Đã nhớ nút Chương sau cho \(learned.rule.host): \(learned.rule.cssSelector)"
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
        }
    }

    private func startExtractFromCurrentBrowserPage() {
        activeTask?.cancel()
        isWorking = true
        progressCompleted = 0
        progressTotal = 1
        statusText = "Đang trích xuất nội dung từ trang web đang mở..."

        let manualStartNum = parsedFromChapter

        activeTask = Task {
            do {
                let result = try await scraper.extractFromCurrentLoadedPage()
                applyPreview(result: result, chapterNumberOverride: manualStartNum)
                statusText = "✅ Đã trích xuất xong (\(result.wordCount) từ)."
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
        statusText = "Đang tải \(fileName) lên Google Drive..."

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

                let resolvedFolderId = res.folderId ?? dest.targetFolderId
                let resolvedFolderName = res.folderName ?? dest.displayFolderName
                if !resolvedFolderId.isEmpty {
                    let historyEntry = DownloadHistoryEntry(
                        folderId: resolvedFolderId,
                        folderName: resolvedFolderName,
                        lastChapterUrl: previewResult?.url ?? urlInput,
                        lastChapterNumber: parsedFromChapter,
                        lastChapterTitle: previewResult?.title ?? finalName,
                        updatedAt: Date().timeIntervalSince1970
                    )
                    DownloadHistoryStore.shared.save(historyEntry)
                    selectedHistoryFolderId = resolvedFolderId
                    historyRevision += 1

                    await viewModel.handleDownloadedChapterUploaded(
                        folderId: resolvedFolderId,
                        createdNewFolder: dest.newFolderName != nil
                    )
                    if dest.newFolderName != nil {
                        selectedFolderId = resolvedFolderId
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

    private func startStandaloneIntroDownload() {
        let trimmedIntro = introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIntro.isEmpty else { return }
        guard let dest = resolveTargetDestination() else { return }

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
                apiKey: cleanKey
            )
            if let okFolderId, !okFolderId.isEmpty {
                await viewModel.handleDownloadedChapterUploaded(
                    folderId: okFolderId,
                    createdNewFolder: dest.newFolderName != nil
                )
                if dest.newFolderName != nil {
                    selectedFolderId = okFolderId
                    destinationMode = .existingFolder
                }
            }
            isFetchingIntro = false
        }
    }

    private func fetchTranslateAndUploadIntro(
        introUrl: String,
        targetFolderId: String,
        newFolderName: String?,
        displayFolderName: String,
        apiKey: String
    ) async -> String? {
        do {
            let rawText = try await scraper.loadAndExtractStoryIntroRawText(urlString: introUrl)
            statusText = "🤖 AI Gemini đang dịch thông tin giới thiệu truyện..."
            let extracted = try await GeminiService.shared.extractAndTranslateStoryMetadata(
                pageUrl: introUrl,
                rawPageText: rawText,
                apiKey: apiKey,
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

            statusText = "☁️ Đang lưu 0000 - Giới thiệu.txt lên Google Drive..."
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
                statusText = "✅ Đã lưu 0000 - Giới thiệu.txt lên Google Drive!"
                viewModel.showToast("Đã lưu 0000 - Giới thiệu.txt!")
                return finalFolderId
            } else {
                if uploadRes.needsAppsScriptUpgrade {
                    needsScriptUpgradeBanner = true
                }
                logs.insert(DownloaderLogItem(fileName: StoryMetadata.introFileName, message: uploadRes.message, isSuccess: false), at: 0)
                statusText = "⚠️ Không lưu được 0000 - Giới thiệu.txt: \(uploadRes.message)"
                return nil
            }
        } catch {
            logs.insert(DownloaderLogItem(fileName: StoryMetadata.introFileName, message: error.localizedDescription, isSuccess: false), at: 0)
            statusText = "⚠️ Lỗi quét giới thiệu: \(error.localizedDescription)"
            return nil
        }
    }

    private func startDownloadAndUploadPipeline() {
        let trimmedUrl = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }
        guard let dest = resolveTargetDestination() else { return }

        // Không giới hạn số chương tải! Tính chính xác từ Từ chương -> Đến chương
        let startNum = parsedFromChapter
        let endNum = parsedToChapter
        let totalToFetch = max(1, endNum - startNum + 1)
        let createdNewFolderFlag = (dest.newFolderName != nil)

        activeTask?.cancel()
        isWorking = true
        needsScriptUpgradeBanner = false
        progressCompleted = 0
        progressTotal = totalToFetch
        statusText = "Đang đọc chương \(startNum) (1/\(totalToFetch))..."

        activeTask = Task {
            var activeTargetFolderId = dest.targetFolderId
            var activeNewFolderName = dest.newFolderName
            var activeFolderDisplayName = dest.displayFolderName
            var currentResult: ScrapedChapterResult?
            var successCount = 0

            let pendingIntroUrl = introUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanGeminiKey = viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pendingIntroUrl.isEmpty && !cleanGeminiKey.isEmpty {
                if let resolvedIntroFolder = await fetchTranslateAndUploadIntro(
                    introUrl: pendingIntroUrl,
                    targetFolderId: activeTargetFolderId,
                    newFolderName: activeNewFolderName,
                    displayFolderName: activeFolderDisplayName,
                    apiKey: cleanGeminiKey
                ), !resolvedIntroFolder.isEmpty {
                    activeTargetFolderId = resolvedIntroFolder
                    activeNewFolderName = nil
                }
            }

            for offset in 0..<totalToFetch {
                if Task.isCancelled { break }
                let chapterNumberForThisStep = startNum + offset
                statusText = "Đang đọc chương \(chapterNumberForThisStep) (\(offset + 1)/\(totalToFetch))..."

                do {
                    let scraped: ScrapedChapterResult
                    if offset == 0 {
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
                            onStatusUpdate: { note in
                                statusText = note
                                learnedRuleRevision += 1
                            }
                        )
                    } else {
                        break
                    }

                    currentResult = scraped
                    let fileName = ChapterFilenameBuilder.buildFileName(
                        rawTitle: scraped.title,
                        chapterNumber: chapterNumberForThisStep,
                        useNumberPrefix: useNumberPrefix
                    )
                    let fullTxt = ChapterFilenameBuilder.buildFinalTxtContent(
                        title: scraped.title,
                        body: scraped.content
                    )

                    if totalToFetch == 1 || offset == totalToFetch - 1 {
                        previewResult = scraped
                        editableFileName = fileName
                        editableContent = fullTxt
                        exportedTempFileURL = writeTempTxtFile(fileName: fileName, content: fullTxt)
                    }

                    statusText = "Đang lưu \(fileName) lên Drive (\(offset + 1)/\(totalToFetch))..."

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
                        progressCompleted = offset + 1
                        let savedName = uploadRes.fileName ?? fileName
                        logs.insert(DownloaderLogItem(fileName: savedName, message: uploadRes.message, isSuccess: true), at: 0)

                        if let resolvedFolderId = uploadRes.folderId, !resolvedFolderId.isEmpty {
                            activeTargetFolderId = resolvedFolderId
                            activeNewFolderName = nil
                        }
                        if let resolvedFolderName = uploadRes.folderName, !resolvedFolderName.isEmpty {
                            activeFolderDisplayName = resolvedFolderName
                        }

                        // Tự động cập nhật lịch sử chương cuối cùng ngay sau mỗi chương tải xong
                        if !activeTargetFolderId.isEmpty {
                            let historyEntry = DownloadHistoryEntry(
                                folderId: activeTargetFolderId,
                                folderName: activeFolderDisplayName,
                                lastChapterUrl: scraped.url,
                                lastChapterNumber: chapterNumberForThisStep,
                                lastChapterTitle: scraped.title,
                                updatedAt: Date().timeIntervalSince1970
                            )
                            DownloadHistoryStore.shared.save(historyEntry)
                            selectedHistoryFolderId = activeTargetFolderId
                            urlInput = scraped.url
                            fromChapterText = "\(chapterNumberForThisStep)"
                            historyRevision += 1
                        }
                    } else {
                        if uploadRes.needsAppsScriptUpgrade {
                            needsScriptUpgradeBanner = true
                        }
                        logs.insert(DownloaderLogItem(fileName: fileName, message: uploadRes.message, isSuccess: false), at: 0)
                        statusText = "⚠️ Dừng ở chương \(chapterNumberForThisStep): \(uploadRes.message)"
                        break
                    }

                    if offset < totalToFetch - 1 {
                        try? await Task.sleep(nanoseconds: 550_000_000)
                    }
                } catch is CancellationError {
                    statusText = "Đã dừng tải (đã lưu \(successCount)/\(totalToFetch) chương)."
                    break
                } catch {
                    statusText = "⚠️ Chương \(chapterNumberForThisStep): \(error.localizedDescription)"
                    logs.insert(DownloaderLogItem(fileName: "Chương \(chapterNumberForThisStep)", message: error.localizedDescription, isSuccess: false), at: 0)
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
