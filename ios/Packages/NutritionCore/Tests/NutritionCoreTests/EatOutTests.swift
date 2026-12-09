import Foundation
import Testing
@testable import NutritionCore

@Suite struct EatOutTests {
    let guide = DishGuide.bundled
    let advisor = EatOutAdvisor()
    let db = FoodDatabase.seed

    func place(_ id: String, _ cuisine: String, _ meters: Double, source: PlaceSource = .apple,
               openNow: Bool? = nil, rating: Double? = nil) -> NearbyPlace {
        NearbyPlace(placeID: id, source: source, name: "店 \(id)", cuisineID: cuisine, distanceMeters: meters,
                    latitude: 0, longitude: 0, rating: rating, ratingCount: rating == nil ? nil : 100, openNow: openNow)
    }

    func ctx(_ constraints: HardConstraints = HardConstraints(), taste: TastePreferences = TastePreferences(),
             goal: GoalKind = .eatHealthy) -> EatOutContext {
        EatOutContext(profile: Profile(constraints: constraints, taste: taste, goals: Goals(goal: goal)),
                      mealType: .dinner, radiusMeters: 800)
    }

    @Test func bundledGuideLoads() {
        #expect(guide.cuisines.count >= 25)
        #expect(guide.dishes.count >= 200)
        #expect(guide.dishes.allSatisfy { guide.cuisine($0.cuisine) != nil })
    }

    @Test func guideDishesCanBeLoggedButAreNotSearched() {
        let food = db.food("cantonese.white_cut_chicken")
        #expect(food?.category == .dish)
        #expect(food?.tags.contains(.poultry) == true)
        #expect(!db.search("白切鸡").contains { $0.id.contains(".") })
        let dish = guide.dishes.first { $0.id == "cantonese.white_cut_chicken" }!
        let n = NutritionCalculator.nutrients(foodID: dish.id, grams: dish.grams, db: db)
        #expect(abs(n.kcal - dish.kcal) < 0.5)
    }

    @Test func pickedDishesNeverBreakConstraints() {
        let cases: [HardConstraints] = [
            HardConstraints(allergens: [.peanut, .shellfish]),
            HardConstraints(allergens: [.egg, .dairy], dietRules: [.noPork]),
            HardConstraints(dietRules: [.vegan]),
            HardConstraints(dietRules: [.noPorkNoAlcohol], avoidedTags: [.cilantro]),
            HardConstraints(allergens: [.fish, .sesame], avoidedFoodIDs: ["eggplant", "shiitake"]),
        ]
        for constraints in cases {
            let forbidden = Set(ConstraintChecker.forbiddenTags(constraints).keys)
            let c = ctx(constraints)
            for cuisine in guide.cuisines {
                for dish in advisor.pickDishes(cuisine, c) {
                    #expect(guide.tags(of: dish, db: db).isDisjoint(with: forbidden), "\(dish.id)")
                    #expect(constraints.avoidedFoodIDs.isDisjoint(with: dish.foods), "\(dish.id)")
                }
            }
        }
    }

    @Test func cuisinesThatCannotBeMadeSafeAreSkipped() {
        let soyGluten = ctx(HardConstraints(allergens: [.soy, .gluten]))
        let chosen = Set(advisor.chooseCuisines(soyGluten, count: 30).map(\.id))
        #expect(!chosen.contains("noodles") && !chosen.contains("ramen"))
        #expect(advisor.chooseCuisines(ctx()).count == 5)
        let vegan = advisor.chooseCuisines(ctx(HardConstraints(dietRules: [.vegan])))
        #expect(vegan.first?.id == "vegetarian")
    }

    @Test func likedCuisinesComeFirst() {
        let taste = TastePreferences(spicy: 3, likedCuisines: [.sichuan])
        let chosen = advisor.chooseCuisines(ctx(taste: taste)).map(\.id)
        #expect(chosen.prefix(3).contains("sichuan"))
        let mild = advisor.chooseCuisines(ctx(HardConstraints(avoidedTags: [.spicy]), taste: TastePreferences(spicy: 0)))
        #expect(!mild.map(\.id).contains("sichuan"))
    }

    @Test func classifiesPlacesByTypeAndName() {
        #expect(guide.classify(name: "Sushi Zen", types: ["sushi_restaurant", "restaurant"])?.id == "sushi")
        #expect(guide.classify(name: "老四川", types: ["chinese_restaurant"])?.id == "sichuan")
        #expect(guide.classify(name: "Golden Dragon", types: ["chinese_restaurant"])?.id == "chinese")
        #expect(guide.classify(name: "Pho 88", types: ["restaurant"])?.id == "vietnamese")
        #expect(guide.classify(name: "Hardware Store", types: ["store"]) == nil)
    }

    @Test func rankingRespectsRatingsVetoesAndOpeningHours() {
        var c = ctx()
        let places = [
            place("a", "cantonese", 200), place("b", "cantonese", 300), place("c", "cantonese", 250),
            place("d", "japanese", 400, openNow: false), place("e", "salad", 500), place("f", "chinese", 2000),
            place("g", "italian", 300),
        ]
        c.ratings["g"] = PlaceRatingSummary(myStars: 1)
        c.history.placeVetoes[EatOutHistory.placeKey(.apple, "e")] = c.now
        let cards = advisor.rank(places, c)
        let ids = cards.map(\.place.placeID)
        #expect(!ids.contains("d"))   // 没在营业
        #expect(!ids.contains("e"))   // 去过了
        #expect(!ids.contains("f"))   // 太远
        #expect(!ids.contains("g"))   // 自己打过低分
        #expect(cards.filter { $0.cuisine.id == "cantonese" }.count == 2)
        for card in cards {
            #expect((2...3).contains(card.dishes.count))
            #expect(!card.reason.isEmpty && !card.caution.isEmpty)
            #expect(!card.allergyWarning)
        }
    }

    @Test func allergyWarningIsAlwaysShownWithAllergens() {
        let c = ctx(HardConstraints(allergens: [.peanut]))
        let cards = advisor.rank([place("a", "cantonese", 200), place("b", "japanese", 300)], c)
        #expect(!cards.isEmpty && cards.allSatisfy(\.allergyWarning))
    }

    @Test func eatOutRangeIsWiderThanHome() {
        let range = EatOutAdvisor.kcalRange(500)
        #expect(range == 350...650)
    }

    @Test func historyRecordsRerollReasons() {
        var history = EatOutHistory()
        let p = place("x", "thai", 300)
        history.record(.notThisCuisine, place: p)
        history.record(.beenThere, place: p)
        history.record(.tooFar, place: p)
        #expect(history.cuisineVetoes["thai"] != nil)
        #expect(history.placeVetoes["apple:x"] != nil)
        #expect(history.tooFarCount == 1)
        let thaiScore = EatOutAdvisor().cuisineScore(DishGuide.bundled.cuisine("thai")!, EatOutContext(
            profile: Profile(), mealType: .dinner, history: history))
        let plain = EatOutAdvisor().cuisineScore(DishGuide.bundled.cuisine("thai")!, EatOutContext(
            profile: Profile(), mealType: .dinner))
        #expect(thaiScore! < plain!)
    }
}
