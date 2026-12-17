import Foundation
import Testing
@testable import PickBankCore
import PickBankUI

/// Intercept every request. No live endpoint or account is used by these tests.
private final class RouterStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let reply: String
        var code = 200
        if request.url?.path == "/api/v1/models" {
            #expect(authorization == nil)
            #expect(request.httpBody == nil)
            reply = """
            {"data":[
              {"id":"a/valid:free","pricing":{"prompt":"0","completion":"0.0"}},
              {"id":"a/valid:free","pricing":{"prompt":"0","completion":"0"}},
              {"id":"a/cost:free","pricing":{"prompt":"0","completion":"0.0001"}},
              {"id":"a/image:free","pricing":{"prompt":"0","completion":"0"},"architecture":{"output_modalities":["image"]}},
              {"id":"a/paid","pricing":{"prompt":"0","completion":"0"}}
            ]}
            """
        } else {
            #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
            #expect(request.httpMethod == "POST")
            if authorization == "Bearer simulated-limit" {
                code = 429
                reply = #"{"error":{"message":"internal provider details"}}"#
            } else {
                #expect(authorization == "Bearer simulated-ok")
                var bytes = request.httpBody ?? Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 1024)
                    while true {
                        let size = stream.read(&buffer, maxLength: 1024)
                        guard size > 0 else { break }
                        bytes.append(contentsOf: buffer.prefix(size))
                    }
                }
                let body = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
                #expect(body?["model"] as? String == "openrouter/free")
                #expect(body?["models"] == nil)
                #expect((body?["provider"] as? [String:String])?["data_collection"] == "deny")
                let messages = body?["messages"] as? [[String:String]]
                let prompt = messages?.last?["content"] ?? ""
                #expect(prompt.contains("12.34"))
                #expect(prompt.contains("餐饮"))
                for privateValue in ["private-note", "private-input", "other-category", "other-wallet", "ledger-id", "987.65"] {
                    #expect(!String(decoding: bytes, as: UTF8.self).contains(privateValue))
                }
                reply = #"{"choices":[{"message":{"content":"模拟汇总"}}],"model":"actual/test:free"}"#
            }
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Wallet-scoped answers and free routing")
struct AssistantTests {
    private func stubClient() -> OpenAICompatibleClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouterStub.self]
        return OpenAICompatibleClient(session: URLSession(configuration: config))
    }

    private var ledger: PickBankLedgerSnapshot {
        .init(transactions: [
            .init(id: "ledger-id", amountCents: 1234, type: .expense, categoryNameSnapshot: "餐饮",
                  walletId: "primary", note: "private-note", rawInput: "private-input"),
            .init(amountCents: 98765, type: .expense, categoryNameSnapshot: "other-category", walletId: "other-wallet")
        ])
    }

    @Test func modelListAndEndpointPolicy() async throws {
        let models = try await stubClient().freeModels()
        #expect(models == ["openrouter/free","a/valid:free"])
        let alias = try AiEndpoint(baseUrl: "https://OPENROUTER.AI:443/", modelId: "")
        #expect(alias == AppPreferences().aiEndpoint)
        for invalid in ["http://openrouter.ai", "https://openrouter.ai:8888", "https://u@openrouter.ai", "https://api.openrouter.ai", "https://fake.test", "https://openrouter.ai/?url=bad"] {
            #expect(throws: AiClientError.self) {
                _ = try AiEndpoint(baseUrl: invalid, modelId: "openrouter/free", provider: "OpenRouter")
            }
        }
        for invalid in ["openrouter/auto", "a/b", "a/b:free,more", "a/b:free:online", "a/paid:FREE"] {
            #expect(throws: AiClientError.self) { _ = try AiEndpoint(baseUrl: AiEndpoint.router, modelId: invalid) }
        }
    }

    @Test func onlyAggregatesLeaveSelectedWallet() async throws {
        let secrets = InMemorySecretStore()
        let assistant = LedgerAssistant(secrets: secrets, client: stubClient())
        let snapshot = ledger
        let endpoint = try #require(snapshot.preferences.aiEndpoint)
        try assistant.credentials.authorize(endpoint, key: "simulated-ok", enabled: true, forget: false)
        for question in ["本月支出", nil] {
            let result = try await assistant.answer(question: question, snapshot: snapshot, walletID: "primary", online: true)
            #expect(result.source == .online("actual/test:free"))
            #expect(result.transactions.map(\.id) == ["ledger-id"])
            #expect(result.expenses == 1234)
            #expect(result.text == "模拟汇总")
        }
        let miss = try await assistant.answer(question: "「不存在」", snapshot: snapshot, walletID: "primary", online: true)
        #expect(miss.source == .noMatches)
        let local = try await assistant.answer(question: "本月支出", snapshot: snapshot, walletID: "primary", online: false)
        #expect(local.source == .device)
        #expect(!local.text.contains("987.65"))
        try assistant.credentials.authorize(endpoint, key: "simulated-limit", enabled: true, forget: false)
        let limited = try await assistant.answer(question: "本月支出", snapshot: snapshot, walletID: "primary", online: true)
        #expect(limited.source == .fallback(.httpError(429)))
        #expect(limited.text == local.text)
    }

    @Test func secretsAndAuthorizationStayOnDevice() throws {
        let store = InMemorySecretStore()
        let access = AiCredentials(secrets: store)
        let router = try #require(ledger.preferences.aiEndpoint)
        let other = try AiEndpoint(baseUrl: "https://example.invalid", modelId: "model")
        let changed = try AiEndpoint(baseUrl: AiEndpoint.router, modelId: "a/test:free")
        try store.saveSecret("from-old-version", account: "ai_api_key")
        #expect(!access.canAdoptLegacyKey(for: router))
        #expect(!access.canAdoptLegacyKey(for: other))
        #expect(!access.isEnabled(router))
        try access.authorize(router, key: "unique-placeholder", enabled: true, forget: false)
        #expect(!access.isEnabled(other))
        #expect(access.key(for: other).isEmpty)
        #expect(!access.isEnabled(changed))
        #expect(access.isEnabled(router))
        let archive = try ArchiveCodec.encodeLosslessJSON(snapshot: ledger)
        #expect(!String(decoding: archive, as: UTF8.self).contains("unique-placeholder"))
        try access.disable()
        #expect(!access.isEnabled(router))
        #expect(access.hasKey(router))
        try access.authorize(router, key: "", enabled: false, forget: true)
        #expect(!access.hasKey(router))
    }

    @MainActor @Test func changingAccountInvalidatesAnswer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppViewModel(directory: directory, secrets: InMemorySecretStore(), client: stubClient(), autoStart: false)
        model.snapshot = ledger
        model.selectedWalletFilterId = "primary"
        model.analyze(monthly: true)
        for _ in 0..<100 where model.isAiLoading { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.answer?.expenses == 1234)
        model.selectedWalletFilterId = "other-wallet"
        #expect(model.answer == nil)
        model.analyze(monthly: true)
        model.selectedWalletFilterId = nil
        await Task.yield()
        #expect(model.answer == nil)
        #expect(!model.isAiLoading)
    }
}
