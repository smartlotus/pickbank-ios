import Foundation

public enum AppThemeMode: String, Codable, Sendable, CaseIterable, Hashable {
    case classic = "CLASSIC"
    case hermes = "HERMES"

    public var zhLabel: String {
        switch self {
        case .classic: return "经典暖黑"
        case .hermes: return "Hermes 皇室蓝"
        }
    }

    public var enLabel: String {
        switch self {
        case .classic: return "Classic Warm Dark"
        case .hermes: return "Hermes Royal Blue"
        }
    }
}

public enum AppLanguage: String, Codable, Sendable, CaseIterable, Hashable {
    case zhHans = "zh"
    case en = "en"
}

public struct AiModelPreset: Identifiable, Codable, Sendable, Hashable {
    public var id: String { name }
    public var name: String
    public var baseUrl: String
    public var defaultModel: String

    public init(name: String, baseUrl: String, defaultModel: String) {
        self.name = name
        self.baseUrl = baseUrl
        self.defaultModel = defaultModel
    }

    public static let builtInPresets: [AiModelPreset] = [
        AiModelPreset(name: "OpenRouter", baseUrl: "https://openrouter.ai/api/v1", defaultModel: "openrouter/free"),
        AiModelPreset(name: "DeepSeek", baseUrl: "https://api.deepseek.com", defaultModel: "deepseek-chat"),
        AiModelPreset(name: "OpenAI", baseUrl: "https://api.openai.com", defaultModel: "gpt-4o-mini"),
        AiModelPreset(name: "Kimi (Moonshot)", baseUrl: "https://api.moonshot.cn", defaultModel: "moonshot-v1-8k"),
        AiModelPreset(name: "通义千问 (DashScope)", baseUrl: "https://dashscope.aliyuncs.com/compatible-mode", defaultModel: "qwen-plus"),
        AiModelPreset(name: "智谱 AI", baseUrl: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "glm-4-flash")
    ]
}

public struct AiPromptPreset: Identifiable, Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var prompt: String
    public var builtIn: Bool

    public init(id: String = UUID().uuidString, name: String, prompt: String, builtIn: Bool = false) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.builtIn = builtIn
    }

    public static let defaultPresets: [AiPromptPreset] = [
        AiPromptPreset(
            id: "default",
            name: "全景财务教练",
            prompt: "请基于我提供的统计周期收支总额和分类汇总，给出克制、具体、可执行的消费节奏建议和预算提醒。",
            builtIn: true
        ),
        AiPromptPreset(
            id: "saving",
            name: "极简攒钱体检",
            prompt: "请从分类汇总中找出最值得关注的一项，区分事实与假设，给出一个下周可尝试的省钱方法。",
            builtIn: true
        )
    ]
}

public struct AppPreferences: Codable, Sendable, Hashable {
    public var themeMode: AppThemeMode
    public var language: AppLanguage
    public var selectedAiProviderName: String
    public var customAiBaseUrl: String
    public var aiModelId: String
    public var selectedPromptPresetId: String
    public var promptPresets: [AiPromptPreset]
    public var lastSyncedSignature: String?
    /// Cardex presentation state contains only design IDs and is safe to sync/export.
    public var cardexFavoriteIds: [String]
    public var cardexSelectedId: String?

    private enum CodingKeys: String, CodingKey {
        case themeMode, language, selectedAiProviderName, customAiBaseUrl, aiModelId
        case selectedPromptPresetId, promptPresets, lastSyncedSignature
        case cardexFavoriteIds, cardexSelectedId
    }

    public init(
        themeMode: AppThemeMode = .classic,
        language: AppLanguage = .zhHans,
        selectedAiProviderName: String = "OpenRouter",
        customAiBaseUrl: String = "https://openrouter.ai/api/v1",
        aiModelId: String = "openrouter/free",
        selectedPromptPresetId: String = "default",
        promptPresets: [AiPromptPreset] = AiPromptPreset.defaultPresets,
        lastSyncedSignature: String? = nil,
        cardexFavoriteIds: [String] = [],
        cardexSelectedId: String? = nil
    ) {
        self.themeMode = themeMode; self.language = language
        self.selectedAiProviderName = selectedAiProviderName; self.customAiBaseUrl = customAiBaseUrl
        self.aiModelId = aiModelId; self.selectedPromptPresetId = selectedPromptPresetId
        self.promptPresets = promptPresets; self.lastSyncedSignature = lastSyncedSignature
        self.cardexFavoriteIds = cardexFavoriteIds; self.cardexSelectedId = cardexSelectedId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeMode = try c.decodeIfPresent(AppThemeMode.self, forKey: .themeMode) ?? .classic
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .zhHans
        selectedAiProviderName = try c.decodeIfPresent(String.self, forKey: .selectedAiProviderName) ?? "OpenRouter"
        customAiBaseUrl = try c.decodeIfPresent(String.self, forKey: .customAiBaseUrl) ?? "https://openrouter.ai/api/v1"
        aiModelId = try c.decodeIfPresent(String.self, forKey: .aiModelId) ?? "openrouter/free"
        selectedPromptPresetId = try c.decodeIfPresent(String.self, forKey: .selectedPromptPresetId) ?? "default"
        promptPresets = try c.decodeIfPresent([AiPromptPreset].self, forKey: .promptPresets) ?? AiPromptPreset.defaultPresets
        lastSyncedSignature = try c.decodeIfPresent(String.self, forKey: .lastSyncedSignature)
        cardexFavoriteIds = try c.decodeIfPresent([String].self, forKey: .cardexFavoriteIds) ?? []
        cardexSelectedId = try c.decodeIfPresent(String.self, forKey: .cardexSelectedId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(themeMode, forKey: .themeMode); try c.encode(language, forKey: .language)
        try c.encode(selectedAiProviderName, forKey: .selectedAiProviderName)
        try c.encode(customAiBaseUrl, forKey: .customAiBaseUrl); try c.encode(aiModelId, forKey: .aiModelId)
        try c.encode(selectedPromptPresetId, forKey: .selectedPromptPresetId)
        try c.encode(promptPresets, forKey: .promptPresets)
        // Preserve the v2 wire shape so legacy archive checksums continue to validate.
        try c.encodeIfPresent(lastSyncedSignature, forKey: .lastSyncedSignature)
        if !cardexFavoriteIds.isEmpty { try c.encode(cardexFavoriteIds, forKey: .cardexFavoriteIds) }
        try c.encodeIfPresent(cardexSelectedId, forKey: .cardexSelectedId)
    }
}
