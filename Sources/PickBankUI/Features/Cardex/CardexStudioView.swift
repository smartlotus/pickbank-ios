import PickBankCore
import SwiftUI

public struct CardexStudioView: View {
    @ObservedObject var viewModel: AppViewModel
    public init(viewModel: AppViewModel) { self.viewModel = viewModel }

    public var body: some View {
        if let catalog = viewModel.catalog {
            CardBrowser(model: viewModel, catalog: catalog)
        } else if viewModel.cardexIsLoaded {
            ContentUnavailableView("无法读取卡库", systemImage: "rectangle.stack.badge.minus")
        } else {
            ProgressView(viewModel.language == .zhHans ? "正在整理卡库" : "Loading collection")
        }
    }
}

private struct CardBrowser: View {
    @ObservedObject var model: AppViewModel
    let catalog: CardexCatalog
    @Environment(\.sumPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope = CardexScope.all
    @State private var search = ""
    @State private var region: String?
    @State private var results = [Int]()
    @State private var index = 0
    @State private var fullscreen = false
    @State private var bindingCard: CardexCard?
    @State private var back = false
    @State private var useMotion = false
    @GestureState private var drag: CGFloat = 0
    @FocusState private var searching: Bool

    private var zh: Bool { model.language == .zhHans }
    private var query: CardexQuery {
        CardexQuery(scope: scope, search: search, region: region,
                    favoriteIDs: scope == .favorites ? model.snapshot.preferences.cardexFavoriteIds : [],
                    walletIDs: scope == .bound ? model.snapshot.wallets.compactMap(\.cardDesignId) : [])
    }
    private var card: CardexCard? { results.indices.contains(index) ? catalog.cards[results[index]] : nil }
    private var wallet: WalletAccount? {
        guard let card else { return nil }
        return model.snapshot.wallets.first { $0.cardDesignId == card.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(CardexCatalogStore.hasFullLibrary ? "CARDEX" : "CARDEX   /   SAMPLE")
                            .tracking(3).font(SumFont.mono(11)).foregroundStyle(palette.accent)
                        Text(zh ? "卡藏" : "Collection").font(SumFont.heading(30, hermes: palette.isHermes))
                    }
                    Spacer()
                    Menu {
                        Button(zh ? "全部地区" : "All regions") { region = nil }
                        ForEach(catalog.regions, id: \.self) { code in
                            Button(Locale(identifier: zh ? "zh_CN" : "en").localizedString(forRegionCode: code) ?? code) { region = code }
                        }
                    } label: {
                        Label(region ?? (zh ? "地区" : "Region"), systemImage: "globe")
                    }.pickbankGlassButton()
                }
                filters
                if let card {
                    stage(card, expanded: false)
                    actions(card)
                    if wallet == nil {
                        Text(zh ? "上下滑动选卡，轻点卡面查看细节" : "Swipe up or down to browse. Tap a design to inspect.")
                            .font(.footnote).foregroundStyle(palette.textSecondary).frame(maxWidth: .infinity)
                    }
                } else {
                    ContentUnavailableView(zh ? "未找到卡面" : "No designs found", systemImage: "rectangle.stack",
                                           description: Text(zh ? "换个关键词或筛选条件试试。" : "Try a different search or collection."))
                }
                walletShelf
            }
            .foregroundStyle(palette.textPrimary).padding(20).frame(maxWidth: 620)
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: query, initial: true) { old, current in
            let previous = card?.id ?? model.snapshot.preferences.cardexSelectedId
            let changed = old.scope != current.scope || old.search != current.search || old.region != current.region
            results = catalog.matches(current)
            index = catalog.position(of: changed ? nil : previous, in: results, fallback: changed ? 0 : index)
        }
        .onChange(of: fullscreen) { _, _ in back = false; useMotion = false }
        .sheet(item: Binding(get: { fullscreen ? nil : bindingCard }, set: { bindingCard = $0 })) {
            WalletBindingSheet(model: model, card: $0)
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $fullscreen) { inspection }
        #else
        .sheet(isPresented: $fullscreen) { inspection.frame(minWidth: 470, minHeight: 620) }
        #endif
    }

    private var filters: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.textSecondary)
                TextField(zh ? "查找卡名、银行或卡组织" : "Search cards, issuers or networks", text: $search)
                    .focused($searching).autocorrectionDisabled().pickbankNoAutocapitalization()
                    .accessibilityIdentifier("cards.search")
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                }
            }
            .padding(12).background(palette.surface, in: RoundedRectangle(cornerRadius: 14))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    chip(.all, zh ? "全部" : "All")
                    chip(.favorites, zh ? "收藏" : "Saved")
                    chip(.bound, zh ? "已绑定" : "Linked")
                    chip(.metal, zh ? "金属" : "Metal")
                    chip(.portrait, zh ? "竖卡" : "Portrait")
                    chip(.virtual, zh ? "虚拟" : "Virtual")
                    ForEach(catalog.exhibits) { exhibit in
                        chip(.exhibit(exhibit.id), zh ? exhibit.name : exhibit.englishName)
                    }
                }
            }
        }
    }

    private func chip(_ value: CardexScope, _ label: String) -> some View {
        Button(label) { searching = false; scope = value }
            .font(SumFont.body(13, weight: .medium)).buttonStyle(.plain)
            .foregroundStyle(scope == value ? palette.ink : palette.textSecondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(scope == value ? palette.accent : palette.surface, in: Capsule())
    }

    private func move(to destination: Int) {
        guard results.indices.contains(destination), destination != index else { return }
        back = false
        withAnimation(reduceMotion ? nil : MotionTokens.springInteractive) { index = destination }
        if model.snapshot.petState.settings.behaviorPreferences.hapticsEnabled { Haptics.light() }
        if let card { Task { await model.selectCardex(card) } }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($drag) { value, state, _ in state = value.translation.height }
            .onEnded { gesture in
                move(to: CardexPaging.destination(index: index, count: results.count,
                    translation: gesture.translation.height, predicted: gesture.predictedEndTranslation.height))
            }
    }

    private func stage(_ card: CardexCard, expanded: Bool) -> some View {
        VStack(spacing: expanded ? 22 : 12) {
            GeometryReader { geo in
                let width = min(geo.size.width, (geo.size.height - (expanded ? 0 : 44)) * 1.586)
                let height = width / 1.586
                ZStack {
                    ForEach(CardexPaging.window(index: index, count: results.count), id: \.self) { i in
                        let item = catalog.cards[results[i]]
                        let distance = i - index
                        let offset = CGFloat(max(0, distance))
                        let portrait = item.isPortrait
                        let length = portrait ? min(geo.size.height - 44, geo.size.width * 1.586) : width
                        CardFace(item: item, radius: length * 0.052, back: expanded && back && distance == 0,
                                 useMotion: expanded && distance == 0 && useMotion && !reduceMotion)
                            .frame(width: portrait ? length / 1.586 : width, height: portrait ? length : height)
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                            .scaleEffect(1 - 0.052 * offset, anchor: .top)
                            .rotation3DEffect(.degrees(reduceMotion || distance != 0 ? 0 : max(-12, min(12, drag / 8))),
                                              axis: (x: 1, y: 0, z: 0))
                            .opacity(distance < 0 || distance > (expanded || card.isPortrait ? 0 : 2) ? 0 : 1 - Double(offset) * 0.24)
                            .offset(y: (expanded ? 0 : 21 - offset * 18) + (distance == 0 && !reduceMotion ? max(-54, min(54, drag * 0.46)) : 0))
                            .zIndex(Double(-distance))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .onTapGesture { searching = false; if expanded { flip() } else { fullscreen = true } }
                .highPriorityGesture(swipe)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(card.title(model.language))
                .accessibilityIdentifier("cards.stage")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if expanded { flip() } else { fullscreen = true } }
                .accessibilityAdjustableAction { move(to: index + ($0 == .increment ? 1 : -1)) }
            }
            .aspectRatio(expanded ? (card.isPortrait ? 0.68 : 1.586) : 1.32, contentMode: .fit)
            .frame(maxHeight: expanded ? 520 : 340)
            HStack {
                Button { move(to: index - 1) } label: { Image(systemName: "chevron.left").frame(width: 38, height: 44) }
                    .disabled(index == 0)
                Spacer()
                VStack(spacing: 5) {
                    Text("\(index + 1)  /  \(results.count)").font(SumFont.mono(11)).foregroundStyle(palette.accent)
                        .accessibilityIdentifier("cards.position")
                    Text(card.title(model.language)).font(SumFont.heading(18, hermes: palette.isHermes))
                        .multilineTextAlignment(.center).lineLimit(2).accessibilityIdentifier("cards.title")
                    Text("\(card.issuer(model.language)) · \(card.region) · \(card.finish(model.language))")
                        .font(.caption).foregroundStyle(palette.textSecondary).multilineTextAlignment(.center)
                }
                Spacer()
                Button { move(to: index + 1) } label: { Image(systemName: "chevron.right").frame(width: 38, height: 44) }
                    .disabled(index == results.count - 1).accessibilityIdentifier("cards.next")
            }
        }
    }

    private func actions(_ item: CardexCard) -> some View {
        let saved = model.snapshot.preferences.cardexFavoriteIds.contains(item.id)
        return VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button { Task { await model.toggleCardexFavorite(item) } } label: {
                    Image(systemName: saved ? "heart.fill" : "heart").frame(width: 24, height: 26)
                }.pickbankGlassButton().accessibilityLabel(zh ? "收藏" : "Favorite")
                Button { bindingCard = item } label: {
                    Label(wallet?.name ?? (zh ? "绑定账户" : "Link wallet"), systemImage: "wallet.bifold")
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 26)
                }.pickbankGlassButton(prominent: true, tint: palette.accent).accessibilityIdentifier("cards.bind")
                Button { fullscreen.toggle() } label: {
                    Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 24, height: 26)
                }.pickbankGlassButton().accessibilityLabel(zh ? "全屏" : "Expand")
            }
            if let wallet, !fullscreen {
                HStack {
                    Button { model.openWallet(wallet.id, ask: false) } label: {
                        Label(zh ? "记一笔" : "Record", systemImage: "plus").frame(maxWidth: .infinity)
                    }.accessibilityIdentifier("cards.record")
                    Divider().frame(height: 18)
                    Button { model.openWallet(wallet.id, ask: true) } label: {
                        Label(zh ? "问这个账户" : "Ask wallet", systemImage: "text.bubble").frame(maxWidth: .infinity)
                    }.accessibilityIdentifier("cards.ask")
                }.font(.subheadline.bold()).foregroundStyle(palette.accent).padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var walletShelf: some View {
        let linked = model.snapshot.wallets.filter { $0.cardDesignId != nil }
        if !linked.isEmpty {
            Divider()
            Text(zh ? "我的账户" : "My wallets").font(.headline)
            ForEach(linked) { wallet in
                if let item = catalog.card(wallet.cardDesignId) {
                    Button {
                        bindingCard = item
                    } label: {
                        HStack {
                            CardexArtworkView(card: item, cornerRadius: 6).frame(width: 54, height: 34)
                            Text(wallet.name).font(.subheadline.bold())
                            Spacer()
                            Text(item.title(model.language)).font(.caption).lineLimit(1).foregroundStyle(palette.textSecondary)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func flip() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.42)) { back.toggle() }
    }

    private var inspection: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 20) {
                    HStack {
                        Text("CARDEX").font(SumFont.mono(13)).tracking(3)
                        Spacer()
                        Button { fullscreen = false } label: { Image(systemName: "xmark").frame(width: 30, height: 30) }
                            .pickbankGlassButton().accessibilityIdentifier("cards.close")
                    }
                    if let card {
                        stage(card, expanded: true)
                        HStack(spacing: 22) {
                            Button { flip() } label: { Label(zh ? "翻面" : "Flip", systemImage: "arrow.triangle.2.circlepath") }
                                .accessibilityIdentifier("cards.flip")
                            #if os(iOS)
                            if !reduceMotion && CardTilt.available {
                                Toggle(zh ? "重力感应" : "Tilt", isOn: $useMotion).fixedSize()
                            }
                            #endif
                        }.font(.subheadline).foregroundStyle(palette.accent)
                        if back {
                            Text(zh ? "材质示意背面" : "Illustrative reverse").accessibilityIdentifier("cards.reverse")
                        } else {
                            let labels = card.networks.compactMap { catalog.networks[$0] }.map { zh ? $0.zh : $0.en }
                            Text(([card.artworkLabel(model.language)] + labels).joined(separator: "  ·  "))
                                .font(.subheadline).foregroundStyle(palette.textSecondary)
                        }
                        actions(card)
                    } else { Text(zh ? "当前分组已空" : "No designs left") }
                }.padding(20).frame(maxWidth: 680)
            }
        }
        .foregroundStyle(palette.textPrimary)
        .sheet(item: $bindingCard) { selected in WalletBindingSheet(model: model, card: selected) }
    }
}

