import Foundation
import Testing
@testable import NutritionCore

private let db = FoodDatabase.seed
private let library = RecipeLibrary.seed
private let advisor = LocalAdvisor()

@Suite struct SeedDataTests {
    @Test func foodIDsAreUnique() {
        #expect(Set(db.foods.map(\.id)).count == db.foods.count)
    }

    @Test func recipeIDsAreUnique() {
        #expect(Set(library.recipes.map(\.id)).count == library.recipes.count)
    }

    @Test func everyIngredientIsInFoodTable() {
        for recipe in library.recipes {
            for ing in recipe.ingredients {
                #expect(db.food(ing.foodID) != nil, "\(recipe.name) 用到了成分表里没有的 \(ing.foodID)")
            }
        }
    }

    @Test func recipesAreWellFormed() {
        for recipe in library.recipes {
            #expect(!recipe.steps.isEmpty)
            #expect(!recipe.mealTypes.isEmpty)
            #expect((0...3).contains(recipe.spicy))
            #expect((0...2).contains(recipe.richness))
            #expect((1...3).contains(recipe.difficulty))
            let n = NutritionCalculator.nutrients(recipe: recipe, db: db)
            #expect(n.kcal > 150 && n.kcal < 1200, "\(recipe.name) 的热量 \(n.kcal) 不合常理")
        }
    }

