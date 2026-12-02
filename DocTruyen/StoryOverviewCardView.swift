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
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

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
                        Text("Chưa có giới thiệu (nhập link giới thiệu ở mục Tải truyện).")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    }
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
