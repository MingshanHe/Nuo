import SwiftUI
import StoreKit
import NutritionCore

/// 食谱卡片：按人数换算用量，缺食材时给替代方案；从这里进入做菜模式，或者一键记录。
struct RecipeDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestReview) private var requestReview

    let recipe: Recipe
    var recommendationID: UUID? = nil

    @State private var servings = 1
    @State private var cooking = false
    @State private var loggedNotice = false

    /// 采纳了三次推荐之后，用系统自带的方式请求一次商店评分；只请求一次。界面测试时不请求。
    private func askForReviewIfDue() {
        guard store.adoptedCount >= 3, store.settings.reviewRequested != true,
              !ProcessInfo.processInfo.arguments.contains("-uiTesting") else { return }
        store.settings.reviewRequested = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            requestReview()
        }
    }

    var body: some View {
        let violations = store.violations(for: recipe)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard
                if !violations.isEmpty {
                    violationCard(violations)
                }
                nutritionCard
                ingredientsCard
                stepsCard
            }
            .padding(16)
        }
        .background(Theme.screen)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button("直接记录") {
                    store.logRecipe(recipe, servings: 1)
                    store.record(.adopted, recipeID: recipe.id, recommendationID: recommendationID)
                    loggedNotice = true
                    askForReviewIfDue()
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("recipe.log")

                Button("开始做") {
                    store.record(.adopted, recipeID: recipe.id, recommendationID: recommendationID)
                    cooking = true
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("recipe.cook")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .navigationTitle(recipe.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("不喜欢这道，以后别推荐", systemImage: "hand.thumbsdown", role: .destructive) {
                        store.record(.disliked, recipeID: recipe.id, recommendationID: recommendationID)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onChange(of: cooking) { _, isCooking in
            // 做完菜回到这里时再问，不打断做菜。
            if !isCooking { askForReviewIfDue() }
        }
        .fullScreenCover(isPresented: $cooking) {
            CookModeView(recipe: recipe, servings: servings, recommendationID: recommendationID)
        }
        .alert("已记录", isPresented: $loggedNotice) {
            Button("好") {}
        } message: {
            Text("一人份已写入今天的轨迹。按食谱记录的用量是已知的，是最准的一种记录。")
        }
    }

    private var headerCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    Text(recipe.emoji).font(.system(size: 52))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recipe.name).font(.title2.bold())
                        Text(recipe.summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    SourceTag(text: "\(recipe.minutes) 分钟")
                    SourceTag(text: recipe.cuisine.label)
                    SourceTag(text: TastePreferences.spicyLabels[min(max(recipe.spicy, 0), 3)])
                    SourceTag(text: Kitchen.skillLabels[min(max(recipe.difficulty, 1), 3) - 1])
                }
                if !recipe.equipment.isEmpty {
                    Text("需要：" + Equipment.allCases.filter(recipe.equipment.contains).map(\.label).joined(separator: "、"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func violationCard(_ violations: [Violation]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Label("这道菜不符合你的忌口", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                ForEach(violations, id: \.foodID) { violation in
                    Text("\(violation.foodName)：\(violation.reason)").font(.subheadline)
                }
            }
        }
    }

    private var nutritionCard: some View {
        let n = NutritionCalculator.nutrients(recipe: recipe, db: store.db)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("每人份营养").font(.headline)
                    SourceTag(text: "估算")
                    Spacer()
                }
                HStack {
                    if !store.settings.hideCalories {
                        nutrient("热量", "\(n.kcalRange.lowerBound)–\(n.kcalRange.upperBound)", "千卡")
                        Spacer()
                    }
                    nutrient("蛋白质", Fmt.int(n.protein), "克")
                    Spacer()
                    nutrient("脂肪", Fmt.int(n.fat), "克")
                    Spacer()
                    nutrient("碳水", Fmt.int(n.carbs), "克")
                }
                Text("数值由食物成分表按用量计算，不是模型估的。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func nutrient(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var ingredientsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("食材").font(.headline)
                    Spacer()
                    Stepper(value: $servings, in: 1...8) {
                        Text("\(servings) 人份").font(.subheadline)
                    }
                    .fixedSize()
                }
                ForEach(recipe.ingredients) { ingredient in
                    IngredientRow(ingredient: ingredient, servings: servings, food: store.db.food(ingredient.foodID))
                }
                Divider()
                Text("调味：\(recipe.seasonings)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var stepsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("步骤").font(.headline)
                ForEach(Array(recipe.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Theme.accent, in: Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.text).font(.subheadline)
                            if let seconds = step.timerSeconds {
                                Label(Fmt.minutes(seconds), systemImage: "timer")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let tip = recipe.tip {
                    Divider()
                    Label(tip, systemImage: "lightbulb").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct IngredientRow: View {
    let ingredient: Ingredient
    let servings: Int
    let food: Food?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(food?.name ?? ingredient.foodID).font(.subheadline)
                if let note = ingredient.note, servings == 1 {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Fmt.grams(ingredient.grams * Double(servings)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let hint = Substitutions.hint(for: ingredient.foodID) {
                Text("没有的话：\(hint)").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}
