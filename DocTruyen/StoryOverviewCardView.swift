import SwiftUI
import UIKit

struct StoryOverviewCardView: View {
    @ObservedObject var viewModel: AppViewModel
    let palette: ThemePalette

    @State private var isSynopsisExpanded: Bool = false
    @State private var showIntroLinkSheet: Bool = false

    private var currentMetadata: StoryMetadata? {
        let _ = viewModel.storyMetadataRevision
        return StoryMetadataStore.shared.metadata(forFolderId: viewModel.currentFolder.id)
    }

    var body: some View {
        let _ = viewModel.coverRevisionTrigger
        let meta = currentMetadata
        let displayTitle = (meta?.title.isEmpty == false) ? meta!.title : viewModel.currentFolder.name
        let displayChapters: String = {
            if let c = meta?.chapterCountText, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return c
            }
            return "\(viewModel.chapters.count) chương"
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                coverImageView
                    .frame(width: 74, height: 102)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(palette.border, lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    Text(displayTitle)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)

                    if let meta {
                        if !meta.author.isEmpty {
                            metaRow(label: "Tác giả:", value: meta.author)
                        }
                        if !meta.genres.isEmpty {
                            metaRow(label: "Thể loại:", value: meta.genres)
                        }
                        HStack(spacing: 8) {
                            metaRow(label: "Số chương:", value: displayChapters)
                            if !meta.status.isEmpty {
                                statusBadge(meta.status)
                            }
                        }
                    } else {
                        metaRow(label: "Số chương:", value: displayChapters)
                        Text("Chưa có thông tin giới thiệu truyện.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }

                    Button {
                        showIntroLinkSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: meta == nil ? "link.badge.plus" : "sparkles")
                                .font(.system(size: 10, weight: .bold))
                            Text(meta == nil ? "Nhập link giới thiệu (AI quét & dịch)" : "Cập nhật giới thiệu")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(palette.accent.opacity(0.14))
                        .foregroundStyle(palette.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let synopsis = meta?.synopsis, !synopsis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                    .overlay(palette.border.opacity(0.7))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Giới thiệu")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.secondaryText)

                    Text(synopsis)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.primaryText)
                        .lineSpacing(3)
                        .lineLimit(isSynopsisExpanded ? nil : 4)
                        .multilineTextAlignment(.leading)

                    if synopsis.count > 160 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isSynopsisExpanded.toggle()
                            }
                        } label: {
                            Text(isSynopsisExpanded ? "Thu gọn" : "Xem thêm")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(12)
        .background(palette.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(palette.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .sheet(isPresented: $showIntroLinkSheet) {
            StoryIntroImportSheetView(
                viewModel: viewModel,
                folderId: viewModel.currentFolder.id,
                folderName: viewModel.currentFolder.name
            )
        }
    }

    @ViewBuilder
    private var coverImageView: some View {
        if let localImage = LocalChapterStorage.shared.loadCachedCoverImage(for: viewModel.currentFolder.id) {
            Image(uiImage: localImage)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [palette.accent.opacity(0.22), palette.border],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(palette.accent)
            }
        }
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(2)
        }
    }

    private func statusBadge(_ status: String) -> some View {
        let lower = status.lowercased()
        let isCompleted = lower.contains("full") || lower.contains("hoàn") || lower.contains("xong")
        let tint: Color = isCompleted ? .green : .orange

        return Text(status)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16))
            .foregroundStyle(tint)
            .clipShape(Capsule())
            .lineLimit(1)
    }
}

