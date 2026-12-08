import SwiftUI
import NutritionCore

/// 首次建档：不超过 12 步，全部是选项卡片，每一步都可以跳过。
struct OnboardingView: View {
    @Environment(AppStore.self) private var store
    @State private var step: Step = .welcome
    @State private var draft = Profile()
    @State private var consent: Bool?

    enum Step: Int, CaseIterable {
        case welcome, goal, consent, bodyInfo, allergens, diet, avoid, taste1, taste2, taste3, kitchen, summary
    }

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome {
                header
            }
            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .background(Theme.screen)
    }

    // MARK: 顶部与底部

    private var header: some View {
        HStack(spacing: 14) {
            Button {
                goBack()
            } label: {
                Image(systemName: "chevron.left").font(.body.weight(.semibold))
            }
            .accessibilityLabel("上一步")
            ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count - 1))
                .tint(Theme.accent)
            Button("跳过建档") {
                finish()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button(primaryTitle) {
                advance()
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.next")

            if step == .welcome {
                Button("先跳过，直接使用") {
                    finish()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("onboarding.skip")
            } else if step == .consent {
                Button("暂不同意") {
                    consent = false
                    draft.body = BodyInfo()
                    go(.allergens)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Theme.screen)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: return "开始建档"
        case .consent: return "同意并继续"
        case .summary: return "开始使用"
        default: return "下一步"
        }
    }

    // MARK: 流程

    private func go(_ next: Step) {
        withAnimation(.easeInOut(duration: 0.2)) { step = next }
    }

    private func advance() {
        switch step {
        case .consent:
            consent = true
            draft.body = BodyInfoEditor.withDefaults(draft.body)
            go(.bodyInfo)
        case .summary:
            finish()
        default:
            go(Step(rawValue: step.rawValue + 1) ?? .summary)
        }
    }

    private func goBack() {
        if step == .allergens, consent != true {
            go(.consent)
        } else {
            go(Step(rawValue: step.rawValue - 1) ?? .welcome)
        }
    }

    private func finish() {
        store.completeOnboarding(with: draft, healthConsent: consent)
    }

    private var estimatedGoals: Goals {
        TargetCalculator.goals(goal: draft.goals.goal, body: consent == true ? draft.body : BodyInfo())
    }

    // MARK: 每一步的内容

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            welcome
        case .goal:
            page("你的目标是什么", "目标决定每天的热量和蛋白质怎么分配。") {
                GoalPicker(goal: $draft.goals.goal)
            }
        case .consent:
            page("需要你单独同意一件事", "下面两类属于健康信息，收集前先征得你的同意。") {
                Card { HealthConsentText() }
            }
        case .bodyInfo:
            page("基本身体信息", "用来估算每日目标，之后可以随时修改。") {
                Card { BodyInfoEditor(info: $draft.body) }
            }
        case .allergens:
            page("对什么过敏", "选中的过敏原由规则逐项检查，任何推荐都不会包含。没有就直接下一步。") {
                AllergenEditor(constraints: $draft.constraints)
            }
        case .diet:
            page("有没有饮食方式上的要求", "可以多选，没有就直接下一步。") {
                DietRuleEditor(constraints: $draft.constraints)
            }
        case .avoid:
            page("有哪些东西不吃", "选中的食材不会出现在推荐里。") {
                AvoidEditor(constraints: $draft.constraints)
            }
        case .taste1:
            tastePage(TastePair.all[0])
        case .taste2:
            tastePage(TastePair.all[1])
        case .taste3:
            tastePage(TastePair.all[2])
        case .kitchen:
            page("你的厨房", "推荐会避开做不了的菜。") {
                Card { KitchenEditor(kitchen: $draft.kitchen) }
            }
        case .summary:
            summary
        }
    }

    private func page<Content: View>(_ title: String, _ subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            content()
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("🥗").font(.system(size: 64)).padding(.top, 40)
            VStack(alignment: .leading, spacing: 8) {
                Text("这顿吃什么，\n交给你的饮食助手").font(.largeTitle.bold())
                Text("花两三分钟建一份口味和忌口的画像，之后每一顿都按它来推荐。")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                Label("按口味、忌口和当下状态给出三个方案", systemImage: "fork.knife")
                Label("分步做菜，带计时和朗读", systemImage: "timer")
                Label("记录饮食和饮水，记录直接影响下一顿的推荐", systemImage: "chart.bar")
                Label("过敏和忌口由规则逐项校验", systemImage: "checkmark.shield")
            }
            .font(.subheadline)
            Text("本 App 提供的是饮食建议，不是医疗建议。热量和营养数值均为估算。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func tastePage(_ pair: TastePair) -> some View {
        page(pair.question, "凭直觉选，没有对错。两个都行就直接下一步。") {
            HStack(spacing: 12) {
                tasteOption(pair.left)
                tasteOption(pair.right)
            }
        }
    }

    private func tasteOption(_ option: TastePair.Option) -> some View {
        Button {
            option.apply(&draft.taste)
            advance()
        } label: {
            VStack(spacing: 10) {
                Text(option.emoji).font(.system(size: 54))
                Text(option.name).font(.headline).foregroundStyle(.primary)
                Text(option.caption).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var summary: some View {
        let goals = estimatedGoals
        return page("画像建好了", "下面是按你的信息估算的每日目标，可以在“我”里调整。") {
            Card {
                VStack(spacing: 14) {
                    summaryRow("热量", "\(goals.kcalTarget) 千卡", "flame")
                    Divider()
                    summaryRow("蛋白质", "\(goals.proteinTarget) 克", "bolt.heart")
                    Divider()
                    summaryRow("饮水", "\(goals.waterTargetML) 毫升", "drop")
                }
            }
            if !draft.constraints.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("忌口已生效", systemImage: "checkmark.shield").font(.headline)
                        Text(constraintSummary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Text(consent == true
                 ? "目标由身高、体重、年龄和活动量估算。"
                 : "没有身体信息，目标用的是通用默认值。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func summaryRow(_ title: String, _ value: String, _ symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Text(value).font(.headline).monospacedDigit()
        }
    }

    private var constraintSummary: String {
        let c = draft.constraints
        var parts: [String] = []
        if !c.allergens.isEmpty {
            parts.append("过敏：" + Allergen.allCases.filter(c.allergens.contains).map(\.label).joined(separator: "、"))
        }
        if !c.dietRules.isEmpty {
            parts.append(DietRule.allCases.filter(c.dietRules.contains).map(\.label).joined(separator: "、"))
        }
        let avoided = AvoidOption.all.filter { $0.isSelected(in: c) }.map(\.label)
        if !avoided.isEmpty {
            parts.append("不吃：" + avoided.joined(separator: "、"))
        }
        return parts.joined(separator: "\n")
    }
}
