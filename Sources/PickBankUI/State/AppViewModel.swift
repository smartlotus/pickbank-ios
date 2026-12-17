import Foundation
import PickBankCore
import SwiftUI
import UniformTypeIdentifiers

public enum RootDestination: String, CaseIterable, Identifiable, Hashable {
    case home
    case summary
    case details
    case ai
    case cardex
    case categories
    case pet
    case dataCenter

    public var id: String { rawValue }

    public func title(language: AppLanguage) -> String {
        switch (self, language) {
        case (.home, .zhHans): return "记账"
        case (.home, .en): return "Records"
        case (.summary, .zhHans): return "总结"
        case (.summary, .en): return "Summary"
        case (.details, .zhHans): return "明细"
        case (.details, .en): return "Details"
        case (.ai, .zhHans): return "问账"
        case (.ai, .en): return "AI"
        case (.cardex, .zhHans): return "卡藏"
        case (.cardex, .en): return "Cardex"
        case (.categories, .zhHans): return "分类"
        case (.categories, .en): return "Categories"
        case (.pet, .zhHans): return "伙伴"
        case (.pet, .en): return "Pets"
        case (.dataCenter, .zhHans): return "数据"
        case (.dataCenter, .en): return "Vault"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .home: return "sparkles.rectangle.stack.fill"
        case .summary: return "chart.pie.fill"
        case .details: return "list.bullet.rectangle.portrait.fill"
        case .ai: return "brain.head.profile"
        case .cardex: return "rectangle.stack.fill"
        case .categories: return "square.grid.2x2.fill"
        case .pet: return "pawprint.fill"
        case .dataCenter: return "externaldrive.badge.checkmark"
        }
    }
}

public struct UndoToastState: Identifiable, Equatable {
    public let id = UUID()
    public let message: String
    public let deletedTransaction: TransactionRecord?
}

public struct ExportTransferItem: Identifiable {
    public let id = UUID()
    public let url: URL
    public let title: String
}

