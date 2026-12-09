import SwiftUI
import NutritionCore

/// 今天吃什么：点选场景，得到三个方案，每个附一句与画像相关的理由；可以带原因换一批。
struct DecideView: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @Environment(\.dismiss) private var dismiss

    @State private var mealType = MealType.suggested(at: Date())
    @State private var minutes: Int?
    @State private var maxSpicy: Int?
    @State private var excluded: Set<String> = []
    @State private var result: RecommendationEntry?
    @State private var visibleCount = 0
    /// 正在等后端的方案。
    @State private var loading = false
    @State private var status: String?
    /// 今天的模型次数用完了，这一批由规则给出。
    @State private var limited = false
    @State private var request: Task<Void, Never>?

    enum RerollReason: String, CaseIterable, Identifiable {
        case tooMuchWork = "太麻烦了"
        case tooSpicy = "太辣了"
        case missingIngredients = "食材不全"
        case notInMood = "不想吃这些"
        var id: String { rawValue }
    }

    struct TimeOption: Identifiable {
        let label: String
        let minutes: Int?
        var id: String { label }
    }

    private static let timeOptions = [
        TimeOption(label: "15 分钟", minutes: 15),
        TimeOption(label: "30 分钟", minutes: 30),
        TimeOption(label: "1 小时", minutes: 60),
        TimeOption(label: "不限", minutes: nil),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                optionsCard
                if let result {
                    results(result)
                }
                if loading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status ?? "正在准备方案…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .accessibilityIdentifier("decide.loading")
                } else if result == nil {
                    Button("给我三个方案") {
                        generate()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("decide.generate")
                }
            }
            .padding(16)
        }
        .background(Theme.screen)
        .navigationTitle("这顿吃什么")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
    }

    // MARK: 场景

    private var optionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("哪一餐").font(.subheadline).foregroundStyle(.secondary)
                    Picker("餐次", selection: $mealType) {
                        ForEach(MealType.allCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("有多少时间").font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(Self.timeOptions) { option in
                            Chip(title: option.label, selected: minutes == option.minutes) {
                                minutes = option.minutes
                            }
                        }
                    }
                }
                let states = store.todayStates
                if !states.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("当下状态").font(.subheadline).foregroundStyle(.secondary)
                        Text(BodyState.allCases.filter(states.contains).map(\.label).joined(separator: "、"))
                            .font(.subheadline)
                    }
                }
                Text("在家做的方案。想出去吃，切到上面的“出去吃”。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: mealType) { resetResult() }
        .onChange(of: minutes) { resetResult() }
    }

    private func resetResult() {
        request?.cancel()
        loading = false
        status = nil
        limited = false
        result = nil
        excluded = []
        maxSpicy = nil
    }

    // MARK: 结果

    @ViewBuilder
    private func results(_ entry: RecommendationEntry) -> some View {
        if entry.candidates.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Label("没有符合条件的方案", systemImage: "exclamationmark.circle").font(.headline)
                    Text("放宽时间限制，或者到“我”里检查忌口和厨具设置。忌口不会为了凑数而放宽。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("重新开始") {
                        resetResult()
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
                }
            }
        } else {
            let shown = Array(entry.candidates.prefix(visibleCount))
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, candidate in
                if let recipe = store.library.recipe(candidate.recipeID) {
                    NavigationLink {
                        // 方案还在陆续返回时，这条推荐的编号还没定下来。
                        RecipeDetailView(recipe: recipe, recommendationID: loading ? nil : entry.id)
                    } label: {
                        CandidateCard(candidate: candidate, recipe: recipe, hideCalories: store.settings.hideCalories)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("decide.candidate.\(index)")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if visibleCount >= entry.candidates.count, !loading {
                Menu {
                    ForEach(RerollReason.allCases) { reason in
                        Button(reason.rawValue) {
                            reroll(entry, reason: reason)
                        }
                    }
                } label: {
                    Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .accessibilityIdentifier("decide.reroll")

                HStack(spacing: 6) {
                    SourceTag(text: backend.sourceLabel(engine: entry.engine))
                        .accessibilityIdentifier("decide.source")
                    SourceTag(text: "营养为估算")
                    SourceTag(text: "忌口已由规则校验")
                }
                if limited {
                    Text("今天的 AI 推荐次数用完了，这一批由规则给出。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if backend.subscriptionsAvailable && !backend.isSubscribed {
                        NavigationLink("订阅 Nuo Pro，每天多用几次") {
                            SubscriptionView()
                        }
                        .font(.footnote)
                        .accessibilityIdentifier("decide.pro")
                    }
                }
            }
        }
    }

    /// 后端可用时由它给方案（模型挑选和措辞，代码校验）；否则由本机的规则引擎给。
    private func generate(cap: Int? = nil, reason: RerollReason? = nil) {
        request?.cancel()
        let meal = mealType
        let time = cap ?? minutes
        let spicy = maxSpicy
        let skipped = excluded
        guard let stream = backend.decide(mealType: meal, minutes: time, maxSpicy: spicy, excluded: skipped,
                                          reason: reason?.rawValue) else {
            loading = false
            limited = false
            show(store.decide(mealType: meal, minutesAvailable: time, maxSpicy: spicy, excluded: skipped))
            return
        }
        result = nil
        visibleCount = 0
        limited = false
        status = nil
        loading = true
        request = Task {
            var collected: [Candidate] = []
            var finished = false
            let provisional = UUID()
            do {
                for try await event in stream {
                    switch event {
                    case .status(let text):
                        status = text
                    case .candidate(let candidate):
                        // 后端已经校验过；本机按自己的画像再核一次，不合格的不显示。
                        guard let recipe = store.library.recipe(candidate.recipeID),
                              store.violations(for: recipe).isEmpty,
                              !collected.contains(where: { $0.recipeID == candidate.recipeID }) else { continue }
                        collected.append(candidate)
                        withAnimation(.spring(duration: 0.35)) {
                            result = RecommendationEntry(id: provisional, mealType: meal, candidates: collected, engine: "")
                            visibleCount = collected.count
                        }
                    case .done(let done):
                        let entry = RecommendationEntry(id: done.recommendationID, date: done.date, mealType: done.mealType,
                                                        candidates: collected, engine: done.engine)
                        store.adopt(recommendation: entry)
                        limited = done.limited
                        result = entry
                        visibleCount = collected.count
                        finished = true
                    }
                }
            } catch {
                finished = false
            }
            guard !Task.isCancelled else { return }
            loading = false
            status = nil
            if !finished {
                // 连不上或中途出错：改用本机的规则引擎，不让用户空等。
                show(store.decide(mealType: meal, minutesAvailable: time, maxSpicy: spicy, excluded: skipped))
            }
        }
    }

    private func reroll(_ entry: RecommendationEntry, reason: RerollReason) {
        for candidate in entry.candidates {
            store.record(.skipped, recipeID: candidate.recipeID, recommendationID: entry.id, reason: reason.rawValue)
            excluded.insert(candidate.recipeID)
        }
        var cap: Int?
        switch reason {
        case .tooMuchWork:
            // 下一批只给更快的。不改“有多少时间”的选项，避免 onChange 把换一批的状态清掉。
            cap = min(minutes ?? 30, 20)
        case .tooSpicy:
            let hottest = entry.candidates.compactMap { store.library.recipe($0.recipeID)?.spicy }.max() ?? 1
            maxSpicy = max(0, hottest - 1)
        case .missingIngredients, .notInMood:
            break
        }
        generate(cap: cap, reason: reason)
    }

    private func show(_ entry: RecommendationEntry) {
        result = entry
        visibleCount = 0
        let total = entry.candidates.count
        guard total > 0 else { return }
        // 卡片逐张出现，和接入后端后的流式返回保持一致的观感。
        Task {
            for shown in 1...total {
                try? await Task.sleep(for: .milliseconds(220))
                withAnimation(.spring(duration: 0.35)) {
                    visibleCount = shown
                }
            }
        }
    }
}

struct CandidateCard: View {
    let candidate: Candidate
    let recipe: Recipe
    let hideCalories: Bool

    private var facts: String {
        var parts = ["\(recipe.minutes) 分钟"]
        if !hideCalories { parts.append(Fmt.kcalRange(candidate.nutrients)) }
        parts.append("蛋白质 \(Fmt.int(candidate.nutrients.protein)) 克")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Text(recipe.emoji).font(.system(size: 40))
                VStack(alignment: .leading, spacing: 6) {
                    Text(recipe.name).font(.headline).foregroundStyle(.primary)
                    Text(candidate.reason)
                        .font(.subheadline)
                        .foregroundStyle(Theme.accent)
                        .multilineTextAlignment(.leading)
                    Text(verbatim: facts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
        }
    }
}
