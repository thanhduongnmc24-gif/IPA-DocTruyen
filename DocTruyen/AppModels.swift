import Foundation

struct DriveItem: Identifiable, Codable, Equatable, Hashable {
    let id: String
    var name: String
    let mimeType: String
    let modifiedTime: String?
    let thumbnailLink: String?
    var coverUrl: String?

    var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    var isTextFile: Bool {
        let lowerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerMime = mimeType.lowercased()
        if lowerName.hasSuffix(".txt") {
            return true
        }
        if lowerMime == "text/plain" && !lowerName.contains(".") {
            return true
        }
        return false
    }

    var isImageFile: Bool {
        !isFolder && !isTextFile
    }

    var isIntroMetadataFile: Bool {
        guard isTextFile else { return false }
        let folded = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
        return folded.hasPrefix("0000") && (folded.contains("gioi thieu") || folded.contains("gioithieu"))
    }

    var cleanChapterName: String {
        if let customTitle = LocalChapterStorage.shared.customTitle(for: id),
           !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(".txt") {
            return String(trimmed.dropLast(4))
        }
        return trimmed
    }
}

struct DriveListResponse: Codable {
    let nextPageToken: String?
    let files: [DriveItem]?
    let error: DriveAPIErrorDetail?
}

struct DriveAPIErrorDetail: Codable {
    let code: Int?
    let message: String?
}

struct FolderNode: Identifiable, Codable, Equatable, Hashable {
    let id: String
    let name: String
}

struct StoryReadingState: Codable, Equatable {
    var folderId: String
    var folderStack: [FolderNode]
    var chapterId: String
    var chapterName: String
    var paragraphIndex: Int
    /// Tỷ lệ vị trí đọc trong chương (0.0 -> 1.0)
    var scrollRatio: Double
    /// Tọa độ cuộn chính xác theo pixel/point (contentOffset.y) để khôi phục đúng dòng đang đọc
    var scrollOffsetY: Double
    var savedAt: TimeInterval

    init(
        folderId: String,
        folderStack: [FolderNode],
        chapterId: String,
        chapterName: String,
        paragraphIndex: Int = 0,
        scrollRatio: Double = 0.0,
        scrollOffsetY: Double = 0.0,
        savedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.folderId = folderId
        self.folderStack = folderStack
        self.chapterId = chapterId
        self.chapterName = chapterName
        self.paragraphIndex = paragraphIndex
        self.scrollRatio = scrollRatio
        self.scrollOffsetY = scrollOffsetY
        self.savedAt = savedAt
    }

    enum CodingKeys: String, CodingKey {
        case folderId
        case folderStack
        case chapterId
        case chapterName
        case paragraphIndex
        case scrollRatio
        case scrollOffsetY
        case savedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.folderId = try container.decode(String.self, forKey: .folderId)
        self.folderStack = try container.decode([FolderNode].self, forKey: .folderStack)
        self.chapterId = try container.decode(String.self, forKey: .chapterId)
        self.chapterName = try container.decode(String.self, forKey: .chapterName)
        self.paragraphIndex = try container.decodeIfPresent(Int.self, forKey: .paragraphIndex) ?? 0
        self.scrollRatio = try container.decodeIfPresent(Double.self, forKey: .scrollRatio) ?? 0.0
        self.scrollOffsetY = try container.decodeIfPresent(Double.self, forKey: .scrollOffsetY) ?? 0.0
        self.savedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .savedAt) ?? Date().timeIntervalSince1970
    }
}

struct PersistedReadingData: Codable {
    var states: [String: StoryReadingState]
    var lastReadingFolderId: String?
}

enum GeminiModelChoice: String, CaseIterable, Identifiable, Codable {
    case flash35Lite = "3.5-flash-lite"
    case flash31Lite = "3.1-flash-lite"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .flash35Lite:
            return "Gemini 2.5 / 3.5 Flash Lite (Ưu tiên)"
        case .flash31Lite:
            return "Gemini 3.1 Flash Lite (Dự phòng Quota)"
        }
    }

    var shortBadge: String {
        switch self {
        case .flash35Lite:
            return "Flash Lite (Chính)"
        case .flash31Lite:
            return "3.1 Flash Lite"
        }
    }

    var candidateEndpointModels: [String] {
        switch self {
        case .flash35Lite:
            return [
                "gemini-2.5-flash-lite",
                "gemini-2.5-flash",
                "gemini-2.0-flash"
            ]
        case .flash31Lite:
            return [
                "gemini-3.1-flash-lite-preview",
                "gemini-2.5-flash-lite",
                "gemini-2.0-flash-lite"
            ]
        }
    }
}

