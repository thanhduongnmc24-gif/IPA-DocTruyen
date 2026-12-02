import Foundation

enum GeminiServiceError: LocalizedError {
    case emptyAPIKey
    case emptyContent
    case quotaExceededAllModels(String)
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .emptyAPIKey:
            return "Bạn chưa nhập Gemini API Key. Hãy mở Cài đặt AI để nhập API Key trước khi dịch."
        case .emptyContent:
            return "Nội dung chương trống, không có gì để dịch."
        case .quotaExceededAllModels(let detail):
            return "Máy chủ Gemini hiện đang quá tải hoặc hết hạn mức (Quota) trên tất cả các model dự phòng: \(detail)"
        case .apiError(let message):
            return message
        }
    }
}

struct GeminiTranslationOutcome {
    let translatedText: String
    let usedModelChoice: GeminiModelChoice
    let actualEndpointModel: String
    let didAutoSwitchToFallback: Bool
}

final class GeminiService {
    static let shared = GeminiService()
    private let session: URLSession
    private let lock = NSLock()
    private var lastWorkingEndpointByChoice: [GeminiModelChoice: String] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 240
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config)
    }

    private func prioritizedCandidates(for choice: GeminiModelChoice) -> [String] {
        lock.lock()
        let remembered = lastWorkingEndpointByChoice[choice]
        lock.unlock()

        var list = choice.candidateEndpointModels
        if let remembered, let idx = list.firstIndex(of: remembered), idx > 0 {
            list.remove(at: idx)
            list.insert(remembered, at: 0)
        }
        return list
    }

    private func rememberWorkingEndpoint(_ endpoint: String, for choice: GeminiModelChoice) {
        lock.lock()
        lastWorkingEndpointByChoice[choice] = endpoint
        lock.unlock()
    }

    func translateChapterContent(
        rawContent: String,
        customInstruction: String,
        apiKey: String,
        preferredModel: GeminiModelChoice,
        autoFallbackWhenQuotaExceeded: Bool = true
    ) async throws -> GeminiTranslationOutcome {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw GeminiServiceError.emptyAPIKey
        }

        let trimmedContent = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else {
            throw GeminiServiceError.emptyContent
        }

        let instruction = customInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? DefaultPrompts.standardNovelPolish
            : customInstruction

        var modelOrder: [GeminiModelChoice] = [preferredModel]
        if autoFallbackWhenQuotaExceeded {
            let fallback: GeminiModelChoice = (preferredModel == .flash35Lite) ? .flash31Lite : .flash35Lite
            modelOrder.append(fallback)
        }

        var lastErrorMessage = "Không thể kết nối tới Gemini API."

        // Hỗ trợ tự động chờ hồi hạn mức mỗi phút (RPM Cooldown) tối đa 3 vòng lớn nếu cả 2 nhánh model đều báo 429/503
        for cooldownRound in 1...3 {
            for (choiceIndex, choice) in modelOrder.enumerated() {
                let candidates = prioritizedCandidates(for: choice)

                for endpointModel in candidates {
                    for attempt in 1...3 {
                        if Task.isCancelled {
                            throw CancellationError()
                        }

                        do {
                            let resultText = try await callGenerateContent(
                                endpointModel: endpointModel,
                                apiKey: cleanKey,
                                systemInstruction: instruction,
                                userContent: trimmedContent
                            )
                            rememberWorkingEndpoint(endpointModel, for: choice)
                            return GeminiTranslationOutcome(
                                translatedText: resultText,
                                usedModelChoice: choice,
                                actualEndpointModel: endpointModel,
                                didAutoSwitchToFallback: choiceIndex > 0
                            )
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch let err as InternalCallError {
                            lastErrorMessage = err.message

                            if err.isModelNotFound {
                                // Model ID không tồn tại trên endpoint -> chuyển ngay sang candidate tiếp theo
                                break
                            } else if err.isServerOverloaded {
                                // Lỗi 503 High Demand / Overloaded -> chờ rồi thử lại
                                if attempt < 3 {
                                    let delayNs = UInt64(attempt) * 2_000_000_000
                                    try? await Task.sleep(nanoseconds: delayNs)
                                    continue
                                } else {
                                    break
                                }
                            } else if err.isQuotaExceeded {
                                // Lỗi 429 (chạm giới hạn RPM mỗi phút) -> chờ 3s thử lại 1 lần trước khi đổi model
                                if attempt == 1 {
                                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                                    continue
                                } else {
                                    break
                                }
                            } else {
                                throw GeminiServiceError.apiError(err.message)
                            }
                        } catch {
                            lastErrorMessage = error.localizedDescription
                            if attempt < 3 {
                                try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_800_000_000)
                                continue
                            } else {
                                break
                            }
                        }
                    }
                }
            }

            // Nếu đã thử hết các model mà vẫn chạm giới hạn 429/503, tự động nghỉ 8s - 15s để sang phút mới rồi dịch tiếp
            if cooldownRound < 3 && !Task.isCancelled {
                let waitSeconds = UInt64(cooldownRound * 7)
                try? await Task.sleep(nanoseconds: waitSeconds * 1_000_000_000)
            }
        }

        throw GeminiServiceError.quotaExceededAllModels(lastErrorMessage)
    }

    private struct InternalCallError: Error {
        let statusCode: Int
        let message: String
        let isQuotaExceeded: Bool
        let isServerOverloaded: Bool
        let isModelNotFound: Bool
    }

    private func callGenerateContent(
        endpointModel: String,
        apiKey: String,
        systemInstruction: String,
        userContent: String
    ) async throws -> String {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(endpointModel):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw InternalCallError(
                statusCode: 400,
                message: "URL Gemini không hợp lệ.",
                isQuotaExceeded: false,
                isServerOverloaded: false,
                isModelNotFound: false
            )
        }

        let promptPayload = """
\(systemInstruction)

--- NỘI DUNG GỐC CẦN DỊCH / BIÊN TẬP LẠI ---
\(userContent)
"""

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": promptPayload]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.35,
                "topP": 0.95
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500

        if !(200...299).contains(statusCode) {
            let rawText = String(data: data, encoding: .utf8) ?? ""
            let lower = rawText.lowercased()

            let isQuota = statusCode == 429 ||
                lower.contains("quota") ||
                lower.contains("resource_exhausted") ||
                lower.contains("rate limit")

            let isOverloaded = statusCode == 503 ||
                statusCode == 502 ||
                statusCode == 504 ||
                lower.contains("high demand") ||
                lower.contains("overloaded") ||
                lower.contains("unavailable") ||
                lower.contains("try again later")

            let isNotFound = statusCode == 404 ||
                lower.contains("not found") ||
                lower.contains("not supported")

            var parsedError = "Lỗi Gemini API (HTTP \(statusCode))"
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                parsedError = msg
            }

            throw InternalCallError(
                statusCode: statusCode,
                message: parsedError,
                isQuotaExceeded: isQuota,
                isServerOverloaded: isOverloaded,
                isModelNotFound: isNotFound
            )
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw InternalCallError(
                statusCode: 500,
                message: "Phản hồi từ Gemini không đúng định dạng.",
                isQuotaExceeded: false,
                isServerOverloaded: false,
                isModelNotFound: false
            )
        }

        let combinedText = parts.compactMap { $0["text"] as? String }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combinedText.isEmpty else {
            throw InternalCallError(
                statusCode: 500,
                message: "Gemini trả về nội dung rỗng.",
                isQuotaExceeded: false,
                isServerOverloaded: false,
                isModelNotFound: false
            )
        }

        return combinedText
    }

    // MARK: - AI Quét tìm nút mũi tên / nút Chương sau cho từng website truyện
    struct DetectedNextButtonAIResult {
        let candidateIndex: Int
        let cssSelector: String
        let reason: String
    }

    func detectNextChapterButton(
        pageUrl: String,
        candidatesJSON: String,
        apiKey: String,
        preferredModel: GeminiModelChoice
    ) async throws -> DetectedNextButtonAIResult? {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw GeminiServiceError.emptyAPIKey
        }

        let systemInstruction = """
Bạn là chuyên gia phân tích giao diện web đọc truyện (HTML/DOM).
Dưới đây là danh sách JSON các phần tử có thể bấm được (nút, thẻ a, button, icon mũi tên, phân trang...) trên một trang đọc chương truyện.
Nhiệm vụ của bạn: Tìm ĐÚNG 1 phần tử dùng để chuyển sang **Chương sau / Chương tiếp theo** (có thể là chữ "Chương sau", "Chương tiếp", "Tiếp", "Next", "下一章", hoặc chỉ là nút icon mũi tên phải như `>`, `→`, `»`, `chevron-right`, `arrow-right`, `fa-angle-right`, v.v.).
Tuyệt đối KHÔNG chọn nút "Chương trước", "Mục lục", "Trang chủ", "Đọc từ đầu", hay quảng cáo.

Trả về DUY NHẤT một JSON hợp lệ (không thêm markdown, không thêm giải thích ngoài JSON) theo đúng mẫu:
{"index": 12, "cssSelector": "a.next-chap", "reason": "Nút mũi tên phải chuyển chương sau"}

Quy tắc cho cssSelector:
- Phải là CSS selector ổn định dùng được cho MỌI chương khác trên cùng website (ưu tiên #id, class ổn định, thuộc tính rel/aria-label/data-action; KHÔNG dùng href chứa số chương cụ thể).
- Nếu không có phần tử nào là nút sang chương sau, trả về {"index": -1, "cssSelector": "", "reason": "Không tìm thấy"}.
"""

        let userPayload = """
URL trang hiện tại: \(pageUrl)
Danh sách phần tử bấm được (JSON):
\(candidatesJSON)
"""

        let modelOrder: [GeminiModelChoice] = [
            preferredModel,
            preferredModel == .flash35Lite ? .flash31Lite : .flash35Lite
        ]

        var lastErr: Error?
        for choice in modelOrder {
            let candidates = prioritizedCandidates(for: choice)
            for endpointModel in candidates {
                if Task.isCancelled { throw CancellationError() }
                do {
                    let rawReply = try await callGenerateContent(
                        endpointModel: endpointModel,
                        apiKey: cleanKey,
                        systemInstruction: systemInstruction,
                        userContent: userPayload
                    )
                    rememberWorkingEndpoint(endpointModel, for: choice)
                    return parseDetectedNextButtonJSON(rawReply)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as InternalCallError {
                    lastErr = GeminiServiceError.apiError(err.message)
                    if err.isModelNotFound || err.isQuotaExceeded || err.isServerOverloaded {
                        continue
                    }
                    throw GeminiServiceError.apiError(err.message)
                } catch {
                    lastErr = error
                    continue
                }
            }
        }

        if let lastErr {
            throw lastErr
        }
        return nil
    }

    private func parseDetectedNextButtonJSON(_ raw: String) -> DetectedNextButtonAIResult? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let idx: Int
        if let i = json["index"] as? Int {
            idx = i
        } else if let s = json["index"] as? String, let parsed = Int(s) {
            idx = parsed
        } else {
            idx = -1
        }

        let selector = ((json["cssSelector"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = ((json["reason"] as? String) ?? "AI nhận diện nút chương sau").trimmingCharacters(in: .whitespacesAndNewlines)

        if idx < 0 && selector.isEmpty {
            return nil
        }
        return DetectedNextButtonAIResult(candidateIndex: idx, cssSelector: selector, reason: reason)
    }

    // MARK: - AI Quét & Dịch thông tin Tổng quan truyện (Tác giả, Thể loại, Số chương, Trạng thái, Giới thiệu)
    struct ExtractedStoryIntroAIResult {
        let title: String
        let author: String
        let genres: String
        let chapterCount: String
        let status: String
        let synopsis: String
    }

    func extractAndTranslateStoryMetadata(
        pageUrl: String,
        rawPageText: String,
        apiKey: String,
        preferredModel: GeminiModelChoice
    ) async throws -> ExtractedStoryIntroAIResult {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            throw GeminiServiceError.emptyAPIKey
        }

        let trimmedText = String(rawPageText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(7000))
        guard !trimmedText.isEmpty else {
            throw GeminiServiceError.emptyContent
        }

        let systemInstruction = """
Bạn là biên tập viên tiểu thuyết chuyên nghiệp. Hãy đọc nội dung trang giới thiệu truyện dưới đây (có thể là tiếng Trung hoặc tiếng Việt convert), trích xuất thông tin và DỊCH / BIÊN TẬP MƯỢT sang tiếng Việt tự nhiên.

Trả về DUY NHẤT một JSON hợp lệ (không bọc markdown, không viết thêm gì ngoài JSON) theo đúng mẫu:
{
  "title": "Tên truyện đã dịch mượt (chữ hoa đầu câu hợp lý)",
  "author": "Tên tác giả (Hán-Việt chuẩn)",
  "genres": "Thể loại cách nhau bởi dấu phẩy (vd: Tiên Hiệp, Huyền Huyễn, Hệ Thống)",
  "chapterCount": "Số chương (vd: 1030 hoặc 1030 chương; để rỗng nếu không thấy)",
  "status": "Full hoặc Đang ra",
  "synopsis": "Phần giới thiệu/tóm tắt nội dung truyện đã dịch mượt, tự nhiên, loại bỏ câu quảng cáo mời đánh giá hoặc tên website."
}

QUY TẮC BẮT BUỘC:
- TUYỆT ĐỐI KHÔNG đưa số lượt xem, lượt đọc, lượt thích, điểm đánh giá sao, hay lời kêu gọi bình luận vào bất kỳ trường nào.
- Nếu thiếu trường nào, trả về chuỗi rỗng "".
"""

        let userPayload = """
URL trang giới thiệu: \(pageUrl)

Nội dung trang web:
\(trimmedText)
"""

        let modelOrder: [GeminiModelChoice] = [
            preferredModel,
            preferredModel == .flash35Lite ? .flash31Lite : .flash35Lite
        ]

        var lastErr: Error = GeminiServiceError.apiError("Không thể phân tích trang giới thiệu truyện.")
        for choice in modelOrder {
            let candidates = prioritizedCandidates(for: choice)
            for endpointModel in candidates {
                if Task.isCancelled { throw CancellationError() }
                do {
                    let rawReply = try await callGenerateContent(
                        endpointModel: endpointModel,
                        apiKey: cleanKey,
                        systemInstruction: systemInstruction,
                        userContent: userPayload
                    )
                    rememberWorkingEndpoint(endpointModel, for: choice)
                    if let parsed = parseStoryIntroJSON(rawReply) {
                        return parsed
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as InternalCallError {
                    lastErr = GeminiServiceError.apiError(err.message)
                    if err.isModelNotFound || err.isQuotaExceeded || err.isServerOverloaded {
                        continue
                    }
                    throw GeminiServiceError.apiError(err.message)
                } catch {
                    lastErr = error
                    continue
                }
            }
        }

        throw lastErr
    }

    private func parseStoryIntroJSON(_ raw: String) -> ExtractedStoryIntroAIResult? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let title = ((json["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = ((json["author"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let genres = ((json["genres"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let chapterCount = ((json["chapterCount"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = ((json["status"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let synopsis = ((json["synopsis"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return ExtractedStoryIntroAIResult(
            title: title,
            author: author,
            genres: genres,
            chapterCount: chapterCount,
            status: status,
            synopsis: synopsis
        )
    }
}
