import Foundation
import SQLite3
import Testing
@testable import PickBankCore
import PickBankUI

@Suite("Cardex, wallet and archive integration")
struct IntegrationTests {
    private func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test func bundledCatalogAndPaging() throws {
        let catalog = try #require(CardexCatalogStore.loadCatalog())
        let all = catalog.matches(.init())
        #expect(all.count == (CardexCatalogStore.hasFullLibrary ? 10_400 : 8))
        #expect(Set(all).count == catalog.cards.count)
        let next = CardexPaging.destination(index: 5, count: all.count, translation: -55, predicted: -110)
        #expect(next == 6)
        #expect(CardexPaging.window(index: next, count: all.count).contains(next))
        #expect(CardexPaging.destination(index: 0, count: 6, translation: 500, predicted: 960) == 0)
        #expect(CardexPaging.destination(index: 5, count: 6, translation: -500, predicted: -960) == 5)
        let id = catalog.cards[all[next]].id
        #expect(catalog.position(of: id, in: all) == next)
        #expect(catalog.matches(.init(scope: .favorites, favoriteIDs: ["missing", id])) == [all[next]])
        #expect(catalog.matches(.init(scope: .bound, walletIDs: [id])) == [all[next]])
        #expect(!catalog.matches(.init(scope: .portrait)).isEmpty)
        #expect(!catalog.matches(.init(scope: .metal)).isEmpty)
        if CardexCatalogStore.hasFullLibrary {
            #expect(catalog.exhibits.count == 9)
            #expect(catalog.networks.count == 14)
            #expect(!catalog.matches(.init(search: "amex 白金", region: "US")).isEmpty)
            for path in Set(catalog.cards.flatMap { [$0.art, $0.plate, $0.reverse].compactMap { $0 } }) {
                #expect(CardexCatalogStore.resource(path) != nil)
            }
        }
    }