enum ReaderTheme: String, CaseIterable, Identifiable, Codable {
    case sepia = "sepia"
    case pearl = "pearl"
    case midnight = "midnight"
    case jade = "jade"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sepia: return "Giấy cổ"
        case .pearl: return "Trắng ngọc"
        case .midnight: return "Đêm tối"
        case .jade: return "Xanh dịu"
        }
    }
}

enum DefaultPrompts {
    static let standardNovelPolish = """
Bạn là một biên tập viên và dịch giả tiểu thuyết tiên hiệp, kiếm hiệp, huyền huyễn, cổ trang kỳ cựu.
Nhiệm vụ của bạn là biên tập và viết lại (cover/dịch mượt) đoạn truyện convert từ tiếng Trung sang tiếng Việt dưới đây sao cho:
1. Câu văn trôi chảy, tự nhiên, thuần Việt, giàu nhịp điệu văn học nhưng giữ nguyên 100% cốt truyện, tình tiết, tên riêng (nhân vật, địa danh, chiêu thức, cảnh giới, chức tước).
2. Sắp xếp lại trật tự từ ngữ bị ngược do ngữ pháp Hán-Việt convert (ví dụ: "đánh một trận từ đầu đến đuôi thua trận về sau" -> "sau trận đại bại thảm hại từ đầu đến cuối", "bọn hắn chỗ mắng người" -> "người mà bọn họ mắng chửi", "mũi như treo mật, mày như mũi kiếm" -> "sống mũi cao thẳng như treo mật, hàng mày sắc bén như kiếm").
3. Sửa các từ bị viết lách luật hoặc lỗi chính tả (ví dụ: "ch.ết" -> "chết", "tựu liền" -> "ngay cả").
4. Giữ dòng tiêu đề chương bắt đầu bằng "Chương [số]: [Tên chương đã dịch mượt]". Tuyệt đối KHÔNG cắt bớt tình tiết, KHÔNG thêm lời bình luận hay giải thích ở đầu hoặc cuối. Chỉ trả về đúng nội dung chương truyện đã biên tập hoàn chỉnh.
"""
}

enum ChapterTitleExtractor {
    static func extractUpdatedChapterTitle(
        rawFileName: String,
        storyTitle: String,
        chapterContent: String
    ) -> String? {
        let nonEmptyLines = chapterContent.components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if let r = s.range(of: #"^[#*>\-\s]+"#, options: .regularExpression) {
                    s.removeSubrange(r)
                }
                return s.replacingOccurrences(of: "**", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        let topLines = nonEmptyLines.prefix(10)

        for line in topLines {
            let folded = line.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            if folded.hasPrefix("chuong ") || folded.hasPrefix("chuong:") || folded.hasPrefix("chuong\t") {
                let safeTitle = line
                    .replacingOccurrences(of: "/", with: " - ")
                    .replacingOccurrences(of: "\\", with: " - ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !safeTitle.isEmpty {
                    return safeTitle
                }
            }
        }

        return nil
    }
}


// MARK: - Thông tin Tổng quan & Giới thiệu truyện (Không lưu/hiển thị số lượt đọc)
struct StoryMetadata: Codable, Equatable, Identifiable {
    var id: String { folderId }
    let folderId: String
    var sourceUrl: String
    var title: String
    var author: String
    var genres: String
    var chapterCountText: String
    var status: String
    var synopsis: String
    var updatedAt: TimeInterval

    static let introFileName = "0000 - Giới thiệu.txt"