public struct PetMilestoneBanner: Identifiable, Equatable {
    public let key: String
    public let petId: String
    public let petName: String
    public let title: String
    public let detail: String
    public var id: String { key }
}

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var snapshot = PickBankLedgerSnapshot()
    @Published public var backupConfig = BackupScheduleConfig()
    @Published public var snapshotsList: [BackupSnapshotMetadata] = []
    @Published public var storageBreakdown = LocalStorageBreakdown(
        ledgerDatabaseBytes: 0,
        autoBackupsBytes: 0,
        manualAndSafetySnapshotsBytes: 0,
        customPetMediaBytes: 0,
        tempExportsBytes: 0
    )

    @Published public var selectedTab: RootDestination = .home
    @Published public var selectedWalletFilterId: String? {
        didSet {
            if oldValue != selectedWalletFilterId { clearAnswer() }
        }
    }
    @Published public private(set) var catalog: CardexCatalog?
    @Published public private(set) var cardexIsLoaded = false
    private var bootstrapping = false

    // Home NLP & Manual Entry
    @Published public var nlpInputText: String = ""
    @Published public var liveParsedPills: [ParsedLedgerEntry] = []
    @Published public var showManualSheet = false
    @Published public var editingTransaction: TransactionRecord? = nil
    @Published public var showBudgetSetup = false
    @Published public var showRecurringSetup = false
    @Published public var shouldFocusNlpBar = false

    // Summary State (v1.9.2 anchor reset contract)
    @Published public var summaryPeriod: SummaryTimePeriod = .month
    @Published public var summaryAnchorDate: Date = Date()
    @Published public var summaryCustomStart: Date = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    @Published public var summaryCustomEnd: Date = Date()
    @Published public var summaryTypeTab: TransactionType = .expense
    @Published public var selectedSummaryDayBucket: SummaryBucketPoint? = nil

    // AI State
    @Published public var aiQuestion = ""
    @Published public private(set) var answer: LedgerAnswer?
    @Published public private(set) var onlineEnabled = false
    @Published public private(set) var isAiLoading = false
    private var questionTask: Task<Void, Never>?

    // Pet State, Habitat & Encounter
    @Published public var selectedPetId: String? = nil
    @Published public var petVisualOverride: HabitatVisualPeriod? = nil
    @Published public var activeLivingEncounter: LivingEncounterEvent? = nil
    @Published public var isPetHabitatImmersiveHidden = false
    @Published public var petHeartBurstToken = 0
    @Published public var petManifest: PetAssetManifest? = nil
    @Published public var pendingMilestoneBanner: PetMilestoneBanner? = nil

    // Data Sovereignty & Export/Import
    @Published public var backupPasswordDraft: String = ""
    @Published public var pendingImportReport: ImportPreviewReport? = nil
    @Published public var pendingImportRawData: Data? = nil
    @Published public var pendingImportFileName: String = ""
    @Published public var importNeedsPasswordPrompt = false
    @Published public var importPasswordInput = ""
    @Published public var duplicateGroups: [DuplicateTransactionGroup] = []
    @Published public var lastIntegrityReport: IntegrityReport? = nil
    @Published public var exportShareItem: ExportTransferItem? = nil

    // Toast & Theme Transition
    @Published public var toast: UndoToastState? = nil
    @Published public var themeRevealTrigger = 0
    @Published public var isLoaded = false

    public let store: PickBankStore
    public let scheduler: AutoBackupScheduler
    private let secretStore: SecretStoring
    let assistant: LedgerAssistant
    private let nlpEngine = NlpParseEngine()

    public init(directory: URL? = nil, secrets: any SecretStoring = KeychainHelper(),
                client: OpenAICompatibleClient = OpenAICompatibleClient(), autoStart: Bool = true) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let baseDir = directory ?? docs.appendingPathComponent("PickBank", isDirectory: true)
        do {
            self.store = try PickBankStore(baseDirectory: baseDir)
        } catch {
            let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("PickBankFallback", isDirectory: true)
            self.store = try! PickBankStore(baseDirectory: fallback)
        }
        self.scheduler = AutoBackupScheduler(store: self.store, secrets: secrets)
        self.secretStore = secrets
        self.assistant = LedgerAssistant(secrets: secrets, client: client)
        self.petManifest = PickBankBundle.loadManifest()
        if autoStart { Task { await bootstrap() } }
    }

    public func bootstrap() async {
        guard !bootstrapping else { return }
        bootstrapping = true
        defer { bootstrapping = false }
        do {
            _ = try await store.processDueRecurringRules()
            _ = try await store.settleCompletedPetDays()
            await reloadAll()
            onlineEnabled = assistant.credentials.isEnabled(snapshot.preferences.aiEndpoint)
            backupPasswordDraft = secretStore.loadSecret(account: "auto_backup_pwd") ?? ""
            isLoaded = true
            if catalog == nil {
                catalog = await Task.detached(priority: .utility) { CardexCatalogStore.loadCatalog() }.value
                cardexIsLoaded = true
            }
            await triggerScheduledBackupIfDue(onBackground: false)
        } catch {
            showToast(message: "初始化失败：\(error.localizedDescription)")
        }
    }

    public func reloadAll() async {
        do {
            let snap = try await store.loadSnapshot()
            let cfg = try await store.loadBackupSchedule()
            let snaps = try await scheduler.listSnapshots()
            let breakdown = try await DataGovernanceService.computeStorageBreakdown(store: store, scheduler: scheduler)
            if let id = selectedWalletFilterId, !snap.wallets.contains(where: { $0.id == id }) {
                selectedWalletFilterId = nil
            }
            if snap.transactions != snapshot.transactions || snap.preferences.aiEndpoint != snapshot.preferences.aiEndpoint {
                clearAnswer()
            }
            self.snapshot = snap
            self.backupConfig = cfg
            self.snapshotsList = snaps
            self.storageBreakdown = breakdown
            if !snap.petState.settings.isEnabled && self.selectedTab == .pet {
                self.selectedTab = .home
                self.isPetHabitatImmersiveHidden = false
            }
            if self.selectedPetId == nil || !snap.petState.profiles.contains(where: { $0.id == self.selectedPetId }) {
                self.selectedPetId = activePets.first?.id ?? snap.petState.profiles.first?.id
            }
            refreshPendingMilestoneBanner()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    // MARK: - Derived Helpers

    public var visibleTabs: [RootDestination] {
        RootDestination.allCases.filter { tab in
            if tab == .pet {
                return snapshot.petState.settings.isEnabled
            }
            return true
        }
    }

    public var palette: SumPalette {
        SumPalette.palette(for: snapshot.preferences.themeMode)
    }

    public var language: AppLanguage {
        snapshot.preferences.language
    }

    public var categoriesById: [String: CategoryRecord] {
        Dictionary(uniqueKeysWithValues: snapshot.categories.map { ($0.id, $0) })
    }

    public var walletsById: [String: WalletAccount] {
        Dictionary(uniqueKeysWithValues: snapshot.wallets.map { ($0.id, $0) })
    }

    public var tagsById: [String: TagRecord] {
        Dictionary(uniqueKeysWithValues: snapshot.tags.map { ($0.id, $0) })
    }

    public var filteredTransactions: [TransactionRecord] {
        guard let wid = selectedWalletFilterId else { return snapshot.transactions }
        return snapshot.transactions.filter { $0.walletId == wid }
    }

    private func editPreferences(_ update: @Sendable (inout AppPreferences) -> Void) async {
        do { snapshot.preferences = try await store.editPreferences(update) }
        catch { showToast(message: error.localizedDescription) }
    }

    public func toggleCardexFavorite(_ card: CardexCard) async {
        await editPreferences { prefs in
            if prefs.cardexFavoriteIds.contains(card.id) {
                prefs.cardexFavoriteIds.removeAll { $0 == card.id }
            } else {
                prefs.cardexFavoriteIds.insert(card.id, at: 0)
            }
            prefs.cardexSelectedId = card.id
        }
    }

    public func selectCardex(_ card: CardexCard) async {
        guard snapshot.preferences.cardexSelectedId != card.id else { return }
        await editPreferences { $0.cardexSelectedId = card.id }
    }

    public func setDesign(_ card: CardexCard?, walletID: String, newName: String? = nil) async throws {
        snapshot.wallets = try await store.setCardDesign(card?.id, walletID: walletID, newWalletName: newName)
        if let card {
            selectedWalletFilterId = walletID
            await selectCardex(card)
        }
    }

    public func openWallet(_ id: String, ask: Bool) {
        guard snapshot.wallets.contains(where: { $0.id == id }) else { return }
        selectedWalletFilterId = id
        if ask {
            selectedTab = .ai
        } else {
            editingTransaction = nil
            showManualSheet = true
        }
    }

    public var currentMonthSummary: SummaryReport {
        SummaryAnalyticsEngine.buildReport(
            transactions: filteredTransactions,
            categoriesById: categoriesById,
            period: .month,
            anchorDate: Date()
        )
    }

    public var activeSummaryReport: SummaryReport {
        SummaryAnalyticsEngine.buildReport(
            transactions: filteredTransactions,
            categoriesById: categoriesById,
            period: summaryPeriod,
            anchorDate: summaryAnchorDate,
            customStart: summaryCustomStart,
            customEnd: summaryCustomEnd
        )
    }

    public var categoryLimitProgresses: [CategoryLimitProgress] {
        CategoryLimitEngine.computeProgresses(
            limits: snapshot.categoryLimits,
            categoriesById: categoriesById,
            transactions: filteredTransactions,
            monthAnchor: Date()
        )
    }

    public var activeBudgetStatus: (budget: BudgetRecord, spentCents: Int64, remainingCents: Int64, progress: Double)? {
        guard let budget = snapshot.budgets.first(where: { $0.categoryId == nil }) else { return nil }
        let start = budget.startMs ?? currentMonthSummary.rangeStartMs
        let end = budget.endMs ?? currentMonthSummary.rangeEndMs
        let spent = filteredTransactions
            .filter { $0.type == .expense && $0.createdAt >= start && $0.createdAt < end }
            .reduce(Int64(0)) { $0 + $1.amountCents }
        let rem = budget.amountCents - spent
        let prog = budget.amountCents > 0 ? Double(spent) / Double(budget.amountCents) : 0
        return (budget, spent, rem, max(0, prog))
    }

    public var last7DaysSparkline: [Double] {
        SummaryAnalyticsEngine.last7DaysExpenses(transactions: filteredTransactions).map { Double($0) / 100.0 }
    }

    public var activePets: [PetProfile] {
        let released = Set(snapshot.petState.releasedRecords.map(\.petId))
        let tlMap = Dictionary(uniqueKeysWithValues: snapshot.petState.timelines.map { ($0.petId, $0) })
        let todayKey = PickBankClock.dateKey()
        return snapshot.petState.profiles.filter { pet in
            if released.contains(pet.id) { return false }
            if let tl = tlMap[pet.id], PetLifecycleEngine.evaluate(timeline: tl, todayKey: todayKey).vitalState == .deceased {
                return false
            }
            return true
        }
    }

    public var memorialPets: [PetProfile] {
        let activeIds = Set(activePets.map(\.id))
        return snapshot.petState.profiles.filter { !activeIds.contains($0.id) }
    }

    // MARK: - Theme & Language

    public func toggleTheme() async {
        themeRevealTrigger += 1
        await editPreferences { $0.themeMode = $0.themeMode == .classic ? .hermes : .classic }
        if snapshot.petState.settings.behaviorPreferences.hapticsEnabled {
            Haptics.medium()
        }
    }

    public func setLanguage(_ lang: AppLanguage) async {
        await editPreferences { $0.language = lang }
        clearAnswer()
        Haptics.light()
    }

    // MARK: - Live NLP, Tags, Category Limits & Transactions

    public func updateNlpDraft(_ text: String) {
        nlpInputText = text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            liveParsedPills = []
        } else {
            liveParsedPills = nlpEngine.parseMany(trimmed, customCategories: snapshot.categories)
        }
    }

    public func submitNlpInput() async {
        let entries = nlpEngine.parseMany(nlpInputText, customCategories: snapshot.categories)
        guard !entries.isEmpty else {
            showToast(message: language == .zhHans ? "未识别到金额，例如：午饭 35 #工作，打车 18" : "No amount detected, e.g. Coffee 4.5 #work")
            return
        }
        var toInsert: [TransactionRecord] = []
        for item in entries {
            let targetKind: CategoryKind = item.type == .income ? .income : .expense
            let matchedCat = snapshot.categories.first { !$0.isArchived && $0.type == targetKind && $0.name == item.categoryName }
                ?? snapshot.categories.first { !$0.isArchived && $0.type == targetKind && $0.name.contains("其他") }
            let matchedWallet = item.walletName.flatMap { wn in
                snapshot.wallets.first { $0.name == wn }?.id
            } ?? selectedWalletFilterId ?? snapshot.wallets.first(where: \.isDefault)?.id
            let tagIds = (try? await store.ensureTags(names: item.tagNames)) ?? []

            toInsert.append(TransactionRecord(
                amountCents: item.amountCents,
                type: item.type,
                categoryId: matchedCat?.id,
                categoryNameSnapshot: matchedCat?.name ?? item.categoryName,
                walletId: matchedWallet,
                note: item.note,
                rawInput: item.rawInput,
                tagIds: tagIds,
                createdAt: item.createdAt,
                updatedAt: PickBankClock.nowMs()
            ))
        }
        do {
            _ = try await store.insertTransactions(toInsert)
            nlpInputText = ""
            liveParsedPills = []
            Haptics.success()
            let total = toInsert.reduce(Int64(0)) { $0 + $1.amountCents }
            showToast(message: "已记录 \(toInsert.count) 笔 · \(MoneyFormatter.formatYuan(cents: total))")
            maybeTriggerPetEncounter(strength: toInsert.count > 1 ? 0.42 : 0.24)
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func saveManualTransaction(
        existingId: String?,
        amountCents: Int64,
        type: TransactionType,
        categoryId: String?,
        walletId: String?,
        note: String?,
        tagIds: [String] = [],
        date: Date
    ) async {
        let ms = PickBankClock.ms(from: date)
        let catName = categoryId.flatMap { categoriesById[$0]?.name } ?? "未分类"
        let record = TransactionRecord(
            id: existingId ?? UUID().uuidString,
            amountCents: amountCents,
            type: type,
            categoryId: categoryId,
            categoryNameSnapshot: catName,
            walletId: walletId ?? snapshot.wallets.first(where: \.isDefault)?.id,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? note : nil,
            rawInput: existingId == nil ? "手动录入" : nil,
            tagIds: tagIds,
            createdAt: ms,
            updatedAt: PickBankClock.nowMs()
        )
        do {
            _ = try await store.insertTransaction(record)
            Haptics.success()
            showManualSheet = false
            editingTransaction = nil
            await reloadAll()
            maybeTriggerPetEncounter(strength: 0.24)
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func setCategoryMonthlyLimit(categoryId: String, cents: Int64?) async {
        do {
            try await store.setCategoryMonthlyLimit(categoryId: categoryId, monthlyLimitCents: cents)
            Haptics.success()
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func deleteTransaction(_ tx: TransactionRecord) async {
        do {
            try await store.deleteTransaction(id: tx.id)
            Haptics.warning()
            await reloadAll()
            toast = UndoToastState(
                message: "已删除 \(tx.categoryNameSnapshot) \(MoneyFormatter.formatYuan(cents: tx.amountCents))",
                deletedTransaction: tx
            )
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func undoDelete(_ tx: TransactionRecord) async {
        _ = try? await store.insertTransaction(tx)
        toast = nil
        Haptics.success()
        await reloadAll()
    }

    public func duplicateTransaction(_ tx: TransactionRecord) async {
        var copy = tx
        copy.id = UUID().uuidString
        copy.createdAt = PickBankClock.nowMs()
        copy.updatedAt = copy.createdAt
        copy.rawInput = "复制记录"
        _ = try? await store.insertTransaction(copy)
        Haptics.light()
        showToast(message: "已复制一笔：\(tx.categoryNameSnapshot)")
        await reloadAll()
    }

    // MARK: - Summary Period Selection

    public func selectSummaryPeriod(_ period: SummaryTimePeriod) {
        summaryPeriod = period
        summaryAnchorDate = Date()
        Haptics.light()
    }

    public func shiftSummaryAnchor(direction: Int) {
        summaryAnchorDate = SummaryAnalyticsEngine.shiftAnchor(summaryAnchorDate, period: summaryPeriod, direction: direction)
        Haptics.light()
    }

    // MARK: - Budgets

    public func saveBudget(amountCents: Int64, period: BudgetPeriodType, customStart: Date?, customEnd: Date?) async {
        let now = Date()
        let cal = Calendar.current
        let start = customStart ?? cal.startOfDay(for: now)
        let end: Date
        switch period {
        case .nextDay, .daily:
            end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        case .nextWeek, .weekly:
            end = cal.date(byAdding: .day, value: 7, to: start) ?? start
        case .nextMonth, .monthly:
            end = cal.date(byAdding: .month, value: 1, to: start) ?? start
        default:
            end = max(start.addingTimeInterval(86_400), customEnd ?? start)
        }
        let sMs = PickBankClock.ms(from: start)
        let eMs = PickBankClock.ms(from: end)
        let budget = BudgetRecord(
            amountCents: amountCents,
            periodType: period,
            timeKey: "\(sMs)_\(eMs)",
            startMs: sMs,
            endMs: eMs
        )
        try? await store.upsertBudget(budget)
        showBudgetSetup = false
        Haptics.success()
        await reloadAll()
    }

    // MARK: - AI Assistant & Prompt Presets

    public func saveAiConfig(providerName: String, baseUrl: String, modelId: String,
                             apiKey: String, enabled: Bool, forget: Bool) async throws {
        let endpoint = try AiEndpoint(baseUrl: baseUrl, modelId: modelId, provider: providerName)
        try assistant.credentials.authorize(endpoint, key: apiKey, enabled: enabled, forget: forget)
        do {
            snapshot.preferences = try await store.editPreferences {
                $0.selectedAiProviderName = providerName
                $0.customAiBaseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                $0.aiModelId = endpoint.model
            }
            onlineEnabled = enabled
            clearAnswer()
        } catch {
            onlineEnabled = false
            try assistant.credentials.disable()
            throw error
        }
    }

    private func disableOnlineAccess() throws {
        clearAnswer()
        aiQuestion = ""
        onlineEnabled = false
        try assistant.credentials.disable()
    }

    public func clearAnswer() {
        questionTask?.cancel()
        questionTask = nil
        answer = nil
        isAiLoading = false
    }

    public func analyze(monthly: Bool = false) {
        let question = aiQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard monthly || !question.isEmpty else { return }
        clearAnswer()
        isAiLoading = true
        questionTask = Task { [assistant, snapshot, selectedWalletFilterId, onlineEnabled] in
            defer { if !Task.isCancelled { isAiLoading = false } }
            do {
                let reply = try await assistant.answer(question: monthly ? nil : question, snapshot: snapshot,
                                                       walletID: selectedWalletFilterId, online: onlineEnabled)
                try Task.checkCancellation()
                answer = reply
            } catch is CancellationError { }
            catch { if !Task.isCancelled { showToast(message: error.localizedDescription) } }
        }
    }

    public func selectPromptPreset(id: String) async {
        await editPreferences { $0.selectedPromptPresetId = id }
    }

    public func savePromptPreset(editingId: String?, name: String, prompt: String) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedPrompt.isEmpty else { return }
        await editPreferences { prefs in
            if let editingId, let idx = prefs.promptPresets.firstIndex(where: { $0.id == editingId }) {
                prefs.promptPresets[idx].name = trimmedName
                prefs.promptPresets[idx].prompt = trimmedPrompt
            } else {
                let item = AiPromptPreset(name: trimmedName, prompt: trimmedPrompt, builtIn: false)
                prefs.promptPresets.append(item)
                prefs.selectedPromptPresetId = item.id
            }
        }
    }

    public func deletePromptPreset(id: String) async {
        await editPreferences { prefs in
            guard let target = prefs.promptPresets.first(where: { $0.id == id }), !target.builtIn else { return }
            prefs.promptPresets.removeAll { $0.id == id }
            if prefs.selectedPromptPresetId == id {
                prefs.selectedPromptPresetId = prefs.promptPresets.first?.id ?? "default"
            }
        }
    }

    // MARK: - Pet Actions, Settings, Custom Pets, Milestones & Encounters

    public func setPetModuleEnabled(_ enabled: Bool) async {
        var ps = snapshot.petState
        ps.settings.isEnabled = enabled
        ps.settings.updatedAt = PickBankClock.nowMs()
        try? await store.savePetState(ps)
        if !enabled {
            isPetHabitatImmersiveHidden = false
            activeLivingEncounter = nil
            if selectedTab == .pet { selectedTab = .home }
        }
        await reloadAll()
        if enabled { selectedTab = .pet }
    }

    public func updatePetSettings(_ mutate: (inout PetModuleSettings) -> Void) async {
        var ps = snapshot.petState
        mutate(&ps.settings)
        ps.settings.updatedAt = PickBankClock.nowMs()
        try? await store.savePetState(ps)
        await reloadAll()
    }

    public func adoptBuiltInPet(species: PetSpecies, name: String) async {
        do {
            let created = try await store.adoptPet(species: species.rawValue, name: name)
            selectedPetId = created.id
            Haptics.success()
            showToast(message: "欢迎「\(created.name)」入住拾念家园！")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func adoptCustomPet(definitionId: String, name: String) async {
        do {
            let speciesStr = PetSpecies.customSpeciesString(definitionId: definitionId)
            let created = try await store.adoptPet(species: speciesStr, name: name)
            selectedPetId = created.id
            Haptics.success()
            showToast(message: "欢迎自定义伙伴「\(created.name)」入住拾念家园！")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func renamePet(id: String, newName: String) async {
        do {
            try await store.renamePet(id: id, newName: newName)
            Haptics.success()
            showToast(message: "已更名为「\(newName.trimmingCharacters(in: .whitespacesAndNewlines))」")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func deleteCustomPetDefinition(id: String) async {
        do {
            try await store.deleteCustomPetDefinition(id: id)
            Haptics.warning()
            showToast(message: "已删除自定义伙伴模板")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func customPetMediaURL(definitionId: String, fileName: String) -> URL {
        store.customPetsDirectory
            .appendingPathComponent(definitionId, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    public func saveCustomPetDefinition(
        _ definition: CustomPetDefinition,
        copiedFiles: [(sourceURL: URL, targetFileName: String)] = []
    ) async {
        let errs = definition.validationErrors()
        if let firstErr = errs.first {
            showToast(message: firstErr)
            return
        }
        let dir = store.customPetsDirectory.appendingPathComponent(definition.id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for item in copiedFiles {
                let accessed = item.sourceURL.startAccessingSecurityScopedResource()
                defer { if accessed { item.sourceURL.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: item.sourceURL)
                try data.write(to: dir.appendingPathComponent(item.targetFileName), options: .atomic)
            }
            var ps = snapshot.petState
            if let idx = ps.customPets.firstIndex(where: { $0.id == definition.id }) {
                ps.customPets[idx] = definition
            } else {
                ps.customPets.append(definition)
            }
            try await store.savePetState(ps)
            Haptics.success()
            showToast(message: "已保存自定义伙伴模板「\(definition.name)」")
            await reloadAll()
        } catch {
            showToast(message: "保存自定义伙伴失败：\(error.localizedDescription)")
        }
    }

    public func feedPet(id: String, energy: Int) async {
        let accepted = (try? await store.feedPet(id: id, requestedEnergy: energy)) ?? 0
        if accepted > 0 {
            Haptics.success()
            petHeartBurstToken += 1
            showToast(message: "已投喂 +\(accepted) ⚡ 能量")
            await reloadAll()
        } else {
            showToast(message: "能量不足或伙伴已吃饱")
        }
    }

    public func feedSelectedPet(energy: Int) async {
        guard let pid = selectedPetId else { return }
        await feedPet(id: pid, energy: energy)
    }

    public func interactPet(id: String) async {
        let gained = (try? await store.interactWithPet(id: id)) ?? false
        petHeartBurstToken += 1
        Haptics.light()
        if gained {
            showToast(message: "轻抚互动 · 好感 +1 ♥")
            await reloadAll()
        }
    }

    public func interactSelectedPet() async {
        guard let pid = selectedPetId else { return }
        await interactPet(id: pid)
    }

    public func releasePet(id: String) async {
        do {
            let record = try await store.releasePet(id: id)
            Haptics.medium()
            showToast(message: "已为「\(record.petName)」封存永久纪念档案")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func releaseSelectedPet() async {
        guard let pid = selectedPetId else { return }
        await releasePet(id: pid)
    }

    public func acknowledgePendingMilestone() async {
        guard let banner = pendingMilestoneBanner else { return }
        try? await store.acknowledgeMilestone(key: banner.key)
        pendingMilestoneBanner = nil
        await reloadAll()
    }

    private func refreshPendingMilestoneBanner() {
        let todayKey = PickBankClock.dateKey()
        let released = Set(snapshot.petState.releasedRecords.map(\.petId))
        let acked = Set(snapshot.petState.acknowledgedMilestones)
        for pet in snapshot.petState.profiles where !released.contains(pet.id) {
            guard let tl = snapshot.petState.timelines.first(where: { $0.petId == pet.id }) else { continue }
            let snap = PetLifecycleEngine.evaluate(timeline: tl, todayKey: todayKey)
            if snap.stage != .infant {
                let key = "\(pet.id)_\(snap.stage.rawValue)"
                if !acked.contains(key) {
                    pendingMilestoneBanner = PetMilestoneBanner(
                        key: key,
                        petId: pet.id,
                        petName: pet.name,
                        title: "「\(pet.name)」已步入\(snap.stage.zhLabel)",
                        detail: "真实日历已陪伴第 \(snap.ageDays) 天，家园像素形象已进化为\(snap.stage.zhLabel)姿态。"
                    )
                    return
                }
            }
            if snap.vitalState == .ill {
                let key = "\(pet.id)_ILL"
                if !acked.contains(key) {
                    pendingMilestoneBanner = PetMilestoneBanner(
                        key: key,
                        petId: pet.id,
                        petName: pet.name,
                        title: "「\(pet.name)」近期需要安静休养",
                        detail: "请记得守住日常预算为它补充能量，生病期间不能放生，请温柔陪伴它度过。"
                    )
                    return
                }
            }
            if snap.vitalState == .deceased {
                let key = "\(pet.id)_DECEASED"
                if !acked.contains(key) {
                    pendingMilestoneBanner = PetMilestoneBanner(
                        key: key,
                        petId: pet.id,
                        petName: pet.name,
                        title: "怀念「\(pet.name)」",
                        detail: "它走完了与你相伴的一生，已被安放在永久纪念档案，对应领养栏位已温和释放。"
                    )
                    return
                }
            }
        }
    }

    private func maybeTriggerPetEncounter(strength: Double) {
        let settings = snapshot.petState.settings
        guard settings.isEnabled,
              settings.globalEncountersEnabled,
              settings.animationsEnabled,
              selectedTab != .pet else { return }

        let hour = Calendar.current.component(.hour, from: Date())
        let phase = CircadianPhase.from(hour: hour)
        if settings.behaviorPreferences.quietAtNight && (phase == .night || phase == .lateNight) {
            return
        }

        let builtInActive = activePets.filter { $0.builtInSpecies != nil && $0.satiety > 0 }
        guard let lead = builtInActive.first else { return }
        let companion = settings.behaviorPreferences.dualEncounters
            ? builtInActive.dropFirst().first
            : nil

        if strength >= 0.24,
           let event = LivingEncounterEvent.make(pet: lead, companion: companion, satiety: lead.satiety) {
            activeLivingEncounter = event
        }
    }

    // MARK: - Data Sovereignty: Export, Import, Auto-Backup, External Folder & Governance

    public func prepareExport(kind: ExportFileKind, password: String? = nil) async {
        do {
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd"
            let nowStamp = df.string(from: Date())
            let data: Data
            let fileName: String
            switch kind {
            case .losslessJson:
                data = try ArchiveCodec.encodeLosslessJSON(snapshot: snapshot)
                fileName = "PickBank_Archive_\(nowStamp).pickbank.json"
            case .encryptedJson:
                let pwd = (password ?? backupPasswordDraft).trimmingCharacters(in: .whitespacesAndNewlines)
                data = try ArchiveCodec.encodeEncryptedBackup(snapshot: snapshot, password: pwd)
                fileName = "PickBank_Encrypted_\(nowStamp).pickbank.enc.json"
            case .csv:
                data = ArchiveCodec.exportCSV(snapshot: snapshot, language: language)
                fileName = "PickBank_Ledger_\(nowStamp).csv"
            case .xlsx:
                data = try ArchiveCodec.exportXLSX(snapshot: snapshot, language: language)
                fileName = "PickBank_Workbook_\(nowStamp).xlsx"
            }
            let outURL = store.tempExportsDirectory.appendingPathComponent(fileName)
            try data.write(to: outURL, options: .atomic)
            exportShareItem = ExportTransferItem(url: outURL, title: fileName)
            Haptics.success()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func handlePickedImportURL(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            pendingImportRawData = data
            pendingImportFileName = url.lastPathComponent
            await previewPendingImport(password: nil)
        } catch {
            showToast(message: "读取导入文件失败：\(error.localizedDescription)")
        }
    }

    public func previewPendingImport(password: String?) async {
        guard let data = pendingImportRawData else { return }
        do {
            let report = try UniversalImporter.inspectAndPreview(
                data: data,
                fileName: pendingImportFileName,
                password: password,
                existingSnapshot: snapshot
            )
            importNeedsPasswordPrompt = false
            pendingImportReport = report
        } catch UniversalImportError.requiresPassword {
            importNeedsPasswordPrompt = true
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func executePendingImport(mode: ImportExecutionMode) async {
        guard let report = pendingImportReport else { return }
        do {
            if mode == .cleanReplace && report.isNativeArchive { try disableOnlineAccess() }
            let result = try await UniversalImporter.applyImport(
                report: report,
                mode: mode,
                store: store,
                backupScheduler: scheduler
            )
            pendingImportReport = nil
            pendingImportRawData = nil
            importPasswordInput = ""
            Haptics.success()
            showToast(message: "导入完成：新增 \(result.importedTransactions) 笔，跳过重复 \(result.skippedDuplicates) 笔")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func createBackupNow(pin: Bool = false) async {
        do {
            let pwd = backupConfig.encryptAutoBackups ? backupPasswordDraft : nil
            let writer = buildExternalFolderWriter()
            let meta = try await scheduler.createSnapshot(trigger: .manual, password: pwd, pin: pin, externalWriter: writer)
            Haptics.success()
            showToast(message: "本地快照已保存：\(meta.fileName)")
            await reloadAll()
        } catch {
            showToast(message: error.localizedDescription)
        }
    }

    public func triggerScheduledBackupIfDue(onBackground: Bool) async {
        let writer = buildExternalFolderWriter()
        let pwd = backupConfig.encryptAutoBackups ? backupPasswordDraft : nil
        if let _ = try? await scheduler.runScheduledCheckIfDue(
            forceOnDirtyBackground: onBackground,
            password: pwd,
            externalWriter: writer
        ) {
            await reloadAll()
        }
    }

    public func setExternalBackupFolder(url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            #if os(iOS)
            let options: URL.BookmarkCreationOptions = .minimalBookmark
            #else
            let options: URL.BookmarkCreationOptions = .withSecurityScope
            #endif
            let bookmark = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
            var cfg = backupConfig
            cfg.externalFolderDisplayName = url.lastPathComponent
            cfg.externalFolderBookmarkBase64 = bookmark.base64EncodedString()
            try await store.saveBackupSchedule(cfg)
            await reloadAll()
            Haptics.success()
            showToast(message: "已绑定外部同步目录：\(url.lastPathComponent)")
        } catch {
            showToast(message: "绑定目录失败：\(error.localizedDescription)")
        }
    }

    public func saveBackupScheduleConfig(_ cfg: BackupScheduleConfig, autoBackupPassword: String) async {
        let trimmed = autoBackupPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            guard !cfg.encryptAutoBackups || !trimmed.isEmpty else {
                showToast(message: "请设置加密密码，原备份策略未更改")
                return
            }
            var updated = try await store.loadBackupSchedule()
            updated.frequency = cfg.frequency
            updated.preferredHour = cfg.preferredHour
            updated.maxRetainedAutoBackups = cfg.maxRetainedAutoBackups
            updated.encryptAutoBackups = cfg.encryptAutoBackups
            if cfg.encryptAutoBackups {
                try secretStore.saveSecret(trimmed, account: "auto_backup_pwd")
                backupPasswordDraft = trimmed
            }
            try await store.saveBackupSchedule(updated)
            try await scheduler.enforceRetentionPolicy(maxAutoBackups: updated.maxRetainedAutoBackups)
            await reloadAll()
            Haptics.success()
            showToast(message: "自动备份策略已更新")
        } catch { showToast(message: error.localizedDescription) }
    }

    private func buildExternalFolderWriter() -> ExternalFolderWriter? {
        guard let b64 = backupConfig.externalFolderBookmarkBase64,
              let data = Data(base64Encoded: b64) else { return nil }
        return ExternalFolderWriter { fileName, bytes in
            var isStale = false
            guard let folderUrl = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
                return false
            }
            let accessed = folderUrl.startAccessingSecurityScopedResource()
            defer { if accessed { folderUrl.stopAccessingSecurityScopedResource() } }
            let target = folderUrl.appendingPathComponent(fileName)
            try bytes.write(to: target, options: .atomic)
            return true
        }
    }

    public func runDuplicateScan() async {
        duplicateGroups = (try? await DataGovernanceService.scanDuplicates(store: store)) ?? []
        if duplicateGroups.isEmpty {
            showToast(message: "扫描完毕，未发现疑似重复账目")
        }
    }

    public func cleanAllDetectedDuplicates() async {
        let count = (try? await DataGovernanceService.removeDuplicateGroups(duplicateGroups, store: store, scheduler: scheduler)) ?? 0
        duplicateGroups = []
        Haptics.success()
        showToast(message: "已安全清理 \(count) 笔重复记录（已先生成防误删快照）")
        await reloadAll()
    }

    public func runIntegrityCheck() async {
        lastIntegrityReport = try? await DataGovernanceService.verifyAndRepairIntegrity(store: store)
        Haptics.success()
        await reloadAll()
    }

    public func seedDemoData() async {
        let count = (try? await DataGovernanceService.seedDemoLedger(store: store)) ?? 0
        Haptics.success()
        showToast(message: "已注入 \(count) 笔演示账单与示例伙伴")
        await reloadAll()
    }

    public func clearDemoData() async {
        let deleted = (try? await DataGovernanceService.executeBatchDelete(criteria: BatchDeleteCriteria(onlyDemo: true), store: store, scheduler: scheduler)) ?? 0
        Haptics.success()
        showToast(message: "已清理 \(deleted) 笔演示数据")
        await reloadAll()
    }

    public func restoreSnapshot(id: String) async {
        do {
            try disableOnlineAccess()
            _ = try await scheduler.restoreSnapshot(id: id, password: backupPasswordDraft)
            await reloadAll()
            Haptics.success()
            showToast(message: "已从快照恢复，在线问账需重新开启")
        } catch { showToast(message: error.localizedDescription) }
    }

    public func performFactoryReset() async {
        do {
            try disableOnlineAccess()
            _ = try await DataGovernanceService.factoryReset(store: store, scheduler: scheduler, createFinalBackup: true)
            Haptics.warning()
            await reloadAll()
            showToast(message: "已重置账本（重置前快照已保留在时光机）")
        } catch { showToast(message: error.localizedDescription) }
    }

    public func showToast(message: String) {
        toast = UndoToastState(message: message, deletedTransaction: nil)
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if self.toast?.message == message {
                self.toast = nil
            }
        }
    }
}

public enum ExportFileKind: String, CaseIterable, Identifiable {
    case losslessJson
    case encryptedJson
    case xlsx
    case csv

    public var id: String { rawValue }
}