    @Test func moveCardWithoutMovingLedgerAndRestore() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        let scheduler = AutoBackupScheduler(store: store, secrets: InMemorySecretStore())
        try await store.setCardDesign("demo", walletID: "wallet-wechat")
        try await store.editPreferences { $0.cardexFavoriteIds = ["demo"] }
        _ = try await store.insertTransaction(.init(amountCents: 950, type: .expense, walletId: "wallet-wechat"))
        let saved = try await scheduler.createSnapshot(trigger: .manual)
        try await store.setCardDesign("demo", walletID: "new", newWalletName: "差旅")
        let moved = try await store.loadSnapshot()
        #expect(moved.wallets.filter { $0.cardDesignId == "demo" }.map(\.id) == ["new"])
        #expect(moved.transactions.first?.walletId == "wallet-wechat")
        try await store.setCardDesign(nil, walletID: "new")
        let current = try await store.loadSnapshot()
        #expect(current.wallets.allSatisfy { $0.cardDesignId == nil })
        _ = try await scheduler.restoreSnapshot(id: saved.id)
        let restored = try await store.loadSnapshot()
        #expect(restored.preferences.cardexFavoriteIds == ["demo"])
        #expect(restored.wallets.first { $0.cardDesignId == "demo" }?.id == "wallet-wechat")
        #expect(restored.transactions == moved.transactions)
    }

    @Test func independentPurchasesAndLocalBindingSurviveMerge() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        try await store.setCardDesign("design", walletID: "wallet-bank")
        let row = try await store.insertTransaction(.init(id: "one", amountCents: 500, type: .expense, walletId: "wallet-bank"))
        let local = try await store.loadSnapshot()
        var incoming = local
        var second = row
        second.id = "two"
        incoming.transactions.append(second)
        for i in incoming.wallets.indices {
            incoming.wallets[i].cardDesignId = incoming.wallets[i].id == "wallet-cash" ? "design" : nil
        }
        incoming.preferences.cardexFavoriteIds = ["saved"]
        let data = try ArchiveCodec.encodeLosslessJSON(snapshot: incoming)
        let report = try UniversalImporter.inspectAndPreview(data: data, fileName: "ledger.json", existingSnapshot: local)
        #expect(report.netNewCount == 1)
        let first = try await UniversalImporter.applyImport(report: report, mode: .smartMerge, store: store)
        #expect(first.importedTransactions == 1)
        let repeatImport = try await UniversalImporter.applyImport(report: report, mode: .smartMerge, store: store)
        #expect(repeatImport.importedTransactions == 0)
        let after = try await store.loadSnapshot()
        #expect(after.wallets.filter { $0.cardDesignId == "design" }.map(\.id) == ["wallet-bank"])
        #expect(after.transactions.count == 2)
        #expect(after.preferences.cardexFavoriteIds == ["saved"])
    }

    @Test func preCardexArchiveRetainsChecksumAndRestores() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        let url = try #require(Bundle.module.url(forResource: "Fixtures/pre-cardex-v2", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let before = try await store.loadSnapshot()
        let report = try UniversalImporter.inspectAndPreview(data: data, fileName: "old.json", existingSnapshot: before)
        #expect(report.checksumVerified)
        _ = try await UniversalImporter.applyImport(report: report, mode: .cleanReplace, store: store)
        let after = try await store.loadSnapshot()
        #expect(after.transactions.first?.amountCents == 1365)
        #expect(after.wallets.first?.cardDesignId == nil)
        #expect(after.preferences.cardexFavoriteIds.isEmpty)
        #expect(after.preferences.selectedAiProviderName == "DeepSeek")
        let modified = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "1365", with: "9999")
        let bad = try UniversalImporter.inspectAndPreview(data: Data(modified.utf8), fileName: "bad.json", existingSnapshot: after)
        #expect(!bad.checksumVerified)
        await #expect(throws: Error.self) {
            _ = try await UniversalImporter.applyImport(report: bad, mode: .cleanReplace, store: store)
        }
        #expect(try await store.loadSnapshot() == after)
    }

    @Test func invalidAmountsAndEmptyFilesAreRejected() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        _ = try await store.insertTransaction(.init(amountCents: 1550, type: .expense))
        let before = try await store.loadSnapshot()
        for raw in [#"{"categories":[{"name":"Only"}]}"#, #"{"transactions":[{"amountCents":-9223372036854775808}]}"#,
                    #"{"transactions":[{"amount":1e90}]}"#] {
            #expect(throws: Error.self) {
                _ = try UniversalImporter.inspectAndPreview(data: Data(raw.utf8), fileName: "bad.json", existingSnapshot: before)
            }
        }
        let broken = PickBankLedgerSnapshot(recurringRules: [.init(amountCents: .min, type: .expense)])
        await #expect(throws: Error.self) { try await store.replaceAll(with: broken) }
        #expect(try await store.loadSnapshot() == before)
    }

    @Test func scheduleFailureRollsBackEntry() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        var db: OpaquePointer?
        let path = await store.databaseURL.path
        try #require(sqlite3_open(path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, "UPDATE kv_blobs SET json_value='?' WHERE key='backup_schedule'", nil, nil, nil) == SQLITE_OK)
        await #expect(throws: Error.self) {
            _ = try await store.insertTransaction(.init(amountCents: 100, type: .expense))
        }
        #expect(try await store.loadSnapshot().transactions.isEmpty)
    }

    @Test func existingWalletTableMigratesInPlace() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("sum_ledger.db").path
        var db: OpaquePointer?
        try #require(sqlite3_open(dbPath, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE wallets(id TEXT PRIMARY KEY, name TEXT NOT NULL, icon TEXT NOT NULL,
            initial_balance_cents INTEGER NOT NULL, is_default INTEGER NOT NULL, sort_order INTEGER NOT NULL);
        INSERT INTO wallets VALUES ('existing','原账户','banknote',31800,1,0);
        """
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        try #require(result == SQLITE_OK)
        let store = try PickBankStore(baseDirectory: dir)
        let migrated = try await store.loadSnapshot()
        #expect(migrated.wallets.first?.id == "existing")
        #expect(migrated.wallets.first?.initialBalanceCents == 31800)
        #expect(migrated.wallets.first?.cardDesignId == nil)
        try await store.setCardDesign("blue", walletID: "existing")
        let reopened = try PickBankStore(baseDirectory: dir)
        #expect(try await reopened.loadSnapshot().wallets.first?.cardDesignId == "blue")
    }

    @Test func safetySnapshotRequiresConfiguredEncryption() async throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PickBankStore(baseDirectory: dir)
        let secrets = InMemorySecretStore()
        let scheduler = AutoBackupScheduler(store: store, secrets: secrets)
        try await store.saveBackupSchedule(.init(encryptAutoBackups: true))
        await #expect(throws: Error.self) {
            _ = try await scheduler.createSnapshot(trigger: .preImport)
        }
        #expect(try await scheduler.listSnapshots().isEmpty)
        try secrets.saveSecret("test-snapshot-passphrase", account: "auto_backup_pwd")
        let safety = try await scheduler.createSnapshot(trigger: .preImport)
        #expect(safety.isEncrypted && safety.isPinned)
        let bytes = try await scheduler.readSnapshotBytes(id: safety.id).data
        let decoded = try ArchiveCodec.decodeEncryptedBackup(bytes, password: "test-snapshot-passphrase")
        #expect(decoded.checksumValid)
    }
}