    func formattedTxtContent() -> String {
        var lines: [String] = []
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Tên truyện: \(title.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Tác giả: \(author.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !genres.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Thể loại: \(genres.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !chapterCountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Số chương: \(chapterCountText.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Trạng thái: \(status.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let cleanSynopsis = synopsis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSynopsis.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines.append("Giới thiệu:")
            lines.append(cleanSynopsis)
        }
        return lines.joined(separator: "\n")
    }

    static func parse(fromTxtContent raw: String, folderId: String, fallbackTitle: String = "") -> StoryMetadata {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalized.components(separatedBy: "\n")

        var title = ""
        var author = ""
        var genres = ""
        var chapterCount = ""
        var status = ""
        var synopsisLines: [String] = []
        var inSynopsis = false

        for line in allLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if inSynopsis {
                synopsisLines.append(line)
                continue
            }
            let folded = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
            // Luôn bỏ qua dòng lượt xem / lượt đọc nếu có
            if folded.hasPrefix("luot xem") || folded.hasPrefix("luot doc") {
                continue
            }
            if folded.hasPrefix("ten truyen:") {
                title = valueAfterColon(trimmed)
            } else if folded.hasPrefix("tac gia:") {
                author = valueAfterColon(trimmed)
            } else if folded.hasPrefix("the loai:") {
                genres = valueAfterColon(trimmed)
            } else if folded.hasPrefix("so chuong:") {
                chapterCount = valueAfterColon(trimmed)
            } else if folded.hasPrefix("trang thai:") {
                status = valueAfterColon(trimmed)
            } else if folded.hasPrefix("gioi thieu:") {
                inSynopsis = true
                let inlinePart = valueAfterColon(trimmed)
                if !inlinePart.isEmpty {
                    synopsisLines.append(inlinePart)
                }
            } else if !trimmed.isEmpty {
                synopsisLines.append(line)
            }
        }

        let synopsis = synopsisLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return StoryMetadata(
            folderId: folderId,
            sourceUrl: "",
            title: title.isEmpty ? fallbackTitle : title,
            author: author,
            genres: genres,
            chapterCountText: chapterCount,
            status: status,
            synopsis: synopsis,
            updatedAt: Date().timeIntervalSince1970
        )
    }

    private static func valueAfterColon(_ line: String) -> String {
        guard let idx = line.firstIndex(of: ":") else { return "" }
        return String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class StoryMetadataStore {
    static let shared = StoryMetadataStore()
    private let storageKey = "DOC_TRUYEN_STORY_METADATA_V1"

    private init() {}

    private func loadAll() -> [String: StoryMetadata] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let dict = try? JSONDecoder().decode([String: StoryMetadata].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveAll(_ dict: [String: StoryMetadata]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func metadata(forFolderId folderId: String) -> StoryMetadata? {
        guard !folderId.isEmpty else { return nil }
        return loadAll()[folderId]
    }

    func save(_ meta: StoryMetadata) {
        guard !meta.folderId.isEmpty else { return }
        var dict = loadAll()
        dict[meta.folderId] = meta
        saveAll(dict)
    }

    func delete(forFolderId folderId: String) {
        var dict = loadAll()
        dict.removeValue(forKey: folderId)
        saveAll(dict)
    }
}

// MARK: - Lịch sử chương cuối cùng của từng bộ truyện đã tải
struct DownloadHistoryEntry: Codable, Equatable, Identifiable {
    var id: String { folderId }
    let folderId: String
    var folderName: String
    var lastChapterUrl: String
    var lastChapterNumber: Int
    var lastChapterTitle: String
    var updatedAt: TimeInterval
}

final class DownloadHistoryStore {
    static let shared = DownloadHistoryStore()
    private let storageKey = "DOC_TRUYEN_DOWNLOAD_HISTORY_V1"

    private init() {}

    private func loadAll() -> [String: DownloadHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let dict = try? JSONDecoder().decode([String: DownloadHistoryEntry].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveAll(_ dict: [String: DownloadHistoryEntry]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func allEntries() -> [DownloadHistoryEntry] {
        loadAll().values.sorted { $0.updatedAt > $1.updatedAt }
    }

    func entry(forFolderId folderId: String) -> DownloadHistoryEntry? {
        loadAll()[folderId]
    }

    func save(_ entry: DownloadHistoryEntry) {
        guard !entry.folderId.isEmpty else { return }
        var dict = loadAll()
        dict[entry.folderId] = entry
        saveAll(dict)
    }

    func clearAll() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
