import Foundation
import CryptoKit

public enum UniversalImportError: LocalizedError, Sendable {
    case unrecognizedFormat
    case requiresPassword
    case emptyRecords

    public var errorDescription: String? {
        switch self {
        case .unrecognizedFormat: return "无法识别的文件格式。支持 PickBank 备份 (.pickbank.json / .enc.json)、Android Pickbank 迁移包、Excel (.xlsx) 以及 微信/支付宝/通用 CSV 账单。"
        case .requiresPassword: return "该文件为加密备份，请输入密码以预览并导入。"
        case .emptyRecords: return "文件中没有检测到可导入的记账数据。"
        }
    }
}

public enum UniversalImporter {
    public static func inspectAndPreview(
        data: Data,
        fileName: String,
        password: String? = nil,
        existingSnapshot: PickBankLedgerSnapshot
    ) throws -> ImportPreviewReport {
        let lowerName = fileName.lowercased()

        // 1. ZIP / XLSX check (magic bytes PK\x03\x04)
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || lowerName.hasSuffix(".xlsx") {
            return try parseXlsxPreview(data: data, fileName: fileName, existing: existingSnapshot)
        }

        // 2. JSON formats (Archive v2, Encrypted Backup, Android Migration JSON)
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           text.first == "{" || text.first == "[" {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let format = obj["format"] as? String {
                if format == PickBankEncryptedBackup.formatIdentifier {
                    guard let pwd = password, !pwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw UniversalImportError.requiresPassword
                    }
                    let (archive, valid) = try ArchiveCodec.decodeEncryptedBackup(data, password: pwd)
                    return buildPreview(
                        sourceName: fileName,
                        format: .pickbankEncrypted,
                        checksumValid: valid,
                        snapshot: archive.payload,
                        existing: existingSnapshot
                    )
                }
                if format == PickBankArchiveV2.formatIdentifier {
                    let (archive, valid) = try ArchiveCodec.decodeLosslessJSON(data)
                    return buildPreview(
                        sourceName: fileName,
                        format: .pickbankArchiveV2,
                        checksumValid: valid,
                        snapshot: archive.payload,
                        existing: existingSnapshot
                    )
                }
            }
            guard let android = tryParseAndroidMigration(data: data), !android.transactions.isEmpty else {
                throw UniversalImportError.emptyRecords
            }
            try android.validateForStorage()
            return buildPreview(
                sourceName: fileName, format: .androidMigrationJson, checksumValid: true,
                snapshot: android, existing: existingSnapshot
            )
        }

        // 3. CSV / Tabular text (PickBank CSV, WeChat Pay CSV, Alipay CSV, Generic CSV)
        if let text = decodeTextAutoEncoding(data) {
            return try parseCsvPreview(text: text, fileName: fileName, existing: existingSnapshot)
        }

