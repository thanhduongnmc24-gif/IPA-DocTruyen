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
    case flash31Lite = "3.1-flash-lite"
    case flash35Lite = "3.5-flash-lite"
    case flash38Lite = "3.8-flash-lite"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .flash31Lite:
            return "Gemini 3.1 Flash Lite"
        case .flash35Lite:
            return "Gemini 3.5 Flash Lite"
        case .flash38Lite:
            return "Gemini 3.8 Flash Lite"
        }
    }

    var shortBadge: String {
        switch self {
        case .flash31Lite:
            return "3.1 Flash Lite"
        case .flash35Lite:
            return "3.5 Flash Lite"
        case .flash38Lite:
            return "3.8 Flash Lite"
        }
    }

    var candidateEndpointModels: [String] {
        switch self {
        case .flash31Lite:
            return [
                "gemini-3.1-flash-lite-preview",
                "gemini-3.1-flash-lite",
                "gemini-2.5-flash-lite"
            ]
        case .flash35Lite:
            return [
                "gemini-3.5-flash-lite",
                "gemini-3.5-flash",
                "gemini-2.5-flash-lite",
                "gemini-2.5-flash"
            ]
        case .flash38Lite:
            return [
                "gemini-3.8-flash-lite",
                "gemini-3.8-flash",
                "gemini-2.5-flash-lite",
                "gemini-2.5-flash"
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

    /// Trích xuất số thứ tự chương từ tên file (hỗ trợ cả "0014 - ..." lẫn "Chương 1: ...") để sắp xếp chuẩn 1 -> N
    static func extractChapterSortNumber(from fileName: String) -> Int? {
        var name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".txt") {
            name = String(name.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !name.isEmpty else { return nil }

        // 1. Dạng mở đầu bằng số: "0014 - ..." hoặc "14. ..."
        if let regex = try? NSRegularExpression(pattern: #"^0*(\d{1,6})(?:\s*[-–—._:\s]|$)"#),
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let range = Range(match.range(at: 1), in: name),
           let num = Int(name[range]) {
            return num
        }

        // 2. Dạng "Chương 1: ..." / "Hồi 1" / "Tập 1" / "Chapter 1"
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
        if let regex = try? NSRegularExpression(pattern: #"(?:chuong|hoi|tap|chapter|ch)\s*[:.\-#]?\s*0*(\d{1,6})"#),
           let match = regex.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)),
           let range = Range(match.range(at: 1), in: folded),
           let num = Int(folded[range]) {
            return num
        }

        return nil
    }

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
                    // Giữ tiền tố số 4 chữ số (vd: "0001 - Chương 1: ...") để không bị nhảy thứ tự trên Google Drive khi trộn với file chưa dịch
                    let existingNum = extractChapterSortNumber(from: rawFileName)
                        ?? extractChapterSortNumber(from: safeTitle)
                    let alreadyHasLeadingDigits = safeTitle.range(of: #"^\d{1,5}\s*[-–—._:]"#, options: .regularExpression) != nil
                    if let num = existingNum, num > 0, !alreadyHasLeadingDigits {
                        return String(format: "%04d - %@", num, safeTitle)
                    }
                    return safeTitle
                }
            }
        }

        return nil
    }

    private static func normalizeForHeaderCompare(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: #"^[#*>\-\s]+"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        s = s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
        // Giữ lại chữ cái & chữ số, thay ký tự đặc biệt thành khoảng trắng
        let scalars = s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        let collapsed = String(scalars)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed
    }

    private static func stripNumericFilePrefix(_ rawName: String) -> String {
        var name = rawName
        if name.lowercased().hasSuffix(".txt") {
            name = String(name.dropLast(4))
        }
        if let r = name.range(of: #"^\d{1,5}\s*[-–—._:]\s*"#, options: .regularExpression) {
            name.removeSubrange(r)
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Xóa các dòng đầu tiên trùng tên truyện hoặc trùng tiêu đề chương (vd: tên truyện in hoa + dòng "Chương X: ...")
    static func stripDuplicateLeadingHeaderLines(
        from content: String,
        storyTitle: String,
        chapterTitle: String?,
        rawFileName: String
    ) -> String {
        let lines = content.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return content }

        let normStory = normalizeForHeaderCompare(storyTitle)
        let normChapter = normalizeForHeaderCompare(chapterTitle ?? "")
        let normRawName = normalizeForHeaderCompare(stripNumericFilePrefix(rawFileName))

        var cutIndex = 0
        var inspectedNonEmpty = 0
        var removedCount = 0

        for idx in 0..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                cutIndex = idx + 1
                continue
            }

            inspectedNonEmpty += 1
            if inspectedNonEmpty > 6 {
                break
            }

            // Dòng quá dài là nội dung truyện thật, dừng ngay
            if trimmed.count > 140 {
                break
            }

            let normLine = normalizeForHeaderCompare(trimmed)
            guard !normLine.isEmpty else {
                cutIndex = idx + 1
                continue
            }

            var isDuplicateHeader = false

            // 1. Trùng tên truyện (vd: "HỖN ĐỘN THIÊN ĐẾ QUYẾT")
            if normStory.count >= 3 {
                if normLine == normStory
                    || normLine == "truyen \(normStory)"
                    || normLine == "ten truyen \(normStory)"
                    || (normLine.contains(normStory) && normLine.count <= normStory.count + 14) {
                    isDuplicateHeader = true
                }
            }

            // 2. Trùng tên chương đã đổi hoặc tên file chương
            if !isDuplicateHeader && normChapter.count >= 3 {
                if normLine == normChapter
                    || (normLine.contains(normChapter) && normLine.count <= normChapter.count + 16)
                    || (normChapter.contains(normLine) && normLine.count >= 6 && normLine.hasPrefix("chuong ")) {
                    isDuplicateHeader = true
                }
            }

            if !isDuplicateHeader && normRawName.count >= 3 {
                if normLine == normRawName
                    || (normLine.contains(normRawName) && normLine.count <= normRawName.count + 16) {
                    isDuplicateHeader = true
                }
            }

            // 3. Dòng tiêu đề dạng "Chương <số>..." lặp lại ở đầu chương
            if !isDuplicateHeader && trimmed.count <= 110 {
                if normLine.range(of: #"^chuong\s+\d+"#, options: .regularExpression) != nil {
                    isDuplicateHeader = true
                }
            }

            if isDuplicateHeader {
                removedCount += 1
                cutIndex = idx + 1
            } else {
                break
            }
        }

        guard removedCount > 0 else { return content }

        // Bỏ thêm các dòng trống ngay sau phần tiêu đề vừa xóa
        while cutIndex < lines.count && lines[cutIndex].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cutIndex += 1
        }

        guard cutIndex < lines.count else { return content }
        let cleaned = lines[cutIndex...].joined(separator: "\n")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? content : cleaned
    }
}


