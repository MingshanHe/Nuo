import Foundation

// MARK: - 菜系点菜指南

/// 一个菜系：怎么搜、怎么从店名和类型认出来、点菜时留意什么。
public struct GuideCuisine: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let emoji: String
    /// 对应画像里的口味偏好；没有对应的为空。
    public let profileCuisine: Cuisine?
    /// 这类店的典型辣度和浓淡。
    public let spicy: Int
    public let richness: Int
    /// 苹果地图的搜索词。
    public let appleQuery: String
    /// Google 地图的店铺类型。
    public let googleTypes: [String]
    /// 从店名认出菜系用的关键词，中英文都有。
    public let nameKeywords: [String]
    /// 卡片上的“留意”。
    public let caution: String
}

/// 这类店常见的一道菜。营养是一人份的常见做法估算，不是某一家店的菜单。
public struct GuideDish: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let cuisine: String
    public let name: String
    /// 一份的大致克数，记录时用。
    public let grams: Double
    /// 主要食材，忌口校验用。
    public let foods: [String]
    /// 食材以外带进来的标签：酱料里的大豆、麸质、鱼露等。
    public let tags: Set<FoodTag>
    public let kcal: Double
    public let protein: Double
    public let fat: Double
    public let carbs: Double
    public let spicy: Int
    /// 清淡的选择。
    public let light: Bool
    public let note: String?

    public var nutrients: Nutrients { Nutrients(kcal: kcal, protein: protein, fat: fat, carbs: carbs) }
}

public struct DishGuide: Codable, Sendable {
    public let version: Int
    public let source: String
    public let cuisines: [GuideCuisine]
    public let dishes: [GuideDish]

    /// 随 App 发布的指南。和服务端的 app/data/dish_guide.json 是同一份。
    public static let bundled: DishGuide = {
        guard let url = Bundle.module.url(forResource: "dish_guide", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let guide = try? JSONDecoder().decode(DishGuide.self, from: data) else {
            return DishGuide(version: 0, source: "", cuisines: [], dishes: [])
        }
        return guide
    }()

    /// 菜式换算成每 100 克的“食物”，记录和计算营养时用。与服务端 eat_out_foods 相同。
    static let foodsByID: [String: Food] = {
        let base = FoodDatabase.seed
        var result: [String: Food] = [:]
        for dish in bundled.dishes {
            let k = 100 / dish.grams
            var tags = dish.tags
            for id in dish.foods { tags.formUnion(base.baseFood(id)?.tags ?? []) }
            result[dish.id] = Food(id: dish.id, name: dish.name, category: .dish, kcal: dish.kcal * k,
                                   protein: dish.protein * k, fat: dish.fat * k, carbs: dish.carbs * k,
                                   tags: tags, aliases: [], source: "点菜指南估算")
        }
        return result
    }()

    public func cuisine(_ id: String) -> GuideCuisine? { cuisines.first { $0.id == id } }

    public func dishes(in cuisine: String) -> [GuideDish] { dishes.filter { $0.cuisine == cuisine } }

    /// 一道菜全部的标签：自身的，加上主要食材的。
    public func tags(of dish: GuideDish, db: FoodDatabase) -> Set<FoodTag> {
        dish.foods.reduce(into: dish.tags) { $0.formUnion(db.baseFood($1)?.tags ?? []) }
    }

    /// 这道菜有没有碰到忌口。主要食材查不到的一律不放行。
    public func allows(_ dish: GuideDish, constraints: HardConstraints, db: FoodDatabase) -> Bool {
        guard dish.foods.allSatisfy({ db.baseFood($0) != nil }) else { return false }
        if !constraints.avoidedFoodIDs.isDisjoint(with: dish.foods) { return false }
        let forbidden = Set(ConstraintChecker.forbiddenTags(constraints).keys)
        return tags(of: dish, db: db).isDisjoint(with: forbidden)
    }

    public func allowedDishes(in cuisine: String, constraints: HardConstraints, db: FoodDatabase) -> [GuideDish] {
        dishes(in: cuisine).filter { allows($0, constraints: constraints, db: db) }
    }

    /// 中餐里的细分菜系。Google 只标“中餐馆”时，用店名再分一次。
    static let chineseFamily: Set<String> = ["chinese", "cantonese", "sichuan", "hotpot", "noodles", "dumplings",
                                             "malatang", "taiwanese", "bbq_skewers"]

    /// 从店名和店铺类型认出菜系。认不出时为空，这家店不推荐。
    public func classify(name: String, types: [String]) -> GuideCuisine? {
        let lowered = name.lowercased()
        func byName(_ pool: [GuideCuisine]) -> GuideCuisine? {
            pool.first { c in c.nameKeywords.contains { lowered.contains($0.lowercased()) } }
        }
        let typeSet = Set(types)
        if typeSet.contains("chinese_restaurant") || typeSet.contains("chinese_noodle_restaurant") {
            let family = cuisines.filter { Self.chineseFamily.contains($0.id) && $0.id != "chinese" }
            if let hit = byName(family) { return hit }
        }
        // 具体的类型优先，例如 sushi_restaurant；“中餐馆”“快餐”这种宽泛的放在后面。
        let broad: Set<String> = ["chinese_restaurant", "fast_food_restaurant", "cafe", "restaurant"]
        if let hit = cuisines.first(where: { c in c.googleTypes.contains { typeSet.contains($0) && !broad.contains($0) } }) {
            return hit
        }
        if let hit = byName(cuisines) { return hit }
        return cuisines.first { c in c.googleTypes.contains { typeSet.contains($0) } }
    }
}

// MARK: - 店铺

public enum PlaceSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case apple, google
    public var id: String { rawValue }
    public var label: String { self == .apple ? "苹果地图" : "Google 地图" }
}