    @Test func avoidOptionsPointAtRealFoods() {
        for option in AvoidOption.all {
            for id in option.foodIDs { #expect(db.food(id) != nil) }
        }
    }

    @Test func substitutionHintsPointAtRealFoods() {
        for food in db.foods {
            if let hint = Substitutions.hint(for: food.id) { #expect(!hint.isEmpty) }
        }
    }
}

@Suite struct NutritionTests {
    @Test func plainFoodScalesByGrams() {
        let n = NutritionCalculator.nutrients(foodID: "rice", grams: 200, db: db)
        #expect(abs(n.kcal - 232) < 0.001)
        #expect(abs(n.carbs - 51.8) < 0.001)
    }

    @Test func unknownFoodIsZero() {
        #expect(NutritionCalculator.nutrients(foodID: "nope", grams: 100, db: db) == .zero)
    }

    @Test func stirFryCountsHiddenOil() {
        let plain = MealItemEntry(foodID: "broccoli", name: "西兰花", grams: 200, method: .boiled)
        let fried = MealItemEntry(foodID: "broccoli", name: "西兰花", grams: 200, method: .stirFried)
        let heavy = MealItemEntry(foodID: "broccoli", name: "西兰花", grams: 200, method: .stirFried, oilLevel: .heavy)
        let a = NutritionCalculator.nutrients(item: plain, db: db).kcal
        let b = NutritionCalculator.nutrients(item: fried, db: db).kcal
        let c = NutritionCalculator.nutrients(item: heavy, db: db).kcal
        // 200 克炒菜默认带 10 克油，约 88 千卡。
        #expect(abs((b - a) - 88.4) < 0.001)
        #expect(c > b)
    }

    @Test func readyMadeDishesGetNoExtraOil() {
        let item = MealItemEntry(foodID: "egg_fried_rice", name: "蛋炒饭", grams: 300, method: .stirFried)
        #expect(abs(NutritionCalculator.nutrients(item: item, db: db).kcal - 555) < 0.001)
    }

    @Test func kcalRangeIsTwentyPercentEitherSide() {
        let range = Nutrients(kcal: 500).kcalRange
        #expect(range == 400...600)
    }

    @Test func loggingFromRecipeMatchesRecipeNutrition() throws {
        let recipe = try #require(library.recipe("chicken_broccoli_rice"))
        let meal = MealEntry.fromRecipe(recipe, servings: 2, mealType: .dinner, date: Date(), db: db)
        let expected = NutritionCalculator.nutrients(recipe: recipe, db: db).scaled(2)
        #expect(abs(meal.nutrients(db: db).kcal - expected.kcal) < 0.001)
        #expect(meal.source == .recipe)
    }

    @Test func sugaryDrinksCountTowardCalories() {
        #expect(WaterEntry(ml: 500, drink: .sugary).nutrients.kcal == 215)
        #expect(WaterEntry(ml: 500, drink: .water).nutrients.kcal == 0)
    }
}

@Suite struct ConstraintTests {
    @Test func peanutAllergyBlocksPeanutButter() {
        let c = HardConstraints(allergens: [.peanut])
        let v = ConstraintChecker.violations(foodIDs: ["rice", "peanut_butter"], constraints: c, db: db)
        #expect(v.count == 1)
        #expect(v.first?.foodID == "peanut_butter")
        #expect(v.first?.reason.contains("过敏原") == true)
    }

    @Test func soySauceCountsAsSoyAndGluten() {
        #expect(!ConstraintChecker.violations(foodIDs: ["soy_sauce"], constraints: HardConstraints(allergens: [.soy]), db: db).isEmpty)
        #expect(!ConstraintChecker.violations(foodIDs: ["soy_sauce"], constraints: HardConstraints(allergens: [.gluten]), db: db).isEmpty)
    }

    @Test func veganBlocksAllAnimalFoods() {
        let c = HardConstraints(dietRules: [.vegan])
        for id in ["egg", "milk", "shrimp", "pork_loin", "oyster_sauce", "mayonnaise"] {
            #expect(!ConstraintChecker.violations(foodIDs: [id], constraints: c, db: db).isEmpty, "\(id) 应被纯素拦下")
        }
        #expect(ConstraintChecker.violations(foodIDs: ["tofu_firm", "rice", "broccoli"], constraints: c, db: db).isEmpty)
    }

    @Test func vegetarianAllowsEggAndDairy() {
        let c = HardConstraints(dietRules: [.vegetarian])
        #expect(ConstraintChecker.violations(foodIDs: ["egg", "milk"], constraints: c, db: db).isEmpty)
        #expect(!ConstraintChecker.violations(foodIDs: ["chicken_breast"], constraints: c, db: db).isEmpty)
    }

    @Test func avoidedFoodAndTagAreBlocked() {
        var c = HardConstraints()
        AvoidOption.all.first { $0.id == "eggplant" }?.toggle(in: &c)
        AvoidOption.all.first { $0.id == "cilantro" }?.toggle(in: &c)
        let v = ConstraintChecker.violations(foodIDs: ["eggplant", "cilantro", "rice"], constraints: c, db: db)
        #expect(v.map(\.foodID).sorted() == ["cilantro", "eggplant"])
    }

    @Test func unknownIngredientIsNeverLetThrough() {
        #expect(!ConstraintChecker.violations(foodIDs: ["mystery"], constraints: HardConstraints(), db: db).isEmpty)
        #expect(!ConstraintChecker.violations(foodIDs: ["mystery"], constraints: HardConstraints(allergens: [.egg]), db: db).isEmpty)
    }

    @Test func noPorkNoAlcoholRule() {
        let c = HardConstraints(dietRules: [.noPorkNoAlcohol])
        #expect(!ConstraintChecker.violations(foodIDs: ["pork_mince"], constraints: c, db: db).isEmpty)
        #expect(!ConstraintChecker.violations(foodIDs: ["cooking_wine"], constraints: c, db: db).isEmpty)
        #expect(ConstraintChecker.violations(foodIDs: ["beef_lean"], constraints: c, db: db).isEmpty)
    }
}

@Suite struct RecommenderTests {
    /// 小型评测集：约束组合 × 状态 × 餐次，忌口违规数必须为 0。
    @Test func noRecommendationEverViolatesConstraints() {
        var constraintSets: [HardConstraints] = [HardConstraints()]
        for allergen in Allergen.allCases { constraintSets.append(HardConstraints(allergens: [allergen])) }
        for rule in DietRule.allCases { constraintSets.append(HardConstraints(dietRules: [rule])) }
        for option in AvoidOption.all {
            var c = HardConstraints()
            option.toggle(in: &c)
            constraintSets.append(c)
        }
        constraintSets.append(HardConstraints(allergens: [.peanut, .shellfish, .egg], dietRules: [.noPork]))
        constraintSets.append(HardConstraints(allergens: [.gluten, .dairy], dietRules: [.vegetarian]))
        constraintSets.append(HardConstraints(allergens: [.soy], dietRules: [.vegan], avoidedTags: [.spicy]))

        var stateSets: [Set<BodyState>] = [[]]
        for state in BodyState.allCases { stateSets.append([state]) }
        stateSets.append([.tired, .upsetStomach])
        stateSets.append([.postWorkout, .treat])
        var checked = 0
        for constraints in constraintSets {
            for states in stateSets {
                for mealType in MealType.allCases {
                    let ctx = DecideContext(profile: Profile(constraints: constraints), states: states, mealType: mealType)
                    for candidate in advisor.decide(ctx) {
                        let recipe = library.recipe(candidate.recipeID)!
                        let violations = ConstraintChecker.violations(recipe: recipe, constraints: constraints, db: db)
                        #expect(violations.isEmpty, "\(recipe.name) 违反了忌口：\(violations)")
                        checked += 1
                    }
                }
            }
        }
        #expect(checked > 500)
    }

    @Test func givesThreeDistinctOptionsByDefault() {
        let result = advisor.decide(DecideContext(profile: Profile(), mealType: .dinner))
        #expect(result.count == 3)
        #expect(Set(result.map(\.recipeID)).count == 3)
        for c in result { #expect(!c.reason.isEmpty) }
    }

    @Test func respectsTimeLimit() {
        let result = advisor.decide(DecideContext(profile: Profile(), mealType: .dinner, minutesAvailable: 15))
        #expect(!result.isEmpty)
        for c in result { #expect(c.minutes <= 15) }
    }

    @Test func upsetStomachGetsNothingSpicyOrHeavy() {
        var profile = Profile()
        profile.taste.spicy = 3
        profile.taste.richness = 2
        let result = advisor.decide(DecideContext(profile: profile, states: [.upsetStomach], mealType: .dinner))
        for c in result {
            let recipe = library.recipe(c.recipeID)!
            #expect(recipe.spicy == 0)
            #expect(recipe.richness < 2)
        }
        #expect(result.first?.reason.contains("肠胃") == true)
    }

    @Test func postWorkoutFavorsProtein() {
        let result = advisor.decide(DecideContext(profile: Profile(), states: [.postWorkout], mealType: .dinner))
        #expect((result.first?.nutrients.protein ?? 0) >= 30)
        #expect(result.first?.reason.contains("蛋白质") == true)
    }

    @Test func todaysIntakeChangesTheReason() {
        var profile = Profile()
        profile.goals.proteinTarget = 100
        let ctx = DecideContext(profile: profile, mealType: .dinner, eatenToday: Nutrients(kcal: 900, protein: 30))
        let result = advisor.decide(ctx)
        #expect(result.contains { $0.reason.contains("今天还差 70 克蛋白质") })
    }

    @Test func excludedAndDislikedNeverComeBack() {
        var profile = Profile()
        let first = advisor.decide(DecideContext(profile: profile, mealType: .dinner))
        profile.taste.dislikedRecipeIDs = [first[0].recipeID]
        let second = advisor.decide(DecideContext(profile: profile, mealType: .dinner, excludedRecipeIDs: [first[1].recipeID]))
        #expect(!second.contains { $0.recipeID == first[0].recipeID })
        #expect(!second.contains { $0.recipeID == first[1].recipeID })
    }

    @Test func equipmentFilterApplies() {
        var profile = Profile()
        profile.kitchen.equipment = [.pot]
        for c in advisor.decide(DecideContext(profile: profile, mealType: .dinner)) {
            #expect(library.recipe(c.recipeID)!.equipment.isSubset(of: [.pot]))
        }
    }

    @Test func breakfastGetsBreakfastRecipes() {
        let result = advisor.decide(DecideContext(profile: Profile(), mealType: .breakfast))
        #expect(!result.isEmpty)
        for c in result { #expect(library.recipe(c.recipeID)!.mealTypes.contains(.breakfast)) }
    }
}

@Suite struct TargetTests {
    @Test func defaultsWithoutBodyInfo() {
        let goals = TargetCalculator.goals(goal: .eatHealthy, body: BodyInfo())
        #expect(goals.kcalTarget == 2000)
        #expect(goals.waterTargetML == 1500)
    }

    @Test func waterDefaultsFollowGuideline() {
        #expect(TargetCalculator.waterTargetML(sex: .male) == 1700)
        #expect(TargetCalculator.waterTargetML(sex: .female) == 1500)
    }

    @Test func mifflinStJeor() {
        // 男，30 岁，175 厘米，70 公斤，轻度活动：基础代谢 1648.75，乘 1.375 约 2267，取整到 2250。
        let body = BodyInfo(sex: .male, age: 30, heightCM: 175, weightKG: 70, activity: .light)
        let maintain = TargetCalculator.goals(goal: .maintain, body: body)
        #expect(maintain.kcalTarget == 2250)
        #expect(maintain.proteinTarget == 85)
        let lose = TargetCalculator.goals(goal: .loseFat, body: body)
        #expect(lose.kcalTarget == 1950)
        #expect(lose.proteinTarget == 110)
    }

    @Test func neverGoesBelowFloor() {
        let body = BodyInfo(sex: .female, age: 60, heightCM: 150, weightKG: 42, activity: .sedentary)
        #expect(TargetCalculator.goals(goal: .loseFat, body: body).kcalTarget >= 1200)
    }
}

@Suite struct SummaryTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }

    @Test func daySummaryAddsMealsAndDrinks() {
        let cal = calendar
        let day = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12))!
        let yesterday = cal.date(byAdding: .day, value: -1, to: day)!
        let meals = [
            MealEntry(date: day, mealType: .lunch, source: .manual, items: [MealItemEntry(foodID: "rice", name: "米饭", grams: 200)]),
            MealEntry(date: yesterday, mealType: .lunch, source: .manual, items: [MealItemEntry(foodID: "rice", name: "米饭", grams: 500)]),
        ]
        let waters = [WaterEntry(date: day, ml: 250), WaterEntry(date: day, ml: 500, drink: .sugary)]
        let s = Summaries.summary(for: day, meals: meals, waters: waters, db: db, calendar: cal)
        #expect(s.mealCount == 1)
        #expect(s.waterML == 750)
        #expect(abs(s.intake.kcal - (232 + 215)) < 0.001)
    }

    @Test func weeklyReviewIsShort() {
        let cal = calendar
        let end = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 22))!
        let days: [DaySummary] = (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: -i, to: end)!
            return DaySummary(day: d, intake: Nutrients(kcal: 2600, protein: 30), waterML: 600, mealCount: 3, lastDinnerTime: d)
        }
        let sentences = WeeklyReviewer.review(days: days, goals: Goals(goal: .loseFat, kcalTarget: 1800, proteinTarget: 90, waterTargetML: 1500), calendar: cal)
        #expect(sentences.count <= 5)
        #expect(sentences.count >= 2)
        #expect(sentences.contains { $0.contains("蛋白质") })
    }

    @Test func weeklyReviewNeverSuggestsForbiddenFoods() {
        let days: [DaySummary] = (0..<5).map { i in
            DaySummary(day: Date().addingTimeInterval(Double(-i) * 86_400), intake: Nutrients(kcal: 1500, protein: 20), waterML: 1600, mealCount: 3)
        }
        let plain = WeeklyReviewer.review(days: days, goals: Goals()).joined()
        #expect(plain.contains("可以在早餐加一个鸡蛋或一杯酸奶"))
        let allergic = WeeklyReviewer.review(days: days, goals: Goals(), constraints: HardConstraints(allergens: [.egg, .dairy])).joined()
        #expect(!allergic.contains("鸡蛋") && !allergic.contains("酸奶"))
        #expect(allergic.contains("可以在早餐加一杯豆浆或一块豆腐"))
        let vegan = WeeklyReviewer.review(days: days, goals: Goals(), constraints: HardConstraints(allergens: [.soy], dietRules: [.vegan])).joined()
        #expect(vegan.contains("你能吃的高蛋白食物"))
    }

    @Test func weeklyReviewHandlesNoData() {
        let sentences = WeeklyReviewer.review(days: [DaySummary(day: Date())], goals: Goals())
        #expect(sentences.count == 1)
    }

    @Test func hidingCaloriesRemovesKcalFromReview() {
        let days = [DaySummary(day: Date(), intake: Nutrients(kcal: 2000, protein: 80), waterML: 1600, mealCount: 3)]
        let sentences = WeeklyReviewer.review(days: days, goals: Goals(), hideCalories: true)
        #expect(!sentences.contains { $0.contains("千卡") })
    }

    @Test func appVersionComparison() {
        #expect(AppVersion.isOlder("0.1.0", than: "1.0.0"))
        #expect(AppVersion.isOlder("1.0", than: "1.0.1"))
        #expect(AppVersion.isOlder("1.9.3", than: "1.10.0"))
        #expect(!AppVersion.isOlder("1.0.0", than: "1.0"))
        #expect(!AppVersion.isOlder("1.10.0", than: "1.9.3"))
        #expect(!AppVersion.isOlder("2.0", than: "1.99.99"))
        // 读不懂的版本号不挡人。
        #expect(!AppVersion.isOlder("1.0.0", than: ""))
        #expect(!AppVersion.isOlder("beta", than: "1.0.0"))
        #expect(!AppVersion.isOlder("1..0", than: "2.0"))
    }

    @Test func foodSearchMatchesNamesAndAliases() {
        #expect(db.search("番茄").contains { $0.id == "tomato" })
        #expect(db.search("鸡").first?.name.hasPrefix("鸡") == true)
        #expect(db.search("  ").count == db.foods.count)
    }
}
