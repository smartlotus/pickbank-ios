import PickBankCore
import SwiftUI

public struct AiAdvisorView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.sumPalette) private var palette
    @State private var showConfigSheet = false
    @FocusState private var editing: Bool
    private var zh: Bool { viewModel.language == .zhHans }

    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(viewModel.onlineEnabled ? viewModel.snapshot.preferences.aiModelId : (zh ? "仅在本机处理" : "ON DEVICE"))
                            .font(SumFont.mono(12)).foregroundStyle(palette.accent).lineLimit(2)
                        Text(zh ? "问账" : "Ask your ledger").font(SumFont.heading(30, hermes: palette.isHermes))
                    }
                    Spacer()
                    Button { showConfigSheet = true } label: {
                        Label(zh ? "AI 设置" : "Settings", systemImage: "slider.horizontal.3")
                    }.pickbankGlassButton().accessibilityIdentifier("ai.settings")
                }
                Menu {
                    Button(zh ? "全部账户" : "All wallets") { viewModel.selectedWalletFilterId = nil }
                    ForEach(viewModel.snapshot.wallets) { wallet in
                        Button(wallet.name) { viewModel.selectedWalletFilterId = wallet.id }
                    }
                } label: {
                    let wallet = viewModel.snapshot.wallets.first { $0.id == viewModel.selectedWalletFilterId }
                    HStack {
                        if let card = viewModel.catalog?.card(wallet?.cardDesignId) {
                            CardexArtworkView(card: card, cornerRadius: 5).frame(width: 38, height: 24)
                        } else { Image(systemName: "wallet.bifold") }
                        Text(wallet?.name ?? (zh ? "全部账户" : "All wallets"))
                        Image(systemName: "chevron.down").font(.caption)
                        Spacer()
                        Text(zh ? "\(viewModel.filteredTransactions.count) 笔" : "\(viewModel.filteredTransactions.count) records")
                            .font(SumFont.mono(12)).foregroundStyle(palette.textSecondary)
                    }.contentShape(Rectangle())
                }.accessibilityIdentifier("ai.wallet")
                SumCard(highlightAccent: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        TextField(zh ? "上个月买咖啡花了多少？" : "How much did I spend on coffee last month?",
                                  text: $viewModel.aiQuestion, axis: .vertical)
                            .lineLimit(2...4).focused($editing)
                            .font(.title3).accessibilityIdentifier("ai.question")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(zh ? ["今天支出", "近七天餐饮", "上个月收入"] : ["Spent today", "Last 7 days", "Last month income"], id: \.self) { q in
                                    Button(q) { viewModel.aiQuestion = q }
                                        .font(.caption).padding(.horizontal, 10).padding(.vertical, 7)
                                        .background(palette.backgroundElevated, in: Capsule())
                                }
                            }
                        }
                        Divider()
                        HStack {
                            Button(zh ? "本月洞察" : "Monthly") {
                                editing = false
                                viewModel.analyze(monthly: true)
                            }.pickbankGlassButton().disabled(viewModel.isAiLoading).accessibilityIdentifier("ai.month")
                            Spacer()
                            if viewModel.isAiLoading {
                                ProgressView()
                                Button(zh ? "取消" : "Cancel") { viewModel.clearAnswer() }
                            } else {
                                Button {
                                    editing = false
                                    viewModel.analyze()
                                } label: {
                                    Label(zh ? "查询" : "Ask", systemImage: "arrow.up")
                                }
                                .pickbankGlassButton(prominent: true, tint: palette.accent)
                                .disabled(viewModel.aiQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }.padding(18)
                }
                if viewModel.onlineEnabled {
                    Text(zh ? "在线分析会发送问题、所选提示词和分类汇总。备注、账户名与逐笔明细保留在本机。" : "Online analysis sends your question, selected instructions and totals by category. Records and wallet names stay here.")
                        .font(.footnote).foregroundStyle(palette.textSecondary)
                }
                if let reply = viewModel.answer { result(reply) }
                else if !viewModel.isAiLoading {
                    Label(zh ? "用引号标出关键词，例如「书店」，可在备注和分类中查找。" : "Put a phrase in quotes to search notes and categories.", systemImage: "text.magnifyingglass")
                        .font(.subheadline).foregroundStyle(palette.textSecondary)
                }
            }
            .foregroundStyle(palette.textPrimary).padding(20).frame(maxWidth: 680)
        }
        .sheet(isPresented: $showConfigSheet) { AiConfigSheetView(viewModel: viewModel).environment(\.sumPalette, palette) }
    }

    private func source(_ value: LedgerAnswer.Source) -> String {
        switch value {
        case .device, .noMatches: return zh ? "本机检索" : "On device"
        case .online(let model): return model
        case .fallback(let reason):
            return (zh ? "已回到本机 · " : "On device · ") + reason.message(viewModel.language)
        }
    }

    private func result(_ reply: LedgerAnswer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source(reply.source)).foregroundStyle(palette.accent).font(SumFont.mono(12))
                .accessibilityIdentifier("ai.source")
            Text(reply.question ?? (zh ? "本月洞察" : "Monthly insight")).font(.headline)
            Text(reply.text).textSelection(.enabled).lineSpacing(5).accessibilityIdentifier("ai.answer")
            if !reply.transactions.isEmpty {
                Divider()
                Text("\(reply.range) · \(reply.transactions.count) " + (zh ? "笔，最多显示 50 笔" : "records, showing up to 50"))
                    .foregroundStyle(palette.textSecondary).font(.caption)
                let categories = viewModel.categoriesById, wallets = viewModel.walletsById, tags = viewModel.tagsById
                LazyVStack(spacing: 0) {
                    ForEach(reply.transactions.prefix(50)) { row in
                        TransactionRowView(tx: row, categoriesById: categories, walletsById: wallets, tagsById: tags)
                    }
                }
            }
        }
    }
}
