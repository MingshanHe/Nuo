import SwiftUI
import Charts
import NutritionCore

/// “轨迹”标签页：今日时间线、周和月的趋势、每周回顾。
struct TrackView: View {
    @Environment(AppStore.self) private var store

    enum Mode: String, CaseIterable, Identifiable {
        case day = "今日"
        case week = "周"
        case month = "月"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .day
    @State private var day = Date()
    @State private var editing: MealEntry?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("范围", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                switch mode {
                case .day:
                    dayView
                case .week:
                    TrendView(days: 7)
                case .month:
                    TrendView(days: 30)
                }
            }
            .padding(16)
        }
        .background(Theme.screen)
        .navigationTitle("轨迹")
        .sheet(item: $editing) { meal in
            MealEditorView(meal: meal)
        }
    }

    // MARK: 今日时间线

    private enum Event: Identifiable {
        case meal(MealEntry)
        case water(WaterEntry)
        case state(StateEntry)
        case weight(WeightEntry)

        var id: UUID {
            switch self {
            case .meal(let m): return m.id
            case .water(let w): return w.id
            case .state(let s): return s.id
            case .weight(let w): return w.id
            }
        }

        var date: Date {
            switch self {
            case .meal(let m): return m.date
            case .water(let w): return w.date
            case .state(let s): return s.date
            case .weight(let w): return w.date
            }
        }
    }

    private var events: [Event] {
        let calendar = Calendar.current
        var result: [Event] = store.meals(on: day).map(Event.meal)
        result += store.waters(on: day).map(Event.water)
        result += store.states.filter { calendar.isDate($0.date, inSameDayAs: day) && !$0.states.isEmpty }.map(Event.state)
        result += store.weights.filter { calendar.isDate($0.date, inSameDayAs: day) }.map(Event.weight)
        return result.sorted { $0.date < $1.date }
    }

    @ViewBuilder
    private var dayView: some View {
        let isToday = Calendar.current.isDateInToday(day)
        let summary = store.summary(for: day)

        HStack {
            Button {
                shiftDay(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("前一天")
            Spacer()
            Text(Fmt.day(day)).font(.headline)
            Spacer()
            Button {
                shiftDay(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(isToday)
            .accessibilityLabel("后一天")
        }
        .padding(.horizontal, 4)

        IntakeCard(summary: summary, title: isToday ? "今日摄入" : "当日摄入")

        Card {
            LabeledBar(title: "饮水",
                       valueText: "\(summary.waterML) / \(store.profile.goals.waterTargetML) 毫升",
                       progress: Double(summary.waterML) / Double(max(store.profile.goals.waterTargetML, 1)),
                       tint: Theme.water)
        }

        let items = events
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text("时间线").font(.headline)
                if items.isEmpty {
                    Text("这一天没有记录。漏了可以到“记录”里补记。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { event in
                        eventRow(event)
                    }
                }
            }
        }
    }

    private func shiftDay(_ offset: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: offset, to: day), next <= Date() else { return }
        day = next
    }

    @ViewBuilder
    private func eventRow(_ event: Event) -> some View {
        switch event {
        case .meal(let meal):
            Button {
                editing = meal
            } label: {
                MealRow(meal: meal)
            }
            .buttonStyle(.plain)
        case .water(let water):
            simpleRow(symbol: water.drink.symbol, tint: Theme.water,
                      title: "\(water.drink.label) \(water.ml) 毫升", time: water.date) {
                store.delete(water: water)
            }
        case .state(let state):
            simpleRow(symbol: "heart.text.square", tint: Theme.warm,
                      title: "状态：" + state.states.map(\.label).joined(separator: "、"), time: state.date, onDelete: nil)
        case .weight(let weight):
            simpleRow(symbol: "scalemass", tint: Theme.accent,
                      title: "体重 \(String(format: "%.1f", weight.kg)) 公斤" + (weight.fromHealth ? "（Apple 健康）" : ""),
                      time: weight.date) {
                store.delete(weight: weight)
            }
        }
    }

    private func simpleRow(symbol: String, tint: Color, title: String, time: Date, onDelete: (() -> Void)?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(tint)
                .frame(width: 44, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                Text(Fmt.time(time)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let onDelete {
                Menu {
                    Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
            }
        }
    }
}

/// 周和月的趋势：热量与蛋白质、饮水达标天数、体重曲线、最常吃的食物。
struct TrendView: View {
    @Environment(AppStore.self) private var store
    let days: Int

    var body: some View {
        let summaries = store.summaries(days: days)
        let goals = store.profile.goals
        VStack(spacing: 16) {
            if days == 7 {
                WeeklyReviewCard()
            }
            if !store.settings.hideCalories {
                barCard(title: "热量", unit: "千卡", summaries: summaries, target: Double(goals.kcalTarget), tint: Theme.warm) { $0.intake.kcal }
            }
            barCard(title: "蛋白质", unit: "克", summaries: summaries, target: Double(goals.proteinTarget), tint: Theme.protein) { $0.intake.protein }
            waterCard(summaries, target: goals.waterTargetML)
            weightCard
            topFoodsCard
        }
    }

    private func barCard(title: String, unit: String, summaries: [DaySummary], target: Double, tint: Color,
                         value: @escaping (DaySummary) -> Double) -> some View {
        let logged = summaries.filter { $0.mealCount > 0 }
        let average = logged.isEmpty ? 0 : logged.reduce(0) { $0 + value($1) } / Double(logged.count)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).font(.headline)
                    SourceTag(text: "估算")
                    Spacer()
                    Text(logged.isEmpty ? "暂无记录" : "日均 \(Int(average.rounded())) \(unit)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(summaries, id: \.day) { summary in
                        BarMark(x: .value("日期", summary.day, unit: .day), y: .value(title, value(summary)))
                            .foregroundStyle(tint)
                            .cornerRadius(3)
                    }
                    RuleMark(y: .value("目标", target))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                .chartXAxis {
                    AxisMarks { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                    }
                }
                .frame(height: 150)
                Text("虚线是每日目标 \(Int(target)) \(unit)。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func waterCard(_ summaries: [DaySummary], target: Int) -> some View {
        let reached = summaries.filter { $0.waterML >= target }.count
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("饮水").font(.headline)
                    Spacer()
                    Text("达标 \(reached) / \(summaries.count) 天")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(summaries, id: \.day) { summary in
                        BarMark(x: .value("日期", summary.day, unit: .day), y: .value("毫升", summary.waterML))
                            .foregroundStyle(summary.waterML >= target ? Theme.water : Theme.water.opacity(0.45))
                            .cornerRadius(3)
                    }
                    RuleMark(y: .value("目标", target))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                .chartXAxis {
                    AxisMarks { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                    }
                }
                .frame(height: 130)
            }
        }
    }

    @ViewBuilder
    private var weightCard: some View {
        let span = max(days, 30)
        let cutoff = Calendar.current.date(byAdding: .day, value: -span, to: Date()) ?? Date()
        let entries = store.weights.filter { $0.date >= cutoff }
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("体重").font(.headline)
                    Spacer()
                    if let first = entries.first, let last = entries.last, entries.count > 1 {
                        Text("近 \(span) 天 \(String(format: "%+.1f", last.kg - first.kg)) 公斤")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if entries.isEmpty {
                    Text("还没有体重记录。可以在“记录”里记，或在“我”里从 Apple 健康同步。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    let low = (entries.map(\.kg).min() ?? 0) - 1
                    let high = (entries.map(\.kg).max() ?? 0) + 1
                    Chart {
                        ForEach(entries) { entry in
                            LineMark(x: .value("日期", entry.date), y: .value("公斤", entry.kg))
                                .foregroundStyle(Theme.accent)
                            PointMark(x: .value("日期", entry.date), y: .value("公斤", entry.kg))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .chartYScale(domain: low...high)
                    .frame(height: 130)
                }
            }
        }
    }

    @ViewBuilder
    private var topFoodsCard: some View {
        let top = Summaries.topFoods(meals: store.meals(inLast: days))
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("最常吃的食物").font(.headline)
                if top.isEmpty {
                    Text("暂无记录。").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(top) { item in
                        HStack {
                            Text(item.name).font(.subheadline)
                            Spacer()
                            Text("\(item.count) 次").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

/// 每周回顾。先显示本机规则算出的版本；后端可用时换成它写的版本（数字仍然由代码从记录里算）。
struct WeeklyReviewCard: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @State private var remote: WeeklyReview?

    /// 这些变了就重新取：功能开关、是否隐藏热量、这一周有记录的天数。
    private var refreshKey: String {
        let loggedDays = store.summaries(days: 7).filter { $0.mealCount > 0 }.count
        return "\(backend.canReviewWeekly)-\(store.settings.hideCalories)-\(loggedDays)"
    }

    var body: some View {
        let sentences = remote?.sentences ?? store.weeklyReview()
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("每周回顾", systemImage: "text.quote").font(.headline)
                    SourceTag(text: remote?.aiGenerated == true ? backend.aiLabel : "规则生成")
                        .accessibilityIdentifier("review.source")
                    Spacer()
                }
                ForEach(Array(sentences.enumerated()), id: \.offset) { _, sentence in
                    Text(sentence).font(.subheadline)
                }
            }
        }
        .task(id: refreshKey) {
            remote = await backend.weeklyReview(hideCalories: store.settings.hideCalories)
        }
    }
}
