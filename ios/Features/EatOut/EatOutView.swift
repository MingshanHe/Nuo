import MapKit
import SwiftUI
import NutritionCore

/// 出去吃：找附近的店，按画像排序，每家给出“可以点什么”和“留意什么”。只做推荐和跳转，不下单、不订座。
struct EatOutView: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var model = EatOutModel()
    @State private var mealType = MealType.suggested(at: Date())
    @State private var manualPlace = ""
    @State private var showGoogleConsent = false
    @State private var detailItem: MKMapItem?
    @State private var reportCard: EatOutCard?
    @State private var chosenCard: EatOutCard?

    private static let ranges: [(label: String, meters: Double)] = [("步行 10 分钟", 800), ("2 公里", 2000), ("5 公里", 5000)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                optionsCard
                status
                ForEach(Array(model.cards.enumerated()), id: \.element.id) { index, card in
                    EatOutCardView(
                        card: card,
                        rating: model.ratings[card.place.placeID],
                        myRating: store.eatOut.rating(card.place.source, card.place.placeID),
                        hideCalories: store.settings.hideCalories,
                        aiLabel: backend.aiLabel,
                        onDetail: { showDetail(card) },
                        onNavigate: { navigate(card) },
                        onChoose: { choose(card) },
                        onReplace: { reason in withAnimation { model.replace(card, reason: reason, store: store) } },
                        onReport: { reportCard = card }
                    )
                    .accessibilityIdentifier("eatout.card.\(index)")
                }
                if !model.cards.isEmpty {
                    footer
                }
            }
            .padding(16)
        }
        .background(Theme.screen)
        .navigationTitle("出去吃")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
            // 家用版没有服务器，不能代为请求 Google 地图，只用苹果地图。
            if !AppConfig.isFamily {
                ToolbarItem(placement: .primaryAction) {
                    sourceMenu
                }
            }
        }
        .sheet(isPresented: $showGoogleConsent) {
            GoogleConsentSheet {
                var state = store.eatOut
                state.googleConsent = true
                state.googleConsentDate = Date()
                state.source = .google
                store.eatOut = state
                model.reset()
            }
        }
        .mapItemDetailSheet(item: $detailItem)
        .confirmationDialog("这家店的信息有什么问题", isPresented: Binding(
            get: { reportCard != nil }, set: { if !$0 { reportCard = nil } }), titleVisibility: .visible) {
            ForEach(ReportReason.allCases) { reason in
                Button(reason.label) { report(reason) }
            }
        }
        .alert("已记下这家店", isPresented: Binding(get: { chosenCard != nil }, set: { if !$0 { chosenCard = nil } })) {
            Button("好") {}
        } message: {
            Text("下次打开 App 时会问你吃得怎么样，可以打分，也可以把吃的菜记进今天。")
        }
        .onDisappear { model.cancel() }
    }

    // MARK: 选项

    private var optionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("哪一餐").font(.subheadline).foregroundStyle(.secondary)
                    Picker("餐次", selection: $mealType) {
                        ForEach(MealType.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("范围").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(Self.ranges, id: \.meters) { option in
                            Chip(title: option.label, selected: store.eatOut.radiusMeters == option.meters) {
                                var state = store.eatOut
                                state.radiusMeters = option.meters
                                store.eatOut = state
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("在哪附近").font(.subheadline).foregroundStyle(.secondary)
                    TextField("留空用当前位置，或输入一个地点", text: $manualPlace)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit(search)
                        .accessibilityIdentifier("eatout.place")
                }
                Button(model.cards.isEmpty ? "找附近的店" : "重新找", action: search)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.phase == .locating || model.phase == .searching)
                    .accessibilityIdentifier("eatout.search")
                Text(sourceHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sourceHint: String {
        if store.eatOut.usesGoogle {
            return "数据来自 Google 地图：位置取整到约 100 米后，经我们的服务器发给 Google，不保存。"
        }
        if AppConfig.isFamily {
            return "数据来自苹果地图，位置只在手机和苹果之间，不发给模型。"
        }
        return "数据来自苹果地图，位置只在手机和苹果之间。换成 Google 地图可以看到评分、人均和是否营业。"
    }

    private var sourceMenu: some View {
        Menu {
            Picker("数据来源", selection: Binding(
                get: { store.eatOut.usesGoogle ? PlaceSource.google : .apple },
                set: { pick($0) })) {
                ForEach(PlaceSource.allCases) { source in
                    Text(source.label).tag(source)
                }
            }
            if store.eatOut.googleConsent == true {
                Button("撤回 Google 位置同意", role: .destructive) {
                    var state = store.eatOut
                    state.googleConsent = false
                    state.source = .apple
                    store.eatOut = state
                    model.reset()
                }
            }
        } label: {
            Label(store.eatOut.usesGoogle ? "Google 地图" : "苹果地图", systemImage: "map")
                .labelStyle(.titleAndIcon)
                .font(.subheadline)
        }
        .accessibilityIdentifier("eatout.source")
    }

    private func pick(_ source: PlaceSource) {
        if source == .google, store.eatOut.googleConsent != true {
            showGoogleConsent = true
            return
        }
        var state = store.eatOut
        state.source = source
        store.eatOut = state
        model.reset()
    }

    // MARK: 状态

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .locating, .searching:
            HStack(spacing: 10) {
                ProgressView()
                Text(model.phase == .locating ? "正在确定位置…" : "正在找附近的店…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        case .idle, .done:
            EmptyView()
        }
        if let notice = model.fallbackNotice {
            Label(notice, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let error = model.error {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Label("没找到合适的店", systemImage: "mappin.slash").font(.headline)
                    Text(error.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if error == .locationDenied || error == .approximateLocation {
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .accessibilityIdentifier("eatout.error")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6) {
                SourceTag(text: model.aiReasons ? "理由：\(backend.aiLabel)" : "理由：规则生成")
                SourceTag(text: EatOutAdvisor.menuNotice)
                SourceTag(text: "营养为估算，区间比在家做的宽")
                SourceTag(text: "忌口已由规则校验")
            }
            if store.eatOut.usesGoogle, model.fallbackNotice == nil {
                GoogleAttribution()
            }
        }
    }

    // MARK: 动作

    private func search() {
        model.search(store: store, backend: backend, mealType: mealType, manualQuery: manualPlace)
    }

    private func showDetail(_ card: EatOutCard) {
        switch card.place.source {
        case .apple:
            detailItem = model.appleItems[card.place.placeID]
        case .google:
            if let url = card.place.mapsURL { openURL(url) }
        }
    }

    private func navigate(_ card: EatOutCard) {
        switch card.place.source {
        case .apple:
            model.appleItems[card.place.placeID]?.openInMaps(launchOptions: [
                MKLaunchOptionsDirectionsModeKey: card.place.distanceMeters > 2_000
                    ? MKLaunchOptionsDirectionsModeDefault : MKLaunchOptionsDirectionsModeWalking,
            ])
        case .google:
            if let url = PlaceFinder.googleDirections(card.place) { openURL(url) }
        }
    }

    private func choose(_ card: EatOutCard) {
        model.choose(card, mealType: mealType, store: store)
        chosenCard = card
    }

    private func report(_ reason: ReportReason) {
        guard let card = reportCard else { return }
        reportCard = nil
        guard let client = backend.client else { return }
        Task { try? await client.reportPlace(source: card.place.source, placeID: card.place.placeID, reason: reason.rawValue) }
    }
}

enum ReportReason: String, CaseIterable, Identifiable {
    case closed, wrongInfo, wrongCuisine, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .closed: return "已经关门或搬走了"
        case .wrongInfo: return "地址或信息不对"
        case .wrongCuisine: return "菜系不对"
        case .other: return "其他问题"
        }
    }
}

/// Google 地图的内容要标明来源。
struct GoogleAttribution: View {
    var body: some View {
        Text("Google Maps")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityLabel("数据来自 Google 地图")
    }
}

/// 一张餐厅卡片。来自 Google 的评分和 Nuo 用户的评分分两处显示，各自写明来源。
struct EatOutCardView: View {
    let card: EatOutCard
    let rating: PlaceRatingSummary?
    let myRating: LocalPlaceRating?
    let hideCalories: Bool
    let aiLabel: String
    let onDetail: () -> Void
    let onNavigate: () -> Void
    let onChoose: () -> Void
    let onReplace: (EatOutRerollReason) -> Void
    let onReport: () -> Void

    private var place: NearbyPlace { card.place }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.name).font(.headline)
                        Text("\(card.cuisine.emoji) \(card.cuisine.name) · \(distanceText)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Section("不要这家") {
                            ForEach(EatOutRerollReason.allCases) { reason in
                                Button(reason.label) { onReplace(reason) }
                            }
                        }
                        Button("这家店的信息有问题", systemImage: "flag", action: onReport)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("更多")
                }
                if place.source == .google {
                    googleRow
                }
                nuoRow
                Text(card.reason)
                    .font(.subheadline)
                if card.aiReason {
                    SourceTag(text: aiLabel)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("可以点").font(.caption).foregroundStyle(.secondary)
                    ForEach(card.dishes) { dish in
                        HStack(alignment: .firstTextBaseline) {
                            Text(dish.name).font(.subheadline)
                            Spacer()
                            Text(dishNumbers(dish))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Label("留意：\(card.caution)", systemImage: "lightbulb")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if card.allergyWarning {
                    Label(EatOutAdvisor.allergyNotice, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.warm)
                }
                HStack(spacing: 8) {
                    Button("看详情", action: onDetail)
                        .buttonStyle(SecondaryButtonStyle())
                    Button("导航", action: onNavigate)
                        .buttonStyle(SecondaryButtonStyle())
                    Button("就去这家", action: onChoose)
                        .buttonStyle(PrimaryButtonStyle())
                }
                .font(.subheadline)
            }
        }
    }

    private var distanceText: String {
        if place.distanceMeters < 1_500 { return "步行约 \(place.walkingMinutes) 分钟" }
        return String(format: "%.1f 公里", place.distanceMeters / 1_000)
    }

    private func dishNumbers(_ dish: GuideDish) -> String {
        let protein = "蛋白质 \(Int(dish.protein)) 克"
        if hideCalories { return protein }
        let range = EatOutAdvisor.kcalRange(dish.kcal)
        return "\(range.lowerBound)–\(range.upperBound) 千卡 · \(protein)"
    }

    @ViewBuilder
    private var googleRow: some View {
        HStack(spacing: 10) {
            if let value = place.rating {
                Label(String(format: "%.1f", value) + (place.ratingCount.map { "（\($0)）" } ?? ""), systemImage: "star.fill")
            }
            if let level = place.priceLevel, level > 0 {
                Text(String(repeating: "$", count: level))
            }
            if let open = place.openNow {
                Text(open ? "营业中" : "已打烊")
            }
            Spacer()
            GoogleAttribution()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(8)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private var nuoRow: some View {
        let mine = myRating?.stars ?? rating?.myStars
        let community = rating?.communityAverage
        if mine != nil || community != nil {
            HStack(spacing: 10) {
                if let community, let count = rating?.communityCount {
                    Text("Nuo 用户评分 \(String(format: "%.1f", community))（\(count) 人）")
                }
                if let mine {
                    Text("你打过 \(mine) 星")
                }
            }
            .font(.caption)
            .foregroundStyle(Theme.accent)
        }
    }
}

/// 第一次切到 Google 地图时说明：位置会发给 Google，同意后才生效，可以随时撤回。
struct GoogleConsentSheet: View {
    let onAgree: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("用 Google 地图找店").font(.title2.bold())
                    Text("Google 地图能给出评分、人均档位和是否正在营业。用它找店时：")
                    VStack(alignment: .leading, spacing: 8) {
                        Label("你的位置会取整到约 100 米，经过 Nuo 的服务器发给 Google。", systemImage: "location")
                        Label("Nuo 不保存你的位置，也不发送你的名字或账户信息给 Google。", systemImage: "lock")
                        Label("Google 按它自己的隐私政策处理这次请求。", systemImage: "doc.text")
                        Label("可以随时在右上角切回苹果地图，或撤回这个同意。", systemImage: "arrow.uturn.backward")
                    }
                    .font(.subheadline)
                    Link("Google 隐私政策", destination: URL(string: "https://policies.google.com/privacy")!)
                        .font(.subheadline)
                    Link("Google 地图附加服务条款", destination: URL(string: "https://maps.google.com/help/terms_maps/")!)
                        .font(.subheadline)
                    Button("同意并使用 Google 地图") {
                        onAgree()
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.top, 8)
                    .accessibilityIdentifier("eatout.google.agree")
                    Button("继续用苹果地图") { dismiss() }
                        .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
        }
        .presentationDetents([.large])
    }
}