private struct StoryIntroImportSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    let folderId: String
    let folderName: String

    @Environment(\.dismiss) private var dismiss
    @StateObject private var scraper = WebChapterScraperService()

    @State private var introUrl: String = ""
    @State private var titleText: String = ""
    @State private var authorText: String = ""
    @State private var genresText: String = ""
    @State private var chapterCountText: String = ""
    @State private var statusTextField: String = ""
    @State private var synopsisText: String = ""

    @State private var isWorking: Bool = false
    @State private var statusNote: String = ""
    @State private var showWebPreview: Bool = false
    @State private var activeTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Card 1: Nhập link trang giới thiệu
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Link trang giới thiệu truyện")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)

                        TextField("Dán link giới thiệu (metruyenchu, qidian, 69shuba...)", text: $introUrl)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline)
                            .padding(10)
                            .background(Color(.tertiarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                        HStack(spacing: 8) {
                            Button {
                                if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !clip.isEmpty {
                                    introUrl = clip
                                }
                            } label: {
                                Label("Dán link", systemImage: "doc.on.clipboard")
                                    .font(.caption.weight(.bold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if !introUrl.isEmpty {
                                Button(role: .destructive) {
                                    introUrl = ""
                                } label: {
                                    Label("Xóa", systemImage: "xmark.circle")
                                        .font(.caption.weight(.bold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            Spacer()

                            Button {
                                showWebPreview.toggle()
                                if showWebPreview && !introUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Task { try? await scraper.loadURLOnly(introUrl) }
                                }
                            } label: {
                                Label(showWebPreview ? "Ẩn web" : "Mở web", systemImage: "safari")
                                    .font(.caption.weight(.bold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if showWebPreview {
                            ScraperWebViewContainer(webView: scraper.webView)
                                .frame(height: 240)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        Button {
                            startScanAndTranslateIntro()
                        } label: {
                            HStack(spacing: 6) {
                                if isWorking {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.85)
                                } else {
                                    Image(systemName: "sparkles")
                                }
                                Text(isWorking ? "Đang quét & dịch giới thiệu..." : "Quét & Dịch tự động bằng AI")
                                    .font(.subheadline.weight(.bold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.orange)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .disabled(isWorking || introUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if !statusNote.isEmpty {
                            Text(statusNote)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(statusNote.hasPrefix("⚠️") ? .red : .green)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                    // Card 2: Thông tin chi tiết (có thể chỉnh sửa thủ công)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Thông tin hiển thị trên Tổng quan truyện")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)

                        compactField(label: "Tên truyện", text: $titleText, placeholder: folderName)
                        compactField(label: "Tác giả", text: $authorText, placeholder: "Ví dụ: Lão Tượng Trừu Yên")
                        compactField(label: "Thể loại", text: $genresText, placeholder: "Ví dụ: Tiên Hiệp, Huyền Huyễn")

                        HStack(spacing: 10) {
                            compactField(label: "Số chương", text: $chapterCountText, placeholder: "Ví dụ: 1030")
                            compactField(label: "Trạng thái", text: $statusTextField, placeholder: "Full / Đang ra")
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Giới thiệu")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            TextEditor(text: $synopsisText)
                                .frame(minHeight: 130)
                                .font(.subheadline)
                                .padding(6)
                                .background(Color(.tertiarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        Button {
                            saveMetadataAndClose()
                        } label: {
                            Label("Lưu thông tin giới thiệu", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.accentColor)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .padding(14)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Giới thiệu truyện")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        activeTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Ẩn bàn phím") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                loadExistingMetadata()
            }
            .onDisappear {
                activeTask?.cancel()
            }
        }
    }

    private func compactField(label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .font(.subheadline)
                .padding(9)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    private func loadExistingMetadata() {
        if let existing = StoryMetadataStore.shared.metadata(forFolderId: folderId) {
            introUrl = existing.sourceUrl
            titleText = existing.title
            authorText = existing.author
            genresText = existing.genres
            chapterCountText = existing.chapterCountText
            statusTextField = existing.status
            synopsisText = existing.synopsis
        } else {
            titleText = folderName
        }
    }

    private func startScanAndTranslateIntro() {
        let trimmedUrl = introUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }

        let cleanKey = viewModel.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            statusNote = "⚠️ Chưa nhập Gemini API Key trong Cài đặt nên chưa thể quét & dịch tự động."
            return
        }

        activeTask?.cancel()
        isWorking = true
        statusNote = "Đang tải trang giới thiệu..."

        activeTask = Task {
            do {
                let rawPageText = try await scraper.loadAndExtractStoryIntroRawText(urlString: trimmedUrl)
                statusNote = "AI Gemini đang phân tích & dịch thông tin truyện..."

                let extracted = try await GeminiService.shared.extractAndTranslateStoryMetadata(
                    pageUrl: trimmedUrl,
                    rawPageText: rawPageText,
                    apiKey: cleanKey,
                    preferredModel: viewModel.selectedGeminiModel
                )

                if !extracted.title.isEmpty { titleText = extracted.title }
                authorText = extracted.author
                genresText = extracted.genres
                chapterCountText = extracted.chapterCount
                statusTextField = extracted.status
                synopsisText = extracted.synopsis

                let saved = StoryMetadata(
                    folderId: folderId,
                    sourceUrl: trimmedUrl,
                    title: titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? folderName : titleText,
                    author: authorText,
                    genres: genresText,
                    chapterCountText: chapterCountText,
                    status: statusTextField,
                    synopsis: synopsisText,
                    updatedAt: Date().timeIntervalSince1970
                )
                StoryMetadataStore.shared.save(saved)
                viewModel.storyMetadataRevision += 1
                statusNote = "✅ Đã quét, dịch và lưu giới thiệu truyện!"
                viewModel.showToast("Đã cập nhật giới thiệu truyện!")
            } catch is CancellationError {
                statusNote = "Đã hủy."
            } catch {
                statusNote = "⚠️ \(error.localizedDescription)"
            }
            isWorking = false
        }
    }

    private func saveMetadataAndClose() {
        let saved = StoryMetadata(
            folderId: folderId,
            sourceUrl: introUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            title: titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? folderName : titleText.trimmingCharacters(in: .whitespacesAndNewlines),
            author: authorText.trimmingCharacters(in: .whitespacesAndNewlines),
            genres: genresText.trimmingCharacters(in: .whitespacesAndNewlines),
            chapterCountText: chapterCountText.trimmingCharacters(in: .whitespacesAndNewlines),
            status: statusTextField.trimmingCharacters(in: .whitespacesAndNewlines),
            synopsis: synopsisText.trimmingCharacters(in: .whitespacesAndNewlines),
            updatedAt: Date().timeIntervalSince1970
        )
        StoryMetadataStore.shared.save(saved)
        viewModel.storyMetadataRevision += 1
        viewModel.showToast("Đã lưu thông tin giới thiệu truyện!")
        dismiss()
    }
}