/// 找到的一家店。用 Google 地图时多出评分、人均和营业状态。店名和地址只在手机上展示，不上传、不保存。
public struct NearbyPlace: Identifiable, Hashable, Sendable {
    public var id: String { placeID }
    public let placeID: String
    public let source: PlaceSource
    public let name: String
    public let cuisineID: String
    public let distanceMeters: Double
    public let latitude: Double
    public let longitude: Double
    public let address: String?
    public let rating: Double?
    public let ratingCount: Int?
    public let priceLevel: Int?
    public let openNow: Bool?
    public let mapsURL: URL?

    public init(placeID: String, source: PlaceSource, name: String, cuisineID: String, distanceMeters: Double,
                latitude: Double, longitude: Double, address: String? = nil, rating: Double? = nil,
                ratingCount: Int? = nil, priceLevel: Int? = nil, openNow: Bool? = nil, mapsURL: URL? = nil) {
        self.placeID = placeID
        self.source = source
        self.name = name
        self.cuisineID = cuisineID
        self.distanceMeters = distanceMeters
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
        self.rating = rating
        self.ratingCount = ratingCount
        self.priceLevel = priceLevel
        self.openNow = openNow
        self.mapsURL = mapsURL
    }

    /// 步行分钟数，按每分钟 80 米。
    public var walkingMinutes: Int { max(1, Int((distanceMeters / 80).rounded())) }
}

/// 一家店的评分：自己的，和满人数之后的 Nuo 用户平均分。
public struct PlaceRatingSummary: Equatable, Sendable {
    public var myStars: Int?
    public var communityAverage: Double?
    public var communityCount: Int

    public init(myStars: Int? = nil, communityAverage: Double? = nil, communityCount: Int = 0) {
        self.myStars = myStars
        self.communityAverage = communityAverage
        self.communityCount = communityCount
    }
}

/// 评分的固定标签。没有文字评价。
public enum PlaceRatingTag: String, Codable, CaseIterable, Sendable, Identifiable {
    case healthyOptions, goodPortions, customizable, oilySalty, pricey
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .healthyOptions: return "健康选择多"
        case .goodPortions: return "分量合适"
        case .customizable: return "可以要求少油少盐"
        case .oilySalty: return "偏油偏咸"
        case .pricey: return "偏贵"
        }
    }
}

/// “换一批”的原因。进入画像，影响之后的排序。
public enum EatOutRerollReason: String, Codable, CaseIterable, Sendable, Identifiable {
    case tooFar, notThisCuisine, beenThere
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .tooFar: return "太远"
        case .notThisCuisine: return "不想吃这类"
        case .beenThere: return "去过了"
        }
    }
}

