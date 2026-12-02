import SwiftUI
import UIKit

struct StoryOverviewCardView: View {
    @ObservedObject var viewModel: AppViewModel
    let palette: ThemePalette

    @State private var isSynopsisExpanded: Bool = false

    private var currentMetadata: StoryMetadata? {
        let _ = viewModel.storyMetadataRevision
        return StoryMetadataStore.shared.metadata(forFolderId: viewModel.currentFolder.id)
    }

    var body: some View {
        let _ = viewModel.coverRevisionTrigger
        let _ = viewModel.translatedRevisionTrigger
        let meta = currentMetadata

        let displayTitle = (meta?.title.isEmpty == false) ? meta!.title : viewModel.currentFolder.name
        let liveTotal = viewModel.chapters.count
        let localTranslated = LocalChapterStorage.shared.translatedCount(in: viewModel.chapters)
        let savedTranslated = meta?.translatedChaptersCount ?? 0
        let savedTotal = meta?.totalChaptersCount ?? 0

        let effectiveTotal = liveTotal > 0 ? liveTotal : savedTotal
        let effectiveTranslated: Int = {
            if meta?.isTranslationCompleted == true && effectiveTotal > 0 {
                return effectiveTotal
            }
            let best = max(localTranslated, savedTranslated)
            return effectiveTotal > 0 ? min(best, effectiveTotal) : best
        }()

        let is100Percent = effectiveTotal > 0 && effectiveTranslated >= effectiveTotal
        let isCompleted = (meta?.isTranslationCompleted == true) || is100Percent

        let displayChapters: String = {
            if let c = meta?.chapterCountText, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return c
            }
            return "\(effectiveTotal) chương"
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                coverImageView
                    .frame(width: 74, height: 104)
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
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let meta {
                        if !meta.author.isEmpty {
                            metaRow(label: "Tác giả:", value: meta.author)
                        }
                        if !meta.genres.isEmpty {
                            metaRow(label: "Thể loại:", value: meta.genres)
                        }
                        HStack(spacing: 6) {
                            metaRow(label: "Số chương:", value: displayChapters)
                            if !meta.status.isEmpty {
                                statusBadge(meta.status)
                            }
                        }
                    } else {
                        metaRow(label: "Số chương:", value: displayChapters)
                        Text("Chưa có giới thiệu (nhập link giới thiệu ở mục Tải truyện).")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Hàng trạng thái dịch + nút xác nhận Đã dịch xong (lưu thẳng vào 0000 - Giới thiệu.txt trên Drive)
            translationStatusRow(
                isCompleted: isCompleted,
                is100Percent: is100Percent,
                translated: effectiveTranslated,
                total: effectiveTotal
            )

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
    }

    private func translationStatusRow(
        isCompleted: Bool,
        is100Percent: Bool,
        translated: Int,
        total: Int
    ) -> some View {
        let progressText: String = {
            if total > 0 {
                let pct = Int((Double(translated) / Double(total) * 100.0).rounded())
                return "Đã dịch: \(translated)/\(total) (\(pct)%)"
            }
            return isCompleted ? "Đã dịch xong" : "Chưa dịch"
        }()

        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: isCompleted ? "checkmark.seal.fill" : "sparkles")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isCompleted ? Color.green : Color.orange)
                Text(progressText)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isCompleted ? Color.green : palette.primaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                let nextCompleted = is100Percent ? true : !isCompleted
                let targetTranslated = nextCompleted ? max(translated, total) : translated
                Task {
                    await viewModel.confirmStoryTranslationCompleted(
                        folderId: viewModel.currentFolder.id,
                        folderName: viewModel.currentFolder.name,
                        isCompleted: nextCompleted,
                        translatedCount: targetTranslated,
                        totalCount: total
                    )
                }
            } label: {
                HStack(spacing: 4) {
                    if viewModel.isSyncingStoryIntroStatus {
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(isCompleted ? Color.white : Color.green)
                    } else {
                        Image(systemName: isCompleted ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 11, weight: .bold))
                    }
                    Text(isCompleted ? "Đã dịch xong" : "Xác nhận dịch xong")
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isCompleted ? Color.green : Color.green.opacity(0.15))
                .foregroundStyle(isCompleted ? Color.white : Color.green)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isSyncingStoryIntroStatus)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.background.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 11))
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
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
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