        throw UniversalImportError.unrecognizedFormat
    }

    public static func applyImport(
        report: ImportPreviewReport,
        mode: ImportExecutionMode,
        store: PickBankStore,
        backupScheduler: AutoBackupScheduler? = nil
    ) async throws -> ImportExecutionResult {
        if report.isNativeArchive && !report.checksumVerified { throw ArchiveCodecError.checksumMismatch }
        if !report.isNativeArchive && report.incomingTransactions.isEmpty { throw UniversalImportError.emptyRecords }
        let safety = try await backupScheduler?.createSnapshot(trigger: .preImport, pin: true)
        return try await store.commitImport(report, mode: mode, safety: safety)
    }

    // MARK: - Helpers

    public static func fingerprint(for tx: TransactionRecord) -> String {
        // Group timestamps to minute resolution so CSV / XLSX round-trips match cleanly
        let minuteBucket = tx.createdAt / 60_000
        let cleanNote = (tx.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(tx.type.rawValue)|\(tx.amountCents)|\(minuteBucket)|\(tx.categoryNameSnapshot)|\(tx.walletId ?? "")|\(cleanNote)"
    }

    private static func buildPreview(
        sourceName: String,
        format: ImportSourceFormat,
        checksumValid: Bool,
        snapshot: PickBankLedgerSnapshot,
        existing: PickBankLedgerSnapshot
    ) -> ImportPreviewReport {
        let native = format == .pickbankArchiveV2 || format == .pickbankEncrypted
        let warnings = native && !checksumValid ? ["文件校验失败，请选择未修改的完整备份。"] : []
        var report = ImportPreviewReport(
            sourceName: sourceName,
            detectedFormat: format,
            checksumVerified: native && checksumValid,
            incomingTransactions: snapshot.transactions,
            incomingCategories: snapshot.categories,
            incomingBudgets: snapshot.budgets,
            incomingCategoryLimits: snapshot.categoryLimits,
            incomingRecurringRules: snapshot.recurringRules,
            incomingWallets: snapshot.wallets,
            incomingTags: snapshot.tags,
            incomingPetState: native ? snapshot.petState : nil,
            incomingPreferences: native ? snapshot.preferences : nil,
            duplicateCount: 0,
            netNewCount: 0,
            warnings: warnings
        )
        let plan = LedgerImportPlan(report, current: existing, mode: .smartMerge)
        report.duplicateCount = plan.skipped
        report.netNewCount = plan.inserted
        return report
    }

    private static func tryParseAndroidMigration(data: Data) -> PickBankLedgerSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let container = (root["data"] as? [String: Any]) ?? root
        let rawCats = (container["categories"] as? [[String: Any]]) ?? []
        let rawTxs = (container["transactions"] as? [[String: Any]]) ?? []
        guard !rawCats.isEmpty || !rawTxs.isEmpty else { return nil }

        var catIdMap: [String: CategoryRecord] = [:]
        var categories: [CategoryRecord] = []
        for (idx, c) in rawCats.enumerated() {
            guard let name = c["name"] as? String else { continue }
            let srcId = String(describing: c["id"] ?? idx)
            let kindInt = (c["type"] as? Int) ?? 0
            let kind: CategoryKind = (kindInt == 1) ? .income : .expense
            let rec = CategoryRecord(
                id: "android-cat-\(srcId)",
                name: name,
                icon: "bookmark.fill",
                type: kind,
                sortOrder: (c["sortOrder"] as? Int) ?? idx,
                isDefault: false,
                isArchived: (c["isArchived"] as? Bool) ?? false
            )
            categories.append(rec)
            catIdMap[srcId] = rec
        }

        var txs: [TransactionRecord] = []
        for (idx, t) in rawTxs.enumerated() {
            let srcId = String(describing: t["id"] ?? idx)
            let amount: Int64?
            if t["amountCents"] != nil {
                amount = t["amountCents"] as? Int64
            } else if let v = t["amount"] as? Int64 {
                amount = v
            } else if let v = t["amount"] as? Double {
                amount = Int64(exactly: (v * 100.0).rounded())
            } else { return nil }
            guard let amount, amount != .min else { return nil }
            let cents = abs(amount)
            let typeInt = (t["type"] as? Int) ?? 0
            let txType = TransactionType(rawValue: typeInt) ?? .expense
            let catSrcId = t["categoryId"].map { String(describing: $0) }
            let boundCat = catSrcId.flatMap { catIdMap[$0] }
            let snapName = (t["categoryName"] as? String) ?? boundCat?.name ?? "未分类"
            let createdAt = (t["createdAt"] as? Int64) ?? PickBankClock.nowMs()
            let updatedAt = (t["updatedAt"] as? Int64) ?? createdAt
            txs.append(TransactionRecord(
                id: "android-tx-\(srcId)",
                amountCents: cents,
                type: txType,
                categoryId: boundCat?.id,
                categoryNameSnapshot: snapName,
                note: t["note"] as? String,
                rawInput: t["rawInput"] as? String,
                createdAt: createdAt,
                updatedAt: updatedAt
            ))
        }
        return PickBankLedgerSnapshot(categories: categories, transactions: txs)
    }

    private static func parseXlsxPreview(data: Data, fileName: String, existing: PickBankLedgerSnapshot) throws -> ImportPreviewReport {
        let entries = try ArchiveCodec.readZipEntries(data)
        guard let sheetData = entries["xl/worksheets/sheet1.xml"] ?? entries.first(where: { $0.key.hasSuffix(".xml") && $0.key.contains("sheet") })?.value,
              let sheetXml = String(data: sheetData, encoding: .utf8) else {
            throw UniversalImportError.unrecognizedFormat
        }
        let sharedStrings = parseSharedStrings(entries["xl/sharedStrings.xml"])
        let rows = parseWorksheetRows(xml: sheetXml, sharedStrings: sharedStrings)
        guard let headerIdx = rows.firstIndex(where: { row in
            let joined = row.joined(separator: "|")
            return joined.contains("金额") || joined.lowercased().contains("amount")
        }) else {
            throw UniversalImportError.emptyRecords
        }
        let headers = rows[headerIdx]
        let parsed = mapTabularRows(headers: headers, dataRows: Array(rows.dropFirst(headerIdx + 1)))
        guard !parsed.transactions.isEmpty else { throw UniversalImportError.emptyRecords }
        return buildPreview(
            sourceName: fileName,
            format: .pickbankXlsx,
            checksumValid: true,
            snapshot: PickBankLedgerSnapshot(wallets: parsed.wallets, transactions: parsed.transactions),
            existing: existing
        )
    }

    private static func parseCsvPreview(text: String, fileName: String, existing: PickBankLedgerSnapshot) throws -> ImportPreviewReport {
        let lines = splitCsvLines(text)
        guard let headerIdx = lines.firstIndex(where: { row in
            let joined = row.joined(separator: ",")
            return (joined.contains("金额") || joined.lowercased().contains("amount")) && row.count >= 3
        }) else {
            throw UniversalImportError.emptyRecords
        }
        let headerAndPreamble = lines[0...headerIdx].map { $0.joined(separator: ",") }.joined(separator: "\n")
        let format: ImportSourceFormat
        if headerAndPreamble.contains("微信支付账单") || headerAndPreamble.contains("交易时间,交易类型,交易对方") {
            format = .wechatPayCsv
        } else if headerAndPreamble.contains("支付宝") || headerAndPreamble.contains("交易创建时间") || headerAndPreamble.contains("收/支") {
            format = .alipayCsv
        } else {
            format = .genericCsv
        }
        let headers = lines[headerIdx].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let parsed = mapTabularRows(headers: headers, dataRows: Array(lines.dropFirst(headerIdx + 1)))
        guard !parsed.transactions.isEmpty else { throw UniversalImportError.emptyRecords }
        return buildPreview(
            sourceName: fileName,
            format: format,
            checksumValid: true,
            snapshot: PickBankLedgerSnapshot(wallets: parsed.wallets, transactions: parsed.transactions),
            existing: existing
        )
    }

    private static func mapTabularRows(headers: [String], dataRows: [[String]]) -> (transactions: [TransactionRecord], wallets: [WalletAccount]) {
        func col(_ candidates: [String]) -> Int? {
            // Exact match first, then substring match, so "收/支" or "类型" beats "交易类型"
            for c in candidates {
                if let idx = headers.firstIndex(where: { $0.compare(c, options: .caseInsensitive) == .orderedSame }) {
                    return idx
                }
            }
            for c in candidates {
                if let idx = headers.firstIndex(where: { $0.localizedCaseInsensitiveContains(c) }) {
                    return idx
                }
            }
            return nil
        }
        let idCol = col(["编号", "ID", "交易单号"])
        let dateCol = col(["日期", "交易时间", "创建时间", "Date", "Time"])
        let typeCol = col(["收/支", "类型", "Type"])
        let catCol = col(["分类", "交易类型", "商品", "Category"])
        let amtCol = col(["金额(元)", "金额", "Amount(Yuan)", "Amount"])
        let noteCol = col(["备注", "交易对方", "Note", "Memo"])
        let rawCol = col(["原始输入", "RawInput", "Raw Input", "Raw"])
        let walletCol = headers.firstIndex { ["账户", "钱包", "wallet", "支付方式"].contains($0.lowercased()) }

        guard let amtCol else { return ([], []) }
        let nlp = NlpParseEngine()
        var out: [TransactionRecord] = []
        var walletNames: [String: String] = [:]

        for row in dataRows {
            guard amtCol < row.count else { continue }
            let amtStr = row[amtCol].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let cents = MoneyFormatter.parseToCents(amtStr), cents > 0 else { continue }

            let typeRaw = typeCol.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if typeRaw.contains("不计收支") { continue }
            let txType: TransactionType
            if typeRaw.contains("收入") || typeRaw.localizedCaseInsensitiveContains("income") {
                txType = .income
            } else if typeRaw.contains("转账") || typeRaw.localizedCaseInsensitiveContains("transfer") {
                txType = .transfer
            } else {
                txType = .expense
            }

            let dateRaw = dateCol.flatMap { $0 < row.count ? row[$0] : nil } ?? ""
            let timestamp = parseFlexibleTimestamp(dateRaw) ?? PickBankClock.nowMs()
            let noteRaw = noteCol.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let catRaw = catCol.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawInput = rawCol.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let walletName = walletCol.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let walletId: String? = {
                guard let walletName, !walletName.isEmpty else { return nil }
                let key = SHA256.hash(data: Data(walletName.lowercased().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
                let id = "import-wallet-\(key)"
                walletNames[id] = walletName
                return id
            }()

            var categoryName = (catRaw?.isEmpty == false) ? catRaw! : "其他"
            if (catRaw == nil || catRaw == "/" || catRaw == "商户消费") && noteRaw != nil {
                if let inferred = nlp.parse("\(noteRaw!) \(MoneyFormatter.formatPlainDecimal(cents: cents))") {
                    categoryName = inferred.categoryName
                }
            }

            let txId = idCol.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            let resolvedId = txId.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString

            out.append(TransactionRecord(
                id: resolvedId,
                amountCents: cents,
                type: txType,
                categoryId: nil,
                categoryNameSnapshot: categoryName,
                walletId: walletId,
                note: noteRaw?.isEmpty == false ? noteRaw : nil,
                rawInput: rawInput?.isEmpty == false ? rawInput : nil,
                createdAt: timestamp,
                updatedAt: timestamp
            ))
        }
        let wallets = walletNames.sorted { $0.key < $1.key }.enumerated().map { index, item in
            WalletAccount(id: item.key, name: item.value, icon: "wallet.bifold.fill", sortOrder: index)
        }
        return (out, wallets)
    }

    private static func parseFlexibleTimestamp(_ raw: String) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return PickBankClock.ms(from: d) }
        let isoSimple = ISO8601DateFormatter()
        if let d = isoSimple.date(from: s) { return PickBankClock.ms(from: d) }

        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in formats {
            df.dateFormat = fmt
            if let d = df.date(from: s) { return PickBankClock.ms(from: d) }
        }
        return nil
    }

    private static func decodeTextAutoEncoding(_ data: Data) -> String? {
        var clean = data
        if clean.starts(with: [0xEF, 0xBB, 0xBF]) {
            clean = clean.dropFirst(3)
        }
        if let utf8 = String(data: clean, encoding: .utf8) { return utf8 }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: clean, encoding: String.Encoding(rawValue: gb18030))
    }

    private static func splitCsvLines(_ text: String) -> [[String]] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(normalized)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == "," {
                    row.append(field)
                    field = ""
                } else if ch == "\n" {
                    row.append(field)
                    rows.append(row)
                    row = []
                    field = ""
                } else {
                    field.append(ch)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    // MARK: - Native Foundation XMLParser for XLSX Import

    private static func parseSharedStrings(_ data: Data?) -> [String] {
        guard let data else { return [] }
        let delegate = SharedStringsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    private static func parseWorksheetRows(xml: String, sharedStrings: [String]) -> [[String]] {
        guard let data = xml.data(using: .utf8) else { return [] }
        let delegate = WorksheetXMLDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rows
    }

    private final class SharedStringsXMLDelegate: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var inSi = false
        private var inT = false
        private var current = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "si" {
                inSi = true
                current = ""
            } else if elementName == "t" && inSi {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inT { current += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "t" {
                inT = false
            } else if elementName == "si" {
                inSi = false
                strings.append(current)
            }
        }
    }

    private final class WorksheetXMLDelegate: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        var rows: [[String]] = []

        private var currentRow: [String] = []
        private var inRow = false
        private var inCell = false
        private var cellType = ""
        private var cellColIdx = 0
        private var captureText = false
        private var buffer = ""

        init(sharedStrings: [String]) {
            self.sharedStrings = sharedStrings
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "row" {
                inRow = true
                currentRow = []
            } else if elementName == "c" && inRow {
                inCell = true
                cellType = attributeDict["t"] ?? ""
                buffer = ""
                if let ref = attributeDict["r"] {
                    let letters = String(ref.prefix(while: { $0.isLetter }))
                    cellColIdx = letters.isEmpty ? currentRow.count : colIndexFromLetters(letters)
                } else {
                    cellColIdx = currentRow.count
                }
                while currentRow.count <= cellColIdx { currentRow.append("") }
            } else if inCell && (elementName == "v" || elementName == "t") {
                captureText = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if captureText { buffer += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "v" || elementName == "t" {
                captureText = false
            } else if elementName == "c" && inCell {
                let value: String
                if cellType == "s", let idx = Int(buffer.trimmingCharacters(in: .whitespacesAndNewlines)), idx >= 0, idx < sharedStrings.count {
                    value = sharedStrings[idx]
                } else {
                    value = buffer
                }
                if cellColIdx < currentRow.count {
                    currentRow[cellColIdx] = value
                }
                inCell = false
            } else if elementName == "row" && inRow {
                inRow = false
                rows.append(currentRow)
            }
        }
    }

    private static func colIndexFromLetters(_ letters: String) -> Int {
        var result = 0
        for scalar in letters.unicodeScalars {
            result = result * 26 + Int(scalar.value - 64)
        }
        return max(0, result - 1)
    }
}