/// 出去吃的历史，存在手机上：最近吃过的菜系、否决过的。
public struct EatOutHistory: Codable, Equatable, Sendable {
    /// 菜系 → 最近一次去吃的时间。
    public var cuisineVisits: [String: Date]
    /// 菜系 → 最近一次说“不想吃这类”的时间。
    public var cuisineVetoes: [String: Date]
    /// 店铺编号（来源:编号）→ 说“去过了”的时间。
    public var placeVetoes: [String: Date]
    /// 说“太远”的次数，越多越偏向近的。
    public var tooFarCount: Int

    public init(cuisineVisits: [String: Date] = [:], cuisineVetoes: [String: Date] = [:],
                placeVetoes: [String: Date] = [:], tooFarCount: Int = 0) {
        self.cuisineVisits = cuisineVisits
        self.cuisineVetoes = cuisineVetoes
        self.placeVetoes = placeVetoes
        self.tooFarCount = tooFarCount
    }

    public static func placeKey(_ source: PlaceSource, _ placeID: String) -> String { "\(source.rawValue):\(placeID)" }

    public mutating func record(_ reason: EatOutRerollReason, place: NearbyPlace, now: Date = Date()) {
        switch reason {
        case .tooFar: tooFarCount = min(tooFarCount + 1, 5)
        case .notThisCuisine: cuisineVetoes[place.cuisineID] = now
        case .beenThere: placeVetoes[Self.placeKey(place.source, place.placeID)] = now
        }
    }

    public mutating func recordVisit(cuisine: String, now: Date = Date()) {
        cuisineVisits[cuisine] = now
    }
}

// MARK: - 推荐

public struct EatOutContext: Sendable {
    public var profile: Profile
    public var mealType: MealType
    public var eatenToday: Nutrients
    public var radiusMeters: Double
    public var history: EatOutHistory
    /// 店铺编号 → 评分。
    public var ratings: [String: PlaceRatingSummary]
    /// 这一轮已经给过、被换掉的店。
    public var excludedPlaceIDs: Set<String>
    /// 用户选了不看热量：理由里只说蛋白质。
    public var hideCalories: Bool
    public var now: Date

    public init(profile: Profile, mealType: MealType, eatenToday: Nutrients = .zero, radiusMeters: Double = 800,
                history: EatOutHistory = EatOutHistory(), ratings: [String: PlaceRatingSummary] = [:],
                excludedPlaceIDs: Set<String> = [], hideCalories: Bool = false, now: Date = Date()) {
        self.profile = profile
        self.mealType = mealType
        self.eatenToday = eatenToday
        self.radiusMeters = radiusMeters
        self.history = history
        self.ratings = ratings
        self.excludedPlaceIDs = excludedPlaceIDs
        self.hideCalories = hideCalories
        self.now = now
    }
}

/// 一张餐厅卡片。
public struct EatOutCard: Identifiable, Hashable, Sendable {
    public var id: String { place.id }
    public let place: NearbyPlace
    public let cuisine: GuideCuisine
    public let dishes: [GuideDish]
    /// 一句和画像有关的理由。先给规则写的，模型写的到了再替换。
    public var reason: String
    public var aiReason: Bool
    public let caution: String
    /// 画像里有过敏原：固定提示“请向店员确认”，不能关闭。
    public let allergyWarning: Bool
    public let score: Double

    public var nutrients: Nutrients { dishes.reduce(.zero) { $0 + $1.nutrients } }

    /// 出去吃的热量更难估，区间比在家做的宽：上下各 30%。
    public var kcalRange: ClosedRange<Int> { EatOutAdvisor.kcalRange(nutrients.kcal) }
}

public struct EatOutAdvisor: Sendable {
    public static let engineName = "local-eatout-v1"
    public static let rangeMargin = 0.3
    public static let allergyNotice = "过敏原请向店员确认"
    public static let menuNotice = "菜式是这类店的常见做法，以店内菜单为准"

    public let guide: DishGuide
    public let db: FoodDatabase

    public init(guide: DishGuide = .bundled, db: FoodDatabase = .seed) {
        self.guide = guide
        self.db = db
    }

    public static func kcalRange(_ kcal: Double) -> ClosedRange<Int> {
        let low = Int((kcal * (1 - rangeMargin) / 10).rounded()) * 10
        let high = Int((kcal * (1 + rangeMargin) / 10).rounded()) * 10
        return low...max(low, high)
    }