// MARK: - Thông tin Tổng quan & Giới thiệu truyện (Lưu thành 0000 - Giới thiệu.txt, không hiện lượt đọc)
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
    var isTranslationCompleted: Bool
    var translatedChaptersCount: Int
    var totalChaptersCount: Int

    static let introFileName = "0000 - Giới thiệu.txt"

    init(
        folderId: String,
        sourceUrl: String = "",
        title: String = "",
        author: String = "",
        genres: String = "",
        chapterCountText: String = "",
        status: String = "",
        synopsis: String = "",
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        isTranslationCompleted: Bool = false,
        translatedChaptersCount: Int = 0,
        totalChaptersCount: Int = 0
    ) {
        self.folderId = folderId
        self.sourceUrl = sourceUrl
        self.title = title
        self.author = author
        self.genres = genres
        self.chapterCountText = chapterCountText
        self.status = status
        self.synopsis = synopsis
        self.updatedAt = updatedAt
        self.isTranslationCompleted = isTranslationCompleted
        self.translatedChaptersCount = translatedChaptersCount
        self.totalChaptersCount = totalChaptersCount
    }

    enum CodingKeys: String, CodingKey {
        case folderId, sourceUrl, title, author, genres, chapterCountText, status, synopsis, updatedAt
        case isTranslationCompleted, translatedChaptersCount, totalChaptersCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.folderId = try c.decode(String.self, forKey: .folderId)
        self.sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.genres = try c.decodeIfPresent(String.self, forKey: .genres) ?? ""
        self.chapterCountText = try c.decodeIfPresent(String.self, forKey: .chapterCountText) ?? ""
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        self.synopsis = try c.decodeIfPresent(String.self, forKey: .synopsis) ?? ""
        self.updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? Date().timeIntervalSince1970
        self.isTranslationCompleted = try c.decodeIfPresent(Bool.self, forKey: .isTranslationCompleted) ?? false
        self.translatedChaptersCount = try c.decodeIfPresent(Int.self, forKey: .translatedChaptersCount) ?? 0
        self.totalChaptersCount = try c.decodeIfPresent(Int.self, forKey: .totalChaptersCount) ?? 0
    }

    var genreList: [String] {
        genres
            .components(separatedBy: CharacterSet(charactersIn: ",;•|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var effectiveIsTranslationCompleted: Bool {
        if isTranslationCompleted { return true }
        return totalChaptersCount > 0 && translatedChaptersCount >= totalChaptersCount
    }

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

        let transLabel = effectiveIsTranslationCompleted
            ? "Đã dịch xong"
            : (translatedChaptersCount > 0 ? "Đang dịch" : "Chưa dịch")
        lines.append("Trạng thái dịch: \(transLabel)")
        if totalChaptersCount > 0 {
            let shownTranslated = effectiveIsTranslationCompleted ? max(translatedChaptersCount, totalChaptersCount) : translatedChaptersCount
            lines.append("Tiến độ dịch: \(shownTranslated)/\(totalChaptersCount) chương")
        } else if translatedChaptersCount > 0 {
            lines.append("Tiến độ dịch: \(translatedChaptersCount) chương")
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
        var isTransDone = false
        var transCount = 0
        var totalCount = 0
        var synopsisLines: [String] = []
        var inSynopsis = false

        for line in allLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if inSynopsis {
                synopsisLines.append(line)
                continue
            }
            let folded = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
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
            } else if folded.hasPrefix("trang thai dich:") {
                let val = valueAfterColon(trimmed)
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
                if val.contains("da dich xong") || val.contains("hoan thanh") || val.contains("100%") {
                    isTransDone = true
                }
            } else if folded.hasPrefix("tien do dich:") {
                let val = valueAfterColon(trimmed)
                if let regex = try? NSRegularExpression(pattern: #"(\d+)\s*/\s*(\d+)"#),
                   let match = regex.firstMatch(in: val, range: NSRange(val.startIndex..., in: val)),
                   let r1 = Range(match.range(at: 1), in: val),
                   let r2 = Range(match.range(at: 2), in: val),
                   let c1 = Int(val[r1]),
                   let c2 = Int(val[r2]) {
                    transCount = c1
                    totalCount = c2
                    if c2 > 0 && c1 >= c2 {
                        isTransDone = true
                    }
                }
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
            updatedAt: Date().timeIntervalSince1970,
            isTranslationCompleted: isTransDone,
            translatedChaptersCount: transCount,
            totalChaptersCount: totalCount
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

    func allMetadata() -> [String: StoryMetadata] {
        loadAll()
    }

    func save(_ meta: StoryMetadata) {
        guard !meta.folderId.isEmpty else { return }
        var dict = loadAll()
        dict[meta.folderId] = meta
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
