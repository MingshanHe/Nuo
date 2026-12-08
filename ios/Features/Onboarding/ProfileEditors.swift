import SwiftUI
import NutritionCore

// 画像的各个编辑组件。首次建档和“我”里的修改共用这一套。

struct OptionCard: View {
    let title: String
    var caption: String? = nil
    var emoji: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let emoji {
                    Text(emoji).font(.title2)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    if let caption {
                        Text(caption).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(selected ? Theme.accent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GoalPicker: View {
    @Binding var goal: GoalKind

    var body: some View {
        VStack(spacing: 10) {
            ForEach(GoalKind.allCases) { kind in
                OptionCard(title: kind.label, caption: kind.caption, selected: goal == kind) {
                    goal = kind
                }
            }
        }
    }
}

struct BodyInfoEditor: View {
    @Binding var info: BodyInfo

    static let defaultAge = 28
    static let defaultHeight = 168.0
    static let defaultWeight = 62.0

    /// 进入编辑前把空值补成默认值，这样滑块有起点。
    static func withDefaults(_ info: BodyInfo) -> BodyInfo {
        var filled = info
        if filled.age == nil { filled.age = defaultAge }
        if filled.heightCM == nil { filled.heightCM = defaultHeight }
        if filled.weightKG == nil { filled.weightKG = defaultWeight }
        return filled
    }

    private var age: Binding<Int> {
        Binding(get: { info.age ?? Self.defaultAge }, set: { info.age = $0 })
    }

    private var height: Binding<Double> {
        Binding(get: { info.heightCM ?? Self.defaultHeight }, set: { info.heightCM = $0 })
    }

    private var weight: Binding<Double> {
        Binding(get: { info.weightKG ?? Self.defaultWeight }, set: { info.weightKG = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("性别").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(Sex.allCases) { sex in
                        Chip(title: sex.label, selected: info.sex == sex) { info.sex = sex }
                    }
                }
            }
            Stepper(value: age, in: 14...90) {
                Text("年龄　\(age.wrappedValue) 岁")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("身高　\(Int(height.wrappedValue)) 厘米")
                Slider(value: height, in: 140...205, step: 1)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("体重　\(String(format: "%.1f", weight.wrappedValue)) 公斤")
                Slider(value: weight, in: 35...150, step: 0.5)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("日常活动量").font(.subheadline).foregroundStyle(.secondary)
                FlowLayout(spacing: 8) {
                    ForEach(ActivityLevel.allCases) { level in
                        Chip(title: level.label, selected: info.activity == level) { info.activity = level }
                    }
                }
                Text(info.activity.caption).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct AllergenEditor: View {
    @Binding var constraints: HardConstraints

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(Allergen.allCases) { allergen in
                Chip(title: allergen.label, selected: constraints.allergens.contains(allergen), tint: Theme.protein) {
                    if constraints.allergens.contains(allergen) {
                        constraints.allergens.remove(allergen)
                    } else {
                        constraints.allergens.insert(allergen)
                    }
                }
            }
        }
    }
}

struct DietRuleEditor: View {
    @Binding var constraints: HardConstraints

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(DietRule.allCases) { rule in
                Chip(title: rule.label, selected: constraints.dietRules.contains(rule)) {
                    if constraints.dietRules.contains(rule) {
                        constraints.dietRules.remove(rule)
                    } else {
                        constraints.dietRules.insert(rule)
                    }
                }
            }
        }
    }
}

struct AvoidEditor: View {
    @Binding var constraints: HardConstraints

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(AvoidOption.all) { option in
                Chip(title: option.label, selected: option.isSelected(in: constraints)) {
                    option.toggle(in: &constraints)
                }
            }
        }
    }
}

struct TasteEditor: View {
    @Binding var taste: TastePreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("能吃多辣").font(.subheadline).foregroundStyle(.secondary)
                Picker("辣度", selection: $taste.spicy) {
                    ForEach(0..<TastePreferences.spicyLabels.count, id: \.self) { level in
                        Text(TastePreferences.spicyLabels[level]).tag(level)
                    }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("口味浓淡").font(.subheadline).foregroundStyle(.secondary)
                Picker("浓淡", selection: $taste.richness) {
                    ForEach(0..<TastePreferences.richnessLabels.count, id: \.self) { level in
                        Text(TastePreferences.richnessLabels[level]).tag(level)
                    }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("偏好的菜系").font(.subheadline).foregroundStyle(.secondary)
                FlowLayout(spacing: 8) {
                    ForEach(Cuisine.allCases) { cuisine in
                        Chip(title: cuisine.label, selected: taste.likedCuisines.contains(cuisine)) {
                            if taste.likedCuisines.contains(cuisine) {
                                taste.likedCuisines.remove(cuisine)
                            } else {
                                taste.likedCuisines.insert(cuisine)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct KitchenEditor: View {
    @Binding var kitchen: Kitchen

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("做饭水平").font(.subheadline).foregroundStyle(.secondary)
                Picker("做饭水平", selection: $kitchen.skill) {
                    ForEach(1...Kitchen.skillLabels.count, id: \.self) { level in
                        Text(Kitchen.skillLabels[level - 1]).tag(level)
                    }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("家里有的厨具").font(.subheadline).foregroundStyle(.secondary)
                FlowLayout(spacing: 8) {
                    ForEach(Equipment.allCases) { item in
                        Chip(title: item.label, selected: kitchen.equipment.contains(item)) {
                            if kitchen.equipment.contains(item) {
                                kitchen.equipment.remove(item)
                            } else {
                                kitchen.equipment.insert(item)
                            }
                        }
                    }
                }
                Text("不选表示不按厨具筛选。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// 健康信息单独同意的说明文字。
struct HealthConsentText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("身高、体重、年龄和性别，用来估算每日的热量与蛋白质目标。", systemImage: "figure")
            Label("当下的身体状态（如疲惫、肠胃不舒服），用来调整这一顿的推荐。", systemImage: "heart.text.square")
            Label("这些信息现在只保存在这台设备上。你可以随时在“我”里撤回同意，撤回后会一并删除。", systemImage: "lock.shield")
            Label("不同意也可以使用，只是目标用通用默认值，推荐不参考身体状态。", systemImage: "hand.raised")
        }
        .font(.subheadline)
        .labelStyle(ConsentLabelStyle())
    }
}

private struct ConsentLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 10) {
            configuration.icon.foregroundStyle(Theme.accent).frame(width: 24)
            configuration.title
        }
    }
}
