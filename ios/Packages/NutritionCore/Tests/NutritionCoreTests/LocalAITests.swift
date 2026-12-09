import Foundation
import Testing
@testable import NutritionCore

/// 家用版：手机直接调用模型时的输出复核。
@Suite struct LocalAITests {
    let db = FoodDatabase.seed
    let advisor = LocalAdvisor()

    func ctx(_ constraints: HardConstraints = HardConstraints()) -> DecideContext {
        DecideContext(profile: Profile(constraints: constraints), mealType: .dinner, now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func mentionedFoodsAreFoundByNameAndAlias() {
        let ids = Set(AIText.foodsMentioned("可以加一个水煮蛋和一些虾仁", db: db).map(\.id))
        #expect(ids.contains("egg"))
        #expect(ids.contains("shrimp"))
        #expect(AIText.violations(in: "加点花生", constraints: HardConstraints(), db: db).isEmpty)
        #expect(!AIText.violations(in: "加点花生", constraints: HardConstraints(allergens: [.peanut]), db: db).isEmpty)
    }

    @Test func decideKeepsOnlyPoolPicksAndFillsWithRules() throws {
        let context = ctx()
        let pool = AIDecide.pool(context, advisor: advisor)
        try #require(pool.count >= 4)
        let output = try #require(AIJSON.decode(AIDecide.Output.self, from: """
        好的：```json
        {"candidates": [
          {"recipeID": "\(pool[1].recipeID)", "reason": "蛋白质足，适合晚餐"},
          {"recipeID": "made_up_recipe", "reason": "随便写的"},
          {"recipeID": "\(pool[1].recipeID)", "reason": "重复的"}
        ]}
        ```
        """))
        let outcome = AIDecide.accept(output, pool: pool, constraints: context.profile.constraints, advisor: advisor)
        #expect(outcome.candidates.count == 3)
        #expect(outcome.candidates[0].recipeID == pool[1].recipeID)
        #expect(outcome.candidates[0].reason == "蛋白质足，适合晚餐")
        #expect(outcome.aiCount == 1)
        #expect(Set(outcome.candidates.map(\.recipeID)).count == 3)
        #expect(outcome.candidates.allSatisfy { c in pool.contains { $0.recipeID == c.recipeID } })
    }

    @Test func decideReasonMentioningAllergenFallsBackToRuleReason() throws {
        let context = ctx(HardConstraints(allergens: [.peanut]))
        let pool = AIDecide.pool(context, advisor: advisor)
        try #require(!pool.isEmpty)
        let output = AIDecide.Output(candidates: [.init(recipeID: pool[0].recipeID, reason: "撒点花生更香")])
        let outcome = AIDecide.accept(output, pool: pool, constraints: context.profile.constraints, advisor: advisor)
        #expect(outcome.candidates.first?.reason == pool[0].reason)
        #expect(outcome.aiCount == 0)
        #expect(AIDecide.accept(nil, pool: pool, constraints: context.profile.constraints, advisor: advisor).candidates.count
                == min(3, pool.count))
    }

    @Test func decidePromptListsOnlyPoolAndConstraints() {
        let context = ctx(HardConstraints(allergens: [.shellfish]))
        let pool = AIDecide.pool(context, advisor: advisor)
        let prompt = AIDecide.prompt(context, pool: pool, advisor: advisor, reroll: "太辣")
        #expect(pool.allSatisfy { prompt.contains("recipeID=\($0.recipeID)") })
        #expect(prompt.contains("太辣"))
        #expect(!prompt.contains("没有特别的忌口"))
    }

    @Test func eatOutReasonsAreChecked() throws {
        let guide = DishGuide.bundled
        let cuisine = try #require(guide.cuisines.first)
        let own = Array(guide.dishes(in: cuisine.id).prefix(2))
        let other = try #require(guide.dishes.first { !own.map(\.id).contains($0.id) && $0.name.count >= 3 })
        let places = [AIEatOut.Place(key: "p0", cuisine: cuisine, distanceMeters: 300, dishes: own),
                      AIEatOut.Place(key: "p1", cuisine: cuisine, distanceMeters: 500, dishes: own),
                      AIEatOut.Place(key: "p2", cuisine: cuisine, distanceMeters: 700, dishes: own)]
        let output = AIEatOut.Output(reasons: [
            .init(key: "p0", reason: "蛋白质够，离得近"),
            .init(key: "p1", reason: "可以点\(other.name)"),
            .init(key: "p2", reason: String(repeating: "长", count: 80)),
            .init(key: "p9", reason: "不存在的店"),
        ])
        let reasons = AIEatOut.accept(output, places: places, constraints: HardConstraints(), db: db, guide: guide)
        #expect(reasons == ["p0": "蛋白质够，离得近"])
        let prompt = AIEatOut.prompt(places: places, profile: Profile(), mealType: .lunch, eaten: Nutrients())
        #expect(prompt.contains("key=p0"))
    }

    @Test func cookAnswerRejectsForbiddenFoods() {
        let c = HardConstraints(allergens: [.egg])
        let bad = AICook.accept(AICook.Output(answer: "可以用鸡蛋代替"), constraints: c, db: db)
        #expect(bad.answer == nil)
        #expect(bad.problem.contains("鸡蛋"))
        #expect(AICook.accept(AICook.Output(answer: "  火小一点，炒到断生。 "), constraints: c, db: db).answer == "火小一点，炒到断生。")
        #expect(AICook.accept(nil, constraints: c, db: db).answer == nil)
    }

    @Test func weeklyRejectsNewNumbersAndLongText() {
        let facts = ["这一周有 5 天做了记录，平均每天蛋白质约 60 克。", "饮水达标 3 天，可以把杯子放在手边。"]
        let c = HardConstraints()
        #expect(AIWeekly.accept(AIWeekly.Output(sentences: ["这周记了 5 天。", "蛋白质平均 60 克。"]), facts: facts, constraints: c, db: db) != nil)
        #expect(AIWeekly.accept(AIWeekly.Output(sentences: ["这周记了 6 天。"]), facts: facts, constraints: c, db: db) == nil)
        #expect(AIWeekly.accept(AIWeekly.Output(sentences: Array(repeating: "好。", count: 6)), facts: facts, constraints: c, db: db) == nil)
        #expect(AIWeekly.accept(AIWeekly.Output(sentences: []), facts: facts, constraints: c, db: db) == nil)
    }

    @Test func visionMatchesCatalogAndClampsValues() throws {
        let output = try #require(AIJSON.decode(AIVision.Output.self, from: """
        {"isFood": true, "items": [
          {"name": "鸡蛋", "grams": 5000, "method": "boiled", "confidence": 1.4, "hiddenOil": false},
          {"name": "外星水果", "grams": 0, "method": "asIs", "confidence": 0.2, "hiddenOil": false}
        ]}
        """))
        let items = AIVision.draft(output, constraints: HardConstraints(allergens: [.egg]), db: db)
        #expect(items.count == 2)
        #expect(items[0].foodID == "egg")
        #expect(items[0].grams == 2000)
        #expect(items[0].confidence == 1)
        #expect(items[0].warning != nil)
        #expect(items[1].foodID == nil)
        #expect(items[1].grams == 1)
        #expect(AIVision.draft(AIVision.Output(isFood: false, items: output.items), constraints: HardConstraints(), db: db).isEmpty)
    }

    @Test func similarityIsSymmetricAndBounded() {
        #expect(AIVision.similarity("番茄炒蛋", "番茄炒蛋") == 1)
        #expect(AIVision.similarity("abc", "xyz") == 0)
        #expect(abs(AIVision.similarity("西红柿炒蛋", "番茄炒蛋") - AIVision.similarity("番茄炒蛋", "西红柿炒蛋")) < 1e-9)
    }

    @Test func schemasAreValidJSON() throws {
        for schema in [AISchemas.decide, AISchemas.cook, AISchemas.weekly, AISchemas.eatOut, AISchemas.vision, AISchemas.ping] {
            _ = try JSONSerialization.data(withJSONObject: schema)
        }
        #expect(AIPrompts.vision(db: db).contains("鸡蛋"))
    }

    @Test func usageCost() {
        let day = AIUsageDay(day: "2026-12-09", calls: 2, inputTokens: 1_000_000, outputTokens: 200_000)
        #expect(abs(day.cost(inputPrice: 5, outputPrice: 25) - 10) < 1e-9)
    }
}
