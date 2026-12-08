import Foundation

/// 每周回顾：不超过五句话，指出一到两个可以改的地方。
/// 这里是规则生成的版本；接入后端后由模型改写，但数字仍来自这里。
public enum WeeklyReviewer {
    /// 蛋白质不够时建议加的东西，按顺序取用户可以吃的。与后端的列表一致。
    static let proteinAdditions: [(foodID: String, label: String)] = [
        ("egg", "一个鸡蛋"), ("yogurt", "一杯酸奶"), ("soy_milk", "一杯豆浆"), ("tofu_firm", "一块豆腐"),
    ]

    /// 建议里的食物也要过忌口：对鸡蛋过敏的人不能建议加鸡蛋。
    static func proteinAddition(constraints: HardConstraints, db: FoodDatabase) -> String {
        let options = proteinAdditions
            .filter { ConstraintChecker.violations(foodIDs: [$0.foodID], constraints: constraints, db: db).isEmpty }
            .map { $0.label }
        guard !options.isEmpty else { return "可以每餐多加一份你能吃的高蛋白食物" }
        return "可以在早餐加" + options.prefix(2).joined(separator: "或")
    }

    public static func review(days: [DaySummary], goals: Goals, hideCalories: Bool = false,
                              constraints: HardConstraints = HardConstraints(), db: FoodDatabase = .seed,
                              calendar: Calendar = .current) -> [String] {
        let logged = days.filter { $0.mealCount > 0 }
        guard !logged.isEmpty else {
            return ["这一周还没有饮食记录。先从记一餐开始，漏了可以随时补记。"]
        }

        var sentences: [String] = []
        let n = Double(logged.count)
        let avgKcal = logged.reduce(0) { $0 + $1.intake.kcal } / n
        let avgProtein = logged.reduce(0) { $0 + $1.intake.protein } / n

        if hideCalories {
            sentences.append("这一周有 \(logged.count) 天做了记录，平均每天蛋白质约 \(Int(avgProtein.rounded())) 克。")
        } else {
            sentences.append("这一周有 \(logged.count) 天做了记录，平均每天约 \(Int((avgKcal / 10).rounded()) * 10) 千卡、蛋白质约 \(Int(avgProtein.rounded())) 克（均为估算）。")
        }

        var suggestions: [String] = []

        let proteinTarget = Double(goals.proteinTarget)
        let lowProteinDays = logged.filter { $0.intake.protein < proteinTarget * 0.8 }.count
        if lowProteinDays * 2 >= logged.count, lowProteinDays >= 2 {
            suggestions.append("有 \(lowProteinDays) 天蛋白质不到目标的八成，\(proteinAddition(constraints: constraints, db: db))。")
        }

        let waterDays = days.filter { $0.waterML >= goals.waterTargetML }.count
        if waterDays * 2 < days.count {
            suggestions.append("饮水达标 \(waterDays) 天，可以把杯子放在手边，或打开饮水提醒。")
        } else {
            sentences.append("饮水有 \(waterDays) 天达标，保持住。")
        }

        let lateDinners = days.compactMap(\.lastDinnerTime).filter { calendar.component(.hour, from: $0) >= 21 }.count
        if lateDinners >= 3 {
            suggestions.append("有 \(lateDinners) 天晚餐在九点以后，试着提前半小时。")
        }

        if !hideCalories {
            let target = Double(goals.kcalTarget)
            if goals.goal == .loseFat, avgKcal > target * 1.1 {
                suggestions.append("平均摄入比目标高一成以上，可以先从含糖饮料和炒菜用油减起。")
            } else if goals.goal == .gainMuscle, avgKcal < target * 0.9 {
                suggestions.append("平均摄入比目标低一成以上，增肌期可以每餐多加半碗主食。")
            }
        }

        sentences.append(contentsOf: suggestions.prefix(2))
        if suggestions.isEmpty {
            sentences.append("整体比较均衡，下周照这个节奏来就好。")
        }
        return Array(sentences.prefix(5))
    }
}
