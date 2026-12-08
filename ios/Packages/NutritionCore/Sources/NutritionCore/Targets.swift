import Foundation

/// 由身体信息和目标估算每日目标。都是估算，用户可以自行调整。
public enum TargetCalculator {
    /// 饮水默认值参考《中国居民膳食指南（2022）》：温和气候、低身体活动水平下，
    /// 成年男性 1,700 毫升，成年女性 1,500 毫升。
    public static func waterTargetML(sex: Sex?) -> Int {
        sex == .male ? 1700 : 1500
    }

    public static func goals(goal: GoalKind, body: BodyInfo) -> Goals {
        let water = waterTargetML(sex: body.sex)
        guard let sex = body.sex, let age = body.age, let height = body.heightCM, let weight = body.weightKG else {
            // 没有身体信息时用一组通用的默认值。
            let kcal = body.sex == .female ? 1800 : 2000
            let protein = body.sex == .female ? 55 : 65
            return Goals(goal: goal, kcalTarget: kcal, proteinTarget: protein, waterTargetML: water)
        }
        // Mifflin-St Jeor 公式估算基础代谢。
        let bmr = 10 * weight + 6.25 * height - 5 * Double(age) + (sex == .male ? 5 : -161)
        var kcal = bmr * body.activity.factor
        var proteinPerKG = 1.2
        switch goal {
        case .loseFat:
            kcal *= 0.85
            proteinPerKG = 1.6
        case .gainMuscle:
            kcal *= 1.10
            proteinPerKG = 1.8
        case .maintain, .eatHealthy:
            break
        }
        let floor: Double = sex == .male ? 1500 : 1200
        kcal = max(kcal, floor)
        let roundedKcal = Int((kcal / 50).rounded()) * 50
        let protein = Int((weight * proteinPerKG / 5).rounded()) * 5
        return Goals(goal: goal, kcalTarget: roundedKcal, proteinTarget: protein, waterTargetML: water)
    }
}