private struct WalletBindingSheet: View {
    @ObservedObject var model: AppViewModel
    let card: CardexCard
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var errorMessage = ""
    @State private var saving = false
    private var zh: Bool { model.language == .zhHans }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    CardexArtworkView(card: card, cornerRadius: 14)
                        .aspectRatio(card.isPortrait ? 0.631 : 1.586, contentMode: .fit)
                        .frame(maxWidth: 250, maxHeight: 200).frame(maxWidth: .infinity)
                    Text(card.title(model.language)).font(.headline).accessibilityIdentifier("binding.title")
                }.listRowBackground(Color.clear)
                Section {
                    ForEach(model.snapshot.wallets) { wallet in
                        let linked = wallet.cardDesignId == card.id
                        Button {
                            save(linked ? nil : card, id: wallet.id)
                        } label: {
                            HStack {
                                Label(wallet.name, systemImage: wallet.icon)
                                Spacer()
                                Text(linked ? (zh ? "解除绑定" : "Unlink") : (wallet.cardDesignId == nil ? (zh ? "绑定" : "Link") : (zh ? "替换卡面" : "Replace")))
                                    .font(.subheadline)
                            }
                        }.accessibilityIdentifier("binding." + wallet.id)
                    }
                } header: { Text(zh ? "选择账户" : "Choose a wallet") }
                  footer: { Text(zh ? "一个卡面只能绑定一个账户。更换或解除绑定不会移动账目。" : "Each design links to one wallet. Changing a design never moves records.") }
                Section(zh ? "新账户" : "New wallet") {
                    TextField(zh ? "账户名称" : "Wallet name", text: $newName)
                    Button(zh ? "创建并绑定" : "Create and link") { save(card, id: UUID().uuidString, name: newName) }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.red) }
            }
            .navigationTitle(zh ? "钱包卡面" : "Wallet design")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(zh ? "关闭" : "Close") { dismiss() } } }
            .disabled(saving)
        }
    }

    private func save(_ item: CardexCard?, id: String, name: String? = nil) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.setDesign(item, walletID: id, newName: name)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