    /// 这一餐的热量额度，与在家做的算法一致。
    func mealBudget(_ ctx: EatOutContext) -> Double {
        let target = Double(ctx.profile.goals.kcalTarget)
        let share = target * ctx.mealType.kcalShare
        let remaining = target - ctx.eatenToday.kcal
        return max(min(share, remaining), share * 0.6)
    }

    func proteinGap(_ ctx: EatOutContext) -> Double {
        max(Double(ctx.profile.goals.proteinTarget) - ctx.eatenToday.protein, 0)
    }

    private func daysSince(_ date: Date?, _ now: Date) -> Double? {
        date.map { now.timeIntervalSince($0) / 86_400 }
    }

    /// 菜系的分数。可以吃的菜少于 3 道的菜系直接排除（返回空）。
    public func cuisineScore(_ cuisine: GuideCuisine, _ ctx: EatOutContext) -> Double? {
        let profile = ctx.profile
        let allowed = guide.allowedDishes(in: cuisine.id, constraints: profile.constraints, db: db)
        guard allowed.count >= 3 else { return nil }
        let tolerable = allowed.filter { $0.spicy <= profile.taste.spicy + 1 }
        guard tolerable.count >= 2 else { return nil }
        var score = 0.0
        if let liked = cuisine.profileCuisine, profile.taste.likedCuisines.contains(liked) { score += 2 }
        if cuisine.spicy > profile.taste.spicy + 1 { score -= 1.5 }
        if profile.constraints.avoidedTags.contains(.spicy), cuisine.spicy >= 2 { score -= 2 }
        score -= 0.4 * Double(abs(cuisine.richness - profile.taste.richness))
        let lightShare = Double(tolerable.filter(\.light).count) / Double(tolerable.count)
        switch profile.goals.goal {
        case .loseFat: score += 2 * lightShare
        case .eatHealthy, .maintain: score += lightShare
        case .gainMuscle: break
        }
        // 今天还差不少蛋白质时，偏向高蛋白的菜系。
        let gap = proteinGap(ctx)
        if gap > Double(profile.goals.proteinTarget) * 0.4, ctx.mealType != .snack {
            let best = tolerable.map(\.protein).sorted(by: >).prefix(2).reduce(0, +)
            score += min(best / 40, 1.5)
        }
        if !profile.constraints.dietRules.isDisjoint(with: [.vegetarian, .vegan]), cuisine.id == "vegetarian" { score += 2 }
        if let days = daysSince(ctx.history.cuisineVisits[cuisine.id], ctx.now), days < 3 { score -= 1.5 }
        if let days = daysSince(ctx.history.cuisineVetoes[cuisine.id], ctx.now), days < 14 { score -= 3 }
        // 同一天给同一个人的结果稳定，不同天轮换一点。
        let day = Int(ctx.now.timeIntervalSince1970 / 86_400)
        let seed = (cuisine.id + "\(day)").unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        score += Double(seed % 100) / 400
        return score
    }

    /// 选 4 到 6 个菜系去搜店。
    public func chooseCuisines(_ ctx: EatOutContext, count: Int = 5) -> [GuideCuisine] {
        guide.cuisines
            .compactMap { c in cuisineScore(c, ctx).map { (c, $0) } }
            .sorted { $0.1 > $1.1 }
            .prefix(count)
            .map(\.0)
    }

    /// 从指南里挑 2 到 3 个最合适的菜式：不碰忌口，辣度能接受，尽量补上今天的缺口又不超额度。
    public func pickDishes(_ cuisine: GuideCuisine, _ ctx: EatOutContext) -> [GuideDish] {
        let profile = ctx.profile
        let allowed = guide.allowedDishes(in: cuisine.id, constraints: profile.constraints, db: db)
        let spicyCap = profile.constraints.avoidedTags.contains(.spicy) ? 0 : profile.taste.spicy + 1
        let pool = allowed.filter { $0.spicy <= spicyCap }
        let budget = mealBudget(ctx)
        let gap = proteinGap(ctx)
        func score(_ d: GuideDish) -> Double {
            var s = min(d.protein, max(gap, 20)) / 10
            if d.light { s += profile.goals.goal == .loseFat ? 1.5 : 0.8 }
            if d.kcal > budget * 0.8 { s -= (d.kcal - budget * 0.8) / 150 }
            if profile.goals.goal == .gainMuscle { s += d.protein / 20 }
            return s
        }
        let ranked = pool.sorted { score($0) > score($1) }
        var picked: [GuideDish] = []
        var total = 0.0
        for dish in ranked where picked.count < 3 {
            // 第三道只在不超额度时加。
            if picked.count >= 2, total + dish.kcal > budget * 1.15 { continue }
            picked.append(dish)
            total += dish.kcal
        }
        return picked
    }

