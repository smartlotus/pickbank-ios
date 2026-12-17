import Foundation

/// A preview and the actual write use the same identity rules. Rebuild the plan
/// against the actor's latest snapshot at commit time, with no suspension point.
struct LedgerImportPlan {
    let snapshot: PickBankLedgerSnapshot
    let inserted: Int
    let skipped: Int
    let categoriesAdded: Int

    init(_ report: ImportPreviewReport, current: PickBankLedgerSnapshot, mode: ImportExecutionMode) {
        let replace = mode == .cleanReplace
        if replace && report.isNativeArchive {
            snapshot = PickBankLedgerSnapshot(categories: report.incomingCategories,
                                              wallets: report.incomingWallets, tags: report.incomingTags,
                                              transactions: report.incomingTransactions, budgets: report.incomingBudgets,
                                              categoryLimits: report.incomingCategoryLimits, recurringRules: report.incomingRecurringRules,
                                              petState: report.incomingPetState ?? PetStateBundle(),
                                              preferences: report.incomingPreferences ?? AppPreferences())
            inserted = report.incomingTransactions.count
            categoriesAdded = report.incomingCategories.count
            skipped = 0
            return
        }
        // A spreadsheet only owns the transaction stream. Keep settings, wallet
        // artwork, tags, limits, recurring rules and the companion module.
        var merged = current
        if replace { merged.transactions.removeAll() }
        var walletMap = [String: String]()
        var linked = Set(current.wallets.compactMap(\.cardDesignId))
        for var wallet in report.incomingWallets {
            if let design = wallet.cardDesignId, linked.contains(design) { wallet.cardDesignId = nil }
            let exact = merged.wallets.firstIndex { $0.id == wallet.id }
            let names = merged.wallets.indices.filter { merged.wallets[$0].name.caseInsensitiveCompare(wallet.name) == .orderedSame }
            // Different native UUIDs can intentionally have identical display names.
            if let i = exact ?? (!report.isNativeArchive && names.count == 1 ? names.first : nil) {
                walletMap[wallet.id] = merged.wallets[i].id
                if merged.wallets[i].cardDesignId == nil, let design = wallet.cardDesignId {
                    merged.wallets[i].cardDesignId = design
                    linked.insert(design)
                }
            } else {
                wallet.isDefault = !merged.wallets.contains(where: \.isDefault) && (wallet.isDefault || merged.wallets.isEmpty)
                wallet.sortOrder = merged.wallets.count
                if let design = wallet.cardDesignId { linked.insert(design) }
                merged.wallets.append(wallet)
                walletMap[wallet.id] = wallet.id
            }
        }
        var tagMap = [String: String]()
        for var tag in report.incomingTags {
            let original = tag.id
            if let hit = merged.tags.first(where: { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame }) {
                tagMap[original] = hit.id
            } else {
                if merged.tags.contains(where: { $0.id == original }) { tag.id = UUID().uuidString }
                merged.tags.append(tag)
                tagMap[original] = tag.id
            }
        }
        var categoryMap = [String: String]()
        var byName = Dictionary(merged.categories.map { ("\($0.type.rawValue):\($0.name.lowercased())", $0.id) },
                                uniquingKeysWith: { first, _ in first })
        var currentIDs = Set(merged.categories.map(\.id))
        for var category in report.incomingCategories {
            let original = category.id
            let name = "\(category.type.rawValue):\(category.name.lowercased())"
            if currentIDs.contains(original), report.isNativeArchive {
                categoryMap[original] = original
            } else if let hit = byName[name] { categoryMap[original] = hit }
            else {
                if currentIDs.contains(original) { category.id = UUID().uuidString }
                category.sortOrder = merged.categories.count
                merged.categories.append(category)
                currentIDs.insert(category.id)
                byName[name] = category.id
                categoryMap[original] = category.id
            }
        }
        var seenIDs = Set(merged.transactions.map(\.id))
        // Native archives preserve transaction IDs. Two equal purchases can share a minute.
        let oldPrints: Set<String> = report.isNativeArchive ? [] : Set(merged.transactions.map(UniversalImporter.fingerprint))
        var skippedCount = 0
        for var row in report.incomingTransactions {
            row.walletId = row.walletId.map { walletMap[$0] ?? $0 }
            if !replace && (seenIDs.contains(row.id) || oldPrints.contains(UniversalImporter.fingerprint(for: row))) {
                skippedCount += 1
                continue
            }
            seenIDs.insert(row.id)
            row.tagIds = row.tagIds.compactMap { tagMap[$0] }
            if let id = row.categoryId, let mapped = categoryMap[id] { row.categoryId = mapped }
            else if !row.categoryNameSnapshot.isEmpty && row.categoryNameSnapshot != "未分类" {
                let kind: CategoryKind = row.type == .income ? .income : .expense
                let name = "\(kind.rawValue):\(row.categoryNameSnapshot.lowercased())"
                if byName[name] == nil {
                    let category = CategoryRecord(name: row.categoryNameSnapshot, icon: "bookmark.fill",
                                                  type: kind, sortOrder: merged.categories.count)
                    merged.categories.append(category)
                    byName[name] = category.id
                }
                row.categoryId = byName[name]
            } else { row.categoryId = nil }
            merged.transactions.append(row)
        }
        for var rule in report.incomingRecurringRules where !merged.recurringRules.contains(where: { $0.id == rule.id }) {
            rule.categoryId = rule.categoryId.flatMap { categoryMap[$0] }
            rule.walletId = rule.walletId.map { walletMap[$0] ?? $0 }
            merged.recurringRules.append(rule)
        }
        for var limit in report.incomingCategoryLimits {
            guard let id = categoryMap[limit.categoryId], !merged.categoryLimits.contains(where: { $0.categoryId == id }) else { continue }
            limit.categoryId = id
            merged.categoryLimits.append(limit)
        }
        for var budget in report.incomingBudgets where !merged.budgets.contains(where: { $0.id == budget.id }) {
            if let old = budget.categoryId {
                guard let id = categoryMap[old] else { continue }
                budget.categoryId = id
            }
            merged.budgets.append(budget)
        }
        if let preferences = report.incomingPreferences {
            var seen = Set(merged.preferences.cardexFavoriteIds)
            for id in preferences.cardexFavoriteIds where seen.insert(id).inserted {
                merged.preferences.cardexFavoriteIds.append(id)
            }
            if merged.preferences.cardexSelectedId == nil { merged.preferences.cardexSelectedId = preferences.cardexSelectedId }
        }
        snapshot = merged
        skipped = skippedCount
        inserted = report.incomingTransactions.count - skippedCount
        categoriesAdded = merged.categories.count - current.categories.count
    }
}

public extension ImportPreviewReport {
    var isNativeArchive: Bool { detectedFormat == .pickbankArchiveV2 || detectedFormat == .pickbankEncrypted }
}

extension PickBankStore {
    func commitImport(_ report: ImportPreviewReport, mode: ImportExecutionMode, safety: BackupSnapshotMetadata?) throws -> ImportExecutionResult {
        let current = try loadSnapshot()
        let plan = LedgerImportPlan(report, current: current, mode: mode)
        if plan.snapshot != current { try replaceAll(with: plan.snapshot) }
        return ImportExecutionResult(importedTransactions: plan.inserted, skippedDuplicates: plan.skipped,
                                     importedCategories: plan.categoriesAdded, restoredPetModule: mode == .cleanReplace && report.isNativeArchive,
                                     safetySnapshotMetadata: safety)
    }
}
