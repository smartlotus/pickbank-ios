import Foundation

extension OpenAICompatibleClient {
    /// Deterministic offline financial insight generator when user hasn't configured an API key yet.
    public static func offlineInsight(for report: SummaryReport, question: String? = nil) -> String {
        let exp = report.totalExpenseCents
        let inc = report.totalIncomeCents
        let net = inc - exp
        let netLabel = net >= 0 ? "净结余 \(MoneyFormatter.formatYuan(cents: net))" : "超支 \(MoneyFormatter.formatYuan(cents: abs(net)))"

        var lines: [String] = [
            "【离线本地洞察 · \(report.rangeLabel)】",
            "• 收支概览：支出 \(MoneyFormatter.formatYuan(cents: exp))，收入 \(MoneyFormatter.formatYuan(cents: inc))，\(netLabel)。"
        ]
        if let top = report.expenseShares.first {
            let pct = Int((top.percentage * 100).rounded())
            lines.append("• 核心支出项：「\(top.name)」占比最高，达 \(pct)%（\(MoneyFormatter.formatYuan(cents: top.amountCents))）。")
        }
        if report.previousExpenseCents > 0 {
            let diff = exp - report.previousExpenseCents
            let pct = Int((Double(abs(diff)) / Double(report.previousExpenseCents) * 100).rounded())
            let dir = diff >= 0 ? "上升" : "下降"
            lines.append("• 环比变化：较上周期（\(report.previousRangeLabel)）支出\(dir) \(pct)%（\(MoneyFormatter.formatYuan(cents: abs(diff)))）。")
        }
        if let q = question, !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matching = report.periodTransactions.filter {
                $0.categoryNameSnapshot.localizedCaseInsensitiveContains(q) ||
                ($0.note?.localizedCaseInsensitiveContains(q) ?? false)
            }
            if !matching.isEmpty {
                let sum = matching.reduce(Int64(0)) { $0 + $1.amountCents }
                lines.append("• 关键词匹配：共找到 \(matching.count) 笔相关记录，合计 \(MoneyFormatter.formatYuan(cents: sum))。")
            } else {
                lines.append("• 提示：如需语义级自然语言财务推理，可在「AI 设置」填入OpenRouter 等服务的 API Key。")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func offlineQuestionAnswer(result: AiLocalQueryResult) -> String {
        var lines: [String] = [
            "【本地检索报告 · \(result.rangeLabel)】",
            "• 命中记录：共 \(result.matchedTransactions.count) 笔（关键词：\(result.keywords.isEmpty ? "全量范围" : result.keywords.joined(separator: "、"))）",
            "• 合计支出：\(MoneyFormatter.formatYuan(cents: result.totalExpenseCents))",
            "• 合计收入：\(MoneyFormatter.formatYuan(cents: result.totalIncomeCents))"
        ]
        if result.matchedTransactions.isEmpty {
            lines.append("• 说明：该时间范围与关键词下未查到匹配账目。")
        } else {
            lines.append("• 明细摘要：")
            let df = DateFormatter()
            df.dateFormat = "MM-dd HH:mm"
            for tx in result.matchedTransactions.prefix(8) {
                let d = df.string(from: PickBankClock.date(fromMs: tx.createdAt))
                let sign = tx.type == .income ? "+" : "-"
                let notePart = (tx.note?.isEmpty == false) ? " · \(tx.note!)" : ""
                lines.append("  - [\(d)] \(tx.categoryNameSnapshot) \(sign)\(MoneyFormatter.formatYuan(cents: tx.amountCents))\(notePart)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

public struct AiLocalQueryResult: Sendable, Hashable {
    public let startMs: Int64
    public let endMs: Int64
    public let rangeLabel: String
    public let keywords: [String]
    public let typeFilter: TransactionType?
    public let matchedTransactions: [TransactionRecord]
    public let totalExpenseCents: Int64
    public let totalIncomeCents: Int64
    public let contextPrompt: String
}

/// Local calendar bounds and keyword resolution are independent of network availability.
public enum AiLocalQueryEngine {
    public static func execute(
        question: String,
        transactions: [TransactionRecord],
        categoriesById: [String: CategoryRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> AiLocalQueryResult {
        let lower = question.lowercased()
        let todayStart = calendar.startOfDay(for: now)

        let (start, end, rangeLabel): (Date, Date, String) = {
            if question.contains("去年的今天") {
                let target = calendar.date(byAdding: .year, value: -1, to: todayStart)!
                return (target, calendar.date(byAdding: .day, value: 1, to: target)!, "去年的今天")
            } else if question.contains("昨天") || lower.contains("yesterday") {
                let y = calendar.date(byAdding: .day, value: -1, to: todayStart)!
                return (y, todayStart, "昨天")
            } else if question.contains("今天") || lower.contains("today") {
                return (todayStart, calendar.date(byAdding: .day, value: 1, to: todayStart)!, "今天")
            } else if question.contains("最近7天") || question.contains("近7天") || question.contains("近七天") || lower.contains("last 7 days") {
                let s = calendar.date(byAdding: .day, value: -6, to: todayStart)!
                return (s, calendar.date(byAdding: .day, value: 1, to: todayStart)!, "最近 7 天")
            } else if question.contains("最近30天") || question.contains("近30天") || lower.contains("last 30 days") {
                let s = calendar.date(byAdding: .day, value: -29, to: todayStart)!
                return (s, calendar.date(byAdding: .day, value: 1, to: todayStart)!, "最近 30 天")
            } else if question.contains("上个月") || question.contains("上月") || lower.contains("last month") {
                let lm = calendar.date(byAdding: .month, value: -1, to: now)!
                let b = SummaryAnalyticsEngine.rangeBounds(period: .month, anchorDate: lm, calendar: calendar)
                return (b.start, b.end, "上个月")
            } else if question.contains("本周") || question.contains("这周") || lower.contains("this week") {
                let b = SummaryAnalyticsEngine.rangeBounds(period: .week, anchorDate: now, calendar: calendar)
                return (b.start, b.end, "本周")
            } else if question.contains("去年") || lower.contains("last year") {
                let ly = calendar.date(byAdding: .year, value: -1, to: now)!
                let b = SummaryAnalyticsEngine.rangeBounds(period: .year, anchorDate: ly, calendar: calendar)
                return (b.start, b.end, "去年")
            } else if question.contains("今年") || lower.contains("this year") {
                let b = SummaryAnalyticsEngine.rangeBounds(period: .year, anchorDate: now, calendar: calendar)
                return (b.start, b.end, "今年")
            } else {
                let b = SummaryAnalyticsEngine.rangeBounds(period: .month, anchorDate: now, calendar: calendar)
                return (b.start, b.end, "本月")
            }
        }()

        let sMs = PickBankClock.ms(from: start)
        let eMs = PickBankClock.ms(from: end)

        let typeFilter: TransactionType?
        let wantsIncome = ["收入", "进账", "工资", "income", "earned"].contains { lower.contains($0) }
        let wantsExpenses = ["支出", "花费", "花了", "消费", "开销", "花销", "spent", "spend", "expense"].contains { lower.contains($0) }
        if wantsIncome && !wantsExpenses {
            typeFilter = .income
        } else if wantsExpenses && !wantsIncome {
            typeFilter = .expense
        } else {
            typeFilter = nil
        }

        // Extract meaningful entity/category keywords from known categories + non-stopword nouns
        var keywords: [String] = []
        for cat in categoriesById.values {
            if question.localizedCaseInsensitiveContains(cat.name) && !keywords.contains(cat.name) {
                keywords.append(cat.name)
            }
        }
        let sampleObjects = ["咖啡", "奶茶", "外卖", "打车", "地铁", "房租", "超市", "电影", "火锅", "机票", "水电", "咖啡豆", "拿铁", "coffee", "uber", "taxi", "lunch", "dinner", "ramen"]
        for obj in sampleObjects {
            if lower.contains(obj.lowercased()) && !keywords.contains(obj) {
                keywords.append(obj)
            }
        }

        // A quoted merchant/phrase is an explicit exact local filter. It is never
        // silently broadened to the entire month if no record matches.
        let explicit = lower.replacingOccurrences(of: "「", with: "\"")
            .replacingOccurrences(of: "」", with: "\"")
            .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
            .components(separatedBy: "\"")
        if explicit.count >= 3 && !explicit[1].isEmpty {
            keywords = [explicit[1]]
        } else {
            keywords = keywords.filter { item in !keywords.contains { $0 != item && $0.contains(item) } }.sorted()
        }

        let inRange = transactions.filter { tx in
            guard tx.createdAt >= sMs && tx.createdAt < eMs else { return false }
            if let typeFilter, tx.type != typeFilter { return false }
            return true
        }

        let matched: [TransactionRecord]
        if keywords.isEmpty {
            matched = inRange.sorted { $0.createdAt > $1.createdAt }
        } else {
            matched = inRange.filter { tx in
                let catName = tx.resolvedCategoryName(categoriesById: categoriesById)
                return keywords.contains { kw in
                    catName.localizedCaseInsensitiveContains(kw) ||
                    (tx.note?.localizedCaseInsensitiveContains(kw) ?? false) ||
                    (tx.rawInput?.localizedCaseInsensitiveContains(kw) ?? false)
                }
            }.sorted { $0.createdAt > $1.createdAt }
        }

        let exp = matched.filter { $0.type == .expense }.reduce(Int64(0)) { $0 + $1.amountCents }
        let inc = matched.filter { $0.type == .income }.reduce(Int64(0)) { $0 + $1.amountCents }

        // Only the question and grouped totals cross the network boundary. Exact rows stay here.
        let prompt = LedgerPrompt.summary(range: rangeLabel, transactions: matched,
                                          expenses: exp, income: inc, question: question)
        return AiLocalQueryResult(
            startMs: sMs,
            endMs: eMs,
            rangeLabel: rangeLabel,
            keywords: keywords,
            typeFilter: typeFilter,
            matchedTransactions: matched,
            totalExpenseCents: exp,
            totalIncomeCents: inc,
            contextPrompt: prompt
        )
    }
}