    /// 规则写的理由。模型没连上或次数用完时就用它。
    public func ruleReason(place: NearbyPlace, cuisine: GuideCuisine, dishes: [GuideDish], ctx: EatOutContext) -> String {
        let n = dishes.reduce(Nutrients.zero) { $0 + $1.nutrients }
        let range = Self.kcalRange(n.kcal)
        let names = dishes.prefix(2).map(\.name).joined(separator: "配")
        let gap = proteinGap(ctx)
        var lead: String
        if gap >= 20, n.protein >= 20 {
            lead = "今天还差 \(Int(gap)) 克蛋白质"
        } else if let liked = cuisine.profileCuisine, ctx.profile.taste.likedCuisines.contains(liked) {
            lead = "你偏好\(liked.label)口味"
        } else {
            lead = "步行约 \(place.walkingMinutes) 分钟"
        }
        let numbers = ctx.hideCalories ? "蛋白质约 \(Int(n.protein)) 克" : "约 \(range.lowerBound)–\(range.upperBound) 千卡、蛋白质 \(Int(n.protein)) 克"
        return "\(lead)；\(names)\(numbers)"
    }

    /// 给找到的店打分排序，出 3 到 5 张卡片。同一菜系最多两家。
    public func rank(_ places: [NearbyPlace], _ ctx: EatOutContext, count: Int = 5,
                     minCommunityCount: Int = 5) -> [EatOutCard] {
        var cuisineScores: [String: Double?] = [:]
        var cards: [EatOutCard] = []
        let distanceWeight = 2 + Double(ctx.history.tooFarCount) * 0.6
        for place in places {
            guard place.distanceMeters <= ctx.radiusMeters * 1.25 else { continue }
            guard !ctx.excludedPlaceIDs.contains(place.placeID) else { continue }
            if let days = daysSince(ctx.history.placeVetoes[EatOutHistory.placeKey(place.source, place.placeID)], ctx.now),
               days < 30 { continue }
            if place.openNow == false { continue }
            guard let cuisine = guide.cuisine(place.cuisineID) else { continue }
            if cuisineScores[cuisine.id] == nil { cuisineScores[cuisine.id] = cuisineScore(cuisine, ctx) }
            guard let base = cuisineScores[cuisine.id] ?? nil else { continue }
            let rating = ctx.ratings[place.placeID]
            if let mine = rating?.myStars, mine <= 2 { continue }
            var score = base - distanceWeight * place.distanceMeters / max(ctx.radiusMeters, 100)
            if let mine = rating?.myStars, mine >= 4 { score += 1.5 }
            if let avg = rating?.communityAverage, (rating?.communityCount ?? 0) >= minCommunityCount {
                score += (avg - 3) * 0.5
            }
            if place.openNow == true { score += 0.3 }
            if let r = place.rating, (place.ratingCount ?? 0) >= 20 { score += (r - 4) }
            let dishes = pickDishes(cuisine, ctx)
            guard dishes.count >= 2 else { continue }
            cards.append(EatOutCard(
                place: place, cuisine: cuisine, dishes: dishes,
                reason: ruleReason(place: place, cuisine: cuisine, dishes: dishes, ctx: ctx), aiReason: false,
                caution: dishes.compactMap(\.note).first.map { "\($0)。\(cuisine.caution)" } ?? cuisine.caution,
                allergyWarning: !ctx.profile.constraints.allergens.isEmpty, score: score))
        }
        var perCuisine: [String: Int] = [:]
        var result: [EatOutCard] = []
        for card in cards.sorted(by: { $0.score > $1.score }) where result.count < count {
            guard perCuisine[card.cuisine.id, default: 0] < 2 else { continue }
            perCuisine[card.cuisine.id, default: 0] += 1
            result.append(card)
        }
        return result
    }
}
