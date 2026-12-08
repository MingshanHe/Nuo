import Foundation
import NutritionCore

extension AppStore {
    /// 演示数据：一份建好的画像和一周的记录。用启动参数 `-demoData` 载入，界面测试和截图用。
    func seedDemoData() {
        guard meals.isEmpty else { return }
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)

        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }

        setHealthConsent(true)

        var demo = Profile()
        demo.constraints.allergens = [.peanut]
        demo.constraints.avoidedTags = [.cilantro]
        demo.taste = TastePreferences(spicy: 1, richness: 1, likedCuisines: [.home, .western])
        demo.body = BodyInfo(sex: .female, age: 29, heightCM: 165, weightKG: 58, activity: .light)
        demo.kitchen = Kitchen(skill: 1, equipment: [.wok, .pot, .steamer, .riceCooker, .airFryer])
        demo.goals = TargetCalculator.goals(goal: .loseFat, body: demo.body)
        demo.onboardingDone = true
        profile = demo

        func item(_ foodID: String, _ grams: Double, _ method: CookingMethod = .asIs) -> MealItemEntry {
            MealItemEntry(foodID: foodID, name: db.food(foodID)?.name ?? foodID, grams: grams, method: method)
        }

        // 过去六天：每天三餐。
        let dinners = ["chicken_broccoli_rice", "tomato_egg_noodles", "shrimp_broccoli", "tofu_greens_stirfry", "salmon_quinoa_bowl", "pepper_pork_rice"]
        for offset in 1...6 {
            save(meal: MealEntry(date: at(offset, 8, 10), mealType: .breakfast, source: .manual, items: [
                item("wholewheat_bread", 70), item("egg", 55, .boiled), item("milk", 250),
            ]))
            save(meal: MealEntry(date: at(offset, 12, 30), mealType: .lunch, source: .manual, items: [
                item("rice", 180), item("chicken_thigh", 120, .braised), item("choy_sum", 150, .stirFried),
            ]))
            if let recipe = library.recipe(dinners[(offset - 1) % dinners.count]) {
                // 第 2 天和第 4 天的晚餐偏晚，回顾里会提到。
                let hour = offset % 2 == 0 ? 21 : 19
                save(meal: MealEntry.fromRecipe(recipe, servings: 1, mealType: .dinner, date: at(offset, hour, 15), db: db))
            }
            let waterTotal = [1700, 1200, 1600, 900, 1500, 1750][offset - 1]
            var remaining = waterTotal
            var hour = 9
            while remaining > 0 {
                let ml = min(remaining, 300)
                addWater(ml: ml, drink: .water, date: at(offset, hour, 20))
                remaining -= ml
                hour += 2
            }
        }

        // 今天：早餐和午餐已记录。
        save(meal: MealEntry(date: at(0, 8, 5), mealType: .breakfast, source: .manual, items: [
            item("oats", 40), item("yogurt", 200), item("banana", 80),
        ]))
        save(meal: MealEntry(date: at(0, 12, 20), mealType: .lunch, source: .manual, items: [
            item("rice", 150), item("tomato", 150, .stirFried), item("egg", 110, .stirFried),
        ]))
        addWater(ml: 250, date: at(0, 9, 0))
        addWater(ml: 500, date: at(0, 11, 0))
        addWater(ml: 300, drink: .tea, date: at(0, 14, 0))

        for (offset, kg) in [(6, 58.6), (4, 58.4), (2, 58.1), (0, 58.0)] {
            addWeight(kg: kg, date: at(offset, 7, 30))
        }

        setTodayStates([.postWorkout])
    }
}
