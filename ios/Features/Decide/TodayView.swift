import SwiftUI
import NutritionCore

/// “今天”标签页：状态标签、“今天吃什么”入口、今日热量与饮水进度、最近一次推荐。
struct TodayView: View {
    @Environment(AppStore.self) private var store
    @State private var showDecide = false
    @State private var showConsent = false
    @State private var ratingVisit: PendingVisit?
    @State private var activeEnergy: Double?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                decideCard
                if let visit = store.eatOut.pendingVisit {
                    visitCard(visit)
                }
                stateCard
                IntakeCard(summary: store.todaySummary, activeEnergy: activeEnergy)
                WaterCard()
                if let recommendation = store.latestRecommendationToday {
                    recommendationCard(recommendation)
                }
            }
            .padding(16)
        }
        .background(Theme.screen)
        .navigationTitle("今天")
        .sheet(isPresented: $showDecide) {
            NavigationStack { DecideSheet() }
        }
        .sheet(item: $ratingVisit) { visit in
            RateVisitView(visit: visit)
        }
        .sheet(isPresented: $showConsent) {
            HealthConsentSheet()
        }
        .task {
            if store.settings.healthSyncEnabled {
                activeEnergy = await store.health.activeEnergyToday()
            }
        }
    }

    // MARK: 今天吃什么

    private var decideCard: some View {
        Button {
            showDecide = true
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(Date().formatted(.dateTime.month().day().weekday(.wide)))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                Text("这顿吃什么")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)
                Text(decideHint)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.leading)
                HStack {
                    Text("给我三个方案").font(.headline)
                    Image(systemName: "arrow.right")
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.white, in: Capsule())
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today.decide")
    }

    /// 记录为决定服务：入口上直接说今天还差什么。
    private var decideHint: String {
        let summary = store.todaySummary
        let goals = store.profile.goals
        guard summary.mealCount > 0 else {
            return "今天还没有记录。按你的口味和忌口来推荐。"
        }
        let proteinGap = Double(goals.proteinTarget) - summary.intake.protein
        let kcalLeft = Double(goals.kcalTarget) - summary.intake.kcal
        var parts: [String] = []
        if proteinGap >= 10 {
            parts.append("还差 \(Int(proteinGap.rounded())) 克蛋白质")
        } else {
            parts.append("蛋白质已基本吃够")
        }
        if !store.settings.hideCalories {
            if kcalLeft >= 100 {
                parts.append("热量还有约 \(Int((kcalLeft / 50).rounded()) * 50) 千卡的额度")
            } else {
                parts.append("热量已接近今天的目标")
            }
        }
        return "今天" + parts.joined(separator: "，") + "。"
    }

    // MARK: 出去吃之后

    private func visitCard(_ visit: PendingVisit) -> some View {
        let cuisine = DishGuide.bundled.cuisine(visit.cuisineID)
        let name = visit.appleName ?? "那家\(cuisine?.name ?? "店")"
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(name)吃得怎么样？").font(.headline)
                Text("打个分，以后的推荐会参考；也可以把吃的菜记进今天。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("评分") { ratingVisit = visit }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("today.rateVisit")
                    Button("没去") {
                        var state = store.eatOut
                        state.pendingVisit = nil
                        store.eatOut = state
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    // MARK: 当下状态

    @ViewBuilder
    private var stateCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("现在感觉怎么样").font(.headline)
                if store.healthConsentGranted {
                    let selected = store.todayStates
                    FlowLayout(spacing: 8) {
                        ForEach(BodyState.allCases) { state in
                            Chip(title: state.label, systemImage: state.symbol, selected: selected.contains(state), tint: Theme.warm) {
                                var updated = selected
                                if updated.contains(state) {
                                    updated.remove(state)
                                } else {
                                    updated.insert(state)
                                }
                                store.setTodayStates(updated)
                            }
                        }
                    }
                    Text("选中的状态会改变这一顿的推荐。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("身体状态属于健康信息。同意后可以点选疲惫、运动后这类状态，推荐会随之调整。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("了解并开启") {
                        showConsent = true
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    // MARK: 最近一次推荐

    private func recommendationCard(_ recommendation: RecommendationEntry) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("最近一次推荐").font(.headline)
                    Spacer()
                    Text("\(recommendation.mealType.label) · \(Fmt.time(recommendation.date))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(recommendation.candidates) { candidate in
                    if let recipe = store.library.recipe(candidate.recipeID) {
                        NavigationLink {
                            RecipeDetailView(recipe: recipe, recommendationID: recommendation.id)
                        } label: {
                            HStack(spacing: 10) {
                                Text(recipe.emoji).font(.title2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recipe.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                    Text("\(recipe.minutes) 分钟").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// 今日摄入与目标的对比。
struct IntakeCard: View {
    @Environment(AppStore.self) private var store
    let summary: DaySummary
    var activeEnergy: Double? = nil
    var title = "今日摄入"

    var body: some View {
        let goals = store.profile.goals
        let intake = summary.intake
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.headline)
                    SourceTag(text: "估算")
                    Spacer()
                    Text("已记录 \(summary.mealCount) 餐").font(.footnote).foregroundStyle(.secondary)
                }
                if store.settings.hideCalories {
                    LabeledBar(title: "蛋白质",
                               valueText: "\(Fmt.int(intake.protein)) / \(goals.proteinTarget) 克",
                               progress: intake.protein / Double(max(goals.proteinTarget, 1)),
                               tint: Theme.protein)
                    Text("已开启“不显示热量数字”。").font(.footnote).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 18) {
                        ZStack {
                            ProgressRing(progress: intake.kcal / Double(max(goals.kcalTarget, 1)), tint: Theme.warm)
                            VStack(spacing: 0) {
                                Text(Fmt.int(intake.kcal)).font(.title2.bold()).monospacedDigit()
                                Text("/ \(goals.kcalTarget) 千卡").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 108, height: 108)
                        VStack(spacing: 12) {
                            LabeledBar(title: "蛋白质",
                                       valueText: "\(Fmt.int(intake.protein)) / \(goals.proteinTarget) 克",
                                       progress: intake.protein / Double(max(goals.proteinTarget, 1)),
                                       tint: Theme.protein)
                            HStack {
                                macro("脂肪", intake.fat)
                                Spacer()
                                macro("碳水", intake.carbs)
                            }
                        }
                    }
                }
                if let activeEnergy, activeEnergy > 0 {
                    Label("今天运动消耗约 \(Fmt.int(activeEnergy)) 千卡（来自 Apple 健康）", systemImage: "figure.run")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func macro(_ title: String, _ grams: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("\(Fmt.int(grams)) 克").font(.subheadline.weight(.medium)).monospacedDigit()
        }
    }
}

/// 健康信息的单独同意弹窗，可在“我”里撤回。
struct HealthConsentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("收集健康信息前，需要你单独同意").font(.title3.bold())
                    Card { HealthConsentText() }
                }
                .padding(20)
            }
            .background(Theme.screen)
            .safeAreaInset(edge: .bottom) {
                Button("同意") {
                    store.setHealthConsent(true)
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Theme.screen)
            }
            .navigationTitle("健康信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("暂不") { dismiss() }
                }
            }
        }
    }
}
