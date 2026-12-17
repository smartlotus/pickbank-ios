import CryptoKit
import Foundation

public enum AiClientError: LocalizedError, Sendable, Equatable {
    case missingApiKey, invalidEndpoint, emptyResponse, invalidModel(String), httpError(Int), network, keychain

    public var errorDescription: String? { message(.zhHans) }

    public func message(_ language: AppLanguage) -> String {
        let zh = language == .zhHans
        switch self {
        case .missingApiKey: return zh ? "请先填写 API Key。" : "Enter your API key first."
        case .invalidEndpoint: return zh ? "请填写完整的 HTTPS 服务地址，不含查询参数或凭据。" : "Enter an HTTPS endpoint without credentials or query parameters."
        case .invalidModel: return zh ? "请检查模型 ID。OpenRouter 仅支持 openrouter/free 或厂商/模型:free。" : "Check the model ID. Use openrouter/free or vendor/model:free on OpenRouter."
        case .httpError(401), .httpError(403): return zh ? "请检查密钥和模型访问权限。" : "Check your key and model access."
        case .httpError(402): return zh ? "当前模型不可用，未切换到付费模型。" : "Unavailable. No paid fallback was used."
        case .httpError(429): return zh ? "请求已达限额，请稍后再试。" : "Rate limited. Try again later."
        case .httpError(let code): return zh ? "服务暂不可用（HTTP \(code)）。" : "Service unavailable (HTTP \(code))."
        case .emptyResponse: return zh ? "模型没有返回可用内容。" : "No usable answer was returned."
        case .network: return zh ? "连接中断或超时。" : "Connection failed or timed out."
        case .keychain: return zh ? "无法更新钥匙串，请解锁设备后重试。" : "Could not update Keychain. Unlock your device and try again."
        }
    }
}

/// A validated service URL is the credential boundary. Display names and imported
/// preferences must never be used to select a secret.
public struct AiEndpoint: Sendable, Hashable {
    public let url: URL
    public let isOpenRouter: Bool
    public let model: String
    public static let router = "https://openrouter.ai/api/v1"
    public static let freeModel = "openrouter/free"

    public init(baseUrl: String, modelId: String, provider: String? = nil) throws {
        let raw = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !raw.contains("\\"), !raw.contains("%"), !raw.contains(where: \.isWhitespace),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !host.hasSuffix("."), !parts.path.contains("//") else { throw AiClientError.invalidEndpoint }
        parts.scheme = "https"
        parts.host = host
        if parts.port == 443 { parts.port = nil }
        let router = host == "openrouter.ai"
        if let preset = AiModelPreset.builtInPresets.first(where: { $0.name == provider }),
           URL(string: preset.baseUrl)?.host != host { throw AiClientError.invalidEndpoint }
        if host.hasSuffix(".openrouter.ai") { throw AiClientError.invalidEndpoint }
        var path = parts.path
        while path.last == "/" { path.removeLast() }
        if router {
            guard parts.port == nil, ["", "/api", "/api/v1", "/api/v1/chat/completions"].contains(path) else {
                throw AiClientError.invalidEndpoint
            }
            path = "/api/v1/chat/completions"
        } else if !path.hasSuffix("/chat/completions") {
            if path.range(of: #"/v[0-9]+$"#, options: .regularExpression) == nil { path += "/v1" }
            path += "/chat/completions"
        }
        parts.path = path
        guard let url = parts.url else { throw AiClientError.invalidEndpoint }
        var model = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if router && model.isEmpty { model = Self.freeModel }
        guard !model.isEmpty, model.count <= 200, !model.contains(where: \.isWhitespace),
              !router || Self.isFreeModel(model) else { throw AiClientError.invalidModel(model) }
        self.url = url
        self.model = model
        isOpenRouter = router
    }

    public static func isFreeModel(_ id: String) -> Bool {
        id == freeModel || id.range(of: #"^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+:free$"#, options: .regularExpression) != nil
    }

    public var secretAccount: String {
        "ai.endpoint." + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct AiCompletion: Sendable, Equatable {
    public let text: String
    public let model: String
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct OpenAICompatibleClient: Sendable {
    private let session: URLSession
    public init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }

    public func testConnection(baseUrl: String, modelId: String, apiKey: String) async throws -> String {
        try await chat(baseUrl: baseUrl, modelId: modelId, apiKey: apiKey, systemPrompt: "Connectivity test.",
                       userPrompt: "Reply with exactly PickBank AI Ready.")
    }

    public func chat(baseUrl: String, modelId: String, apiKey: String, systemPrompt: String, userPrompt: String) async throws -> String {
        let endpoint = try AiEndpoint(baseUrl: baseUrl, modelId: modelId)
        return try await complete(endpoint: endpoint, apiKey: apiKey, systemPrompt: systemPrompt, userPrompt: userPrompt).text
    }

    public func complete(endpoint: AiEndpoint, apiKey: String, systemPrompt: String, userPrompt: String) async throws -> AiCompletion {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else { throw AiClientError.missingApiKey }
        struct Message: Encodable { let role: String; let content: String }
        struct Policy: Encodable { let data_collection = "deny" }
        struct Request: Encodable {
            let model: String
            let messages: [Message]
            let provider: Policy?
            let max_tokens = 800
        }
        var request = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if endpoint.isOpenRouter { request.setValue("PickBank", forHTTPHeaderField: "X-OpenRouter-Title") }
        request.httpBody = try JSONEncoder().encode(Request(
            model: endpoint.model, messages: [
                Message(role: "system", content: systemPrompt), Message(role: "user", content: userPrompt)
            ], provider: endpoint.isOpenRouter ? Policy() : nil
        ))
        let (bytes, http) = try await send(request)
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message?
                let finish_reason: String?
            }
            struct Failure: Decodable { let code: Int? }
            let choices: [Choice]?
            let model: String?
            let error: Failure?
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: bytes) else { throw AiClientError.emptyResponse }
        if let error = result.error { throw AiClientError.httpError(error.code ?? http.statusCode) }
        guard let choice = result.choices?.first,
              !["error", "content_filter", "length"].contains(choice.finish_reason ?? ""),
              let content = choice.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !content.isEmpty else { throw AiClientError.emptyResponse }
        return AiCompletion(text: content, model: result.model?.isEmpty == false ? result.model! : endpoint.model)
    }

    /// Explicit, unauthenticated catalog refresh. No key, question or ledger is sent.
    public func freeModels() async throws -> [String] {
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        let (data, _) = try await send(request)
        struct Listing: Decodable {
            struct Model: Decodable {
                struct Price: Decodable { let prompt: String?; let completion: String? }
                struct Architecture: Decodable { let output_modalities: [String]? }
                let id: String
                let pricing: Price?
                let architecture: Architecture?
            }
            let data: [Model]
        }
        guard let list = try? JSONDecoder().decode(Listing.self, from: data) else { throw AiClientError.emptyResponse }
        let models = list.data.filter {
            $0.id != AiEndpoint.freeModel && AiEndpoint.isFreeModel($0.id)
            && Double($0.pricing?.prompt ?? "") == 0 && Double($0.pricing?.completion ?? "") == 0
            && $0.architecture?.output_modalities?.contains("text") != false
        }
        return [AiEndpoint.freeModel] + Set(models.map(\.id)).sorted()
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        do {
            let (bytes, response) = try await session.data(for: request, delegate: NoRedirect())
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw AiClientError.invalidEndpoint }
            guard (200..<300).contains(http.statusCode) else { throw AiClientError.httpError(http.statusCode) }
            return (bytes, http)
        } catch let error as AiClientError { throw error }
        catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw AiClientError.network
        }
    }
}
