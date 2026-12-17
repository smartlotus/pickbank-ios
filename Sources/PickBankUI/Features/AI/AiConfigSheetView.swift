import PickBankCore
import SwiftUI

public struct AiConfigSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProviderName = ""
    @State private var baseUrl = ""
    @State private var modelId = ""
    @State private var apiKey = ""
    @State private var newPresetName = ""
    @State private var newPresetPrompt = ""
    @State private var editingPresetId: String? = nil

    @State private var enabled = false
    @State private var forget = false
    @State private var status = ""
    @State private var busy = false
    @State private var freeModels = [AiEndpoint.freeModel]
    @State private var confirmLegacy = false
    private let custom = "自定义"
    private var credentials: AiCredentials { viewModel.assistant.credentials }
    private var endpoint: AiEndpoint? {
        try? AiEndpoint(baseUrl: baseUrl, modelId: modelId, provider: selectedProviderName)
    }

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        let prefs = viewModel.snapshot.preferences
        _selectedProviderName = State(initialValue: AiModelPreset.builtInPresets.contains {
            $0.name == prefs.selectedAiProviderName && $0.baseUrl == prefs.customAiBaseUrl
        } ? prefs.selectedAiProviderName : "自定义")
        _baseUrl = State(initialValue: prefs.customAiBaseUrl)
        _modelId = State(initialValue: prefs.aiModelId)
        _enabled = State(initialValue: viewModel.onlineEnabled)
    }

    private func run(_ action: @escaping @MainActor () async throws -> String) {
        busy = true
        status = ""
        Task {
            defer { busy = false }
            do { status = try await action() }
            catch { status = error.localizedDescription }
        }
    }

    private var service: some View {
        Group {
            Section {
                Toggle("允许在线问账", isOn: $enabled).disabled(forget)
                Text("开启后，查询将发送问题、提示词、周期和分类汇总至所选服务。请勿在问题、分类或提示词中填写敏感信息。")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker("服务商", selection: $selectedProviderName) {
                    ForEach(AiModelPreset.builtInPresets) { item in Text(item.name).tag(item.name) }
                    Text(custom).tag(custom)
                }
                .onChange(of: selectedProviderName) { _, name in
                    let preset = AiModelPreset.builtInPresets.first { $0.name == name }
                    apiKey = ""; forget = false; enabled = false; status = ""
                    baseUrl = preset?.baseUrl ?? ""
                    modelId = preset?.defaultModel ?? ""
                }
                if selectedProviderName == custom {
                    TextField("HTTPS Base URL", text: $baseUrl).autocorrectionDisabled().pickbankNoAutocapitalization()
                        .onChange(of: baseUrl) { _, _ in apiKey = ""; enabled = false; forget = false; status = "" }
                } else { Text(baseUrl).font(.caption.monospaced()).foregroundStyle(.secondary) }
                TextField("Model ID", text: $modelId).autocorrectionDisabled().pickbankNoAutocapitalization()
                    .onChange(of: modelId) { _, _ in status = "" }
                if selectedProviderName == "OpenRouter" || endpoint?.isOpenRouter == true {
                    Menu("选择免费模型") {
                        ForEach(freeModels, id: \.self) { model in Button(model) { modelId = model } }
                    }
                    Button("刷新免费模型列表") {
                        run {
                            freeModels = try await viewModel.assistant.client.freeModels()
                            return "已获取 \(freeModels.count - 1) 个免费模型，可使用 openrouter/free 自动选择。"
                        }
                    }
                    Text("仅限 openrouter/free 或以 :free 结尾的免费模型。无可用模型时改用本机分析。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("其他服务可能收费，请确认服务商和模型。").font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("问账方式") }

            Section("本机钥匙串") {
                let saved = endpoint.map { credentials.hasKey($0) } ?? false
                SecureField(saved ? "已保存，留空继续使用" : "API Key", text: $apiKey)
                    .disabled(forget).autocorrectionDisabled().pickbankNoAutocapitalization()
                if saved {
                    Toggle("保存时删除此地址的密钥", isOn: $forget)
                        .onChange(of: forget) { _, remove in if remove { enabled = false; apiKey = "" } }
                } else if let endpoint, credentials.canAdoptLegacyKey(for: endpoint) {
                    Button("迁移旧版密钥…") { confirmLegacy = true }
                        .confirmationDialog("仅当旧密钥属于 \(endpoint.url.host ?? "") 时才迁移。迁移立即生效。", isPresented: $confirmLegacy, titleVisibility: .visible) {
                            Button("确认迁移到此地址") {
                                run {
                                    try credentials.adoptLegacyKey(for: endpoint)
                                    return "密钥已迁移"
                                }
                            }
                        }
                }
                Button("测试连接（仅发送固定测试语）") {
                    run {
                        let destination = try AiEndpoint(baseUrl: baseUrl, modelId: modelId, provider: selectedProviderName)
                        let response = try await viewModel.assistant.client.complete(endpoint: destination,
                            apiKey: credentials.key(for: destination, draft: apiKey),
                            systemPrompt: "Connectivity test.", userPrompt: "Reply with OK.")
                        return "连接成功 · " + response.model
                    }
                }.disabled(forget)
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.footnote) }
            }
        }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("界面语言 (Language)") {
                    Picker("显示语言", selection: Binding(
                        get: { viewModel.language },
                        set: { lang in Task { await viewModel.setLanguage(lang) } }
                    )) {
                        Text("简体中文").tag(AppLanguage.zhHans)
                        Text("English").tag(AppLanguage.en)
                    }
                    .pickerStyle(.segmented)
                }

                service

                Section("AI 分析提示词预设") {
                    ForEach(viewModel.snapshot.preferences.promptPresets) { preset in
                        HStack {
                            Button {
                                Task { await viewModel.selectPromptPreset(id: preset.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(preset.name).fontWeight(.semibold).foregroundStyle(.primary)
                                        if preset.id == viewModel.snapshot.preferences.selectedPromptPresetId {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange)
                                        }
                                    }
                                    Text(preset.prompt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer()
                            if !preset.builtIn {
                                Button("编辑") {
                                    editingPresetId = preset.id
                                    newPresetName = preset.name
                                    newPresetPrompt = preset.prompt
                                }
                                .font(.caption)
                                Button(role: .destructive) {
                                    Task { await viewModel.deletePromptPreset(id: preset.id) }
                                } label: {
                                    Image(systemName: "trash").font(.caption)
                                }
                            }
                        }.buttonStyle(.borderless)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("新建/编辑预设名称", text: $newPresetName)
                        TextField("提示词内容（指导 AI 的分析角度）", text: $newPresetPrompt, axis: .vertical)
                            .lineLimit(2...4)
                        HStack {
                            Button(editingPresetId == nil ? "添加提示词预设" : "保存提示词修改") {
                                let eid = editingPresetId
                                let n = newPresetName
                                let p = newPresetPrompt
                                Task {
                                    await viewModel.savePromptPreset(editingId: eid, name: n, prompt: p)
                                    editingPresetId = nil
                                    newPresetName = ""
                                    newPresetPrompt = ""
                                }
                            }
                            .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newPresetPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if editingPresetId != nil {
                                Button("取消编辑") {
                                    editingPresetId = nil
                                    newPresetName = ""
                                    newPresetPrompt = ""
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("AI 与偏好设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        run {
                            try await viewModel.saveAiConfig(providerName: selectedProviderName, baseUrl: baseUrl,
                                modelId: modelId, apiKey: apiKey, enabled: enabled, forget: forget)
                            dismiss()
                            return ""
                        }
                    }.disabled(busy)
                }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
        }
    }
}
