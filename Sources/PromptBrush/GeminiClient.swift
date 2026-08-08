import Foundation

enum GeminiError: LocalizedError {
    case http(Int, String)
    case blocked(String)
    case noImage(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body): return "Gemini API \(code): \(body)"
        case .blocked(let reason): return "Gemini blocked the prompt: \(reason)"
        case .noImage(let detail): return "Gemini returned no image (\(detail))"
        }
    }
}

/// Minimal Gemini image client — generateContent with inline images, defensive parsing
/// of blocked/refused responses (they omit "candidates"/"content"/"parts").
struct GeminiClient {
    static let baseURL = "https://generativelanguage.googleapis.com/v1beta"

    let apiKey: String

    func generateImage(
        model: String,
        prompt: String,
        imagePngs: [Data],
        imageSize: String?,
        aspectRatio: String?) async throws -> Data
    {
        var parts: [[String: Any]] = [["text": prompt]]
        for png in imagePngs {
            parts.append(["inline_data": [
                "mime_type": "image/png",
                "data": png.base64EncodedString(),
            ]])
        }
        var generationConfig: [String: Any] = ["responseModalities": ["IMAGE"]]
        var imageConfig: [String: Any] = [:]
        if let imageSize { imageConfig["imageSize"] = imageSize }
        if let aspectRatio { imageConfig["aspectRatio"] = aspectRatio }
        if !imageConfig.isEmpty { generationConfig["imageConfig"] = imageConfig }
        let payload: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": generationConfig,
        ]

        var request = URLRequest(url: url("models/\(model):generateContent"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 300

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw GeminiError.http(status, Self.truncate(String(decoding: data, as: UTF8.self)))
        }
        return try Self.extractImage(from: data)
    }

    func listImageModels() async throws -> [String] {
        let (data, response) = try await URLSession.shared.data(from: url("models", query: "pageSize=200"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw GeminiError.http(status, Self.truncate(String(decoding: data, as: UTF8.self)))
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { model -> String? in
            guard let name = (model["name"] as? String)?.replacingOccurrences(of: "models/", with: ""),
                  let methods = model["supportedGenerationMethods"] as? [String],
                  methods.contains("generateContent"),
                  name.localizedCaseInsensitiveContains("image") else { return nil }
            return name
        }
    }

    private func url(_ path: String, query: String? = nil) -> URL {
        var text = "\(Self.baseURL)/\(path)?key=\(apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? apiKey)"
        if let query { text += "&\(query)" }
        return URL(string: text)!
    }

    private static func extractImage(from data: Data) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GeminiError.noImage("unparseable response")
        }
        if let feedback = root["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String {
            throw GeminiError.blocked(reason)
        }
        var finishReason: String?
        var textReply: String?
        for candidate in root["candidates"] as? [[String: Any]] ?? [] {
            if finishReason == nil {
                finishReason = candidate["finishReason"] as? String
            }
            let content = candidate["content"] as? [String: Any]
            for part in content?["parts"] as? [[String: Any]] ?? [] {
                let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any]
                if let b64 = inline?["data"] as? String, let bytes = Data(base64Encoded: b64) {
                    return bytes
                }
                if textReply == nil, let text = part["text"] as? String {
                    textReply = text
                }
            }
        }
        var details: [String] = []
        if let finishReason, finishReason != "STOP" { details.append("finish reason \(finishReason)") }
        if let textReply { details.append("model said: \"\(truncate(textReply))\"") }
        if details.isEmpty { details.append("empty response") }
        throw GeminiError.noImage(details.joined(separator: "; "))
    }

    private static func truncate(_ text: String) -> String {
        text.count <= 300 ? text : String(text.prefix(300)) + "…"
    }
}
