import SwiftUI
import AVFoundation
import NutritionCore

/// 朗读步骤。
final class StepSpeaker {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}

/// 全屏的做菜模式：一次一步，大字，每步带计时，可以朗读。
struct CookModeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let recipe: Recipe
    let servings: Int
    var recommendationID: UUID? = nil

    @State private var index = 0
    @State private var timerEnd: Date?
    @State private var timerTotal = 0
    @State private var timerFinished = false
    @State private var now = Date()
    @State private var voiceOn = false
    @State private var showIngredients = false
    @State private var finished = false
    @State private var logMeal = true
    @State private var rating: FeedbackAction?
    @State private var speaker = StepSpeaker()

    private let ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var step: RecipeStep { recipe.steps[min(index, recipe.steps.count - 1)] }
    private var isLastStep: Bool { index >= recipe.steps.count - 1 }

    private var remainingSeconds: Int {
        guard let timerEnd else { return 0 }
        return max(0, Int(timerEnd.timeIntervalSince(now).rounded(.up)))
    }

    var body: some View {
        Group {
            if finished {
                finishView
            } else {
                stepView
            }
        }
        .background(Theme.screen)
        .onReceive(ticker) { date in
            now = date
            if let end = timerEnd, date >= end {
                timerEnd = nil
                timerFinished = true
                if voiceOn { speaker.speak("时间到") }
            }
        }
        .onAppear {
            // 做菜时屏幕保持常亮。
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            speaker.stop()
            CookTimerNotifier.cancel()
        }
        .sheet(isPresented: $showIngredients) {
            ingredientsSheet
        }
        .sensoryFeedback(.success, trigger: timerFinished)
    }

    // MARK: 分步

    private var stepView: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                }
                .accessibilityLabel("退出做菜模式")
                .accessibilityIdentifier("cook.close")
                Spacer()
                Text("第 \(index + 1) / \(recipe.steps.count) 步").font(.subheadline.weight(.medium))
                Spacer()
                Button {
                    voiceOn.toggle()
                    if voiceOn {
                        speaker.speak(step.text)
                    } else {
                        speaker.stop()
                    }
                } label: {
                    Image(systemName: voiceOn ? "speaker.wave.2.fill" : "speaker.slash")
                }
                .accessibilityLabel(voiceOn ? "关闭朗读" : "打开朗读")
                Button {
                    showIngredients = true
                } label: {
                    Image(systemName: "list.bullet")
                }
                .accessibilityLabel("查看食材")
                .padding(.leading, 12)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            ProgressView(value: Double(index + 1), total: Double(recipe.steps.count))
                .tint(Theme.accent)
                .padding(.horizontal, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(step.text)
                        .font(.title.weight(.semibold))
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("cook.stepText")
                    if let seconds = step.timerSeconds {
                        timerBlock(seconds)
                    }
                }
                .padding(24)
            }

            HStack(spacing: 10) {
                Button("上一步") {
                    move(to: index - 1)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(index == 0)
                .opacity(index == 0 ? 0.4 : 1)

                Button(isLastStep ? "做完了" : "下一步") {
                    if isLastStep {
                        stopTimer()
                        speaker.stop()
                        withAnimation { finished = true }
                    } else {
                        move(to: index + 1)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("cook.next")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func timerBlock(_ seconds: Int) -> some View {
        Card {
            if timerEnd != nil {
                VStack(spacing: 12) {
                    Text(Fmt.duration(remainingSeconds))
                        .font(.system(size: 56, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                    ProgressView(value: Double(timerTotal - remainingSeconds), total: Double(max(timerTotal, 1)))
                        .tint(Theme.warm)
                    Button("取消计时") {
                        stopTimer()
                    }
                    .font(.subheadline)
                }
            } else if timerFinished {
                HStack {
                    Label("时间到", systemImage: "bell.fill").font(.headline).foregroundStyle(Theme.warm)
                    Spacer()
                    Button("再来一次") {
                        startTimer(seconds)
                    }
                    .font(.subheadline)
                }
            } else {
                Button {
                    startTimer(seconds)
                } label: {
                    Label("开始计时 \(Fmt.minutes(seconds))", systemImage: "timer")
                        .font(.headline)
                        .foregroundStyle(Theme.warm)
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("cook.startTimer")
            }
        }
    }

    private func move(to newIndex: Int) {
        guard recipe.steps.indices.contains(newIndex) else { return }
        stopTimer()
        timerFinished = false
        withAnimation(.easeInOut(duration: 0.2)) { index = newIndex }
        if voiceOn { speaker.speak(recipe.steps[newIndex].text) }
    }

    private func startTimer(_ seconds: Int) {
        timerFinished = false
        timerTotal = seconds
        now = Date()
        timerEnd = now.addingTimeInterval(TimeInterval(seconds))
        CookTimerNotifier.schedule(after: seconds, stepText: step.text)
    }

    private func stopTimer() {
        timerEnd = nil
        CookTimerNotifier.cancel()
    }

    // MARK: 食材

    private var ingredientsSheet: some View {
        NavigationStack {
            List {
                Section("\(servings) 人份") {
                    ForEach(recipe.ingredients) { ingredient in
                        IngredientRow(ingredient: ingredient, servings: servings, food: store.db.food(ingredient.foodID))
                    }
                }
                Section("调味") {
                    Text(recipe.seasonings)
                }
                if let tip = recipe.tip {
                    Section("小贴士") {
                        Text(tip)
                    }
                }
                Section {
                    Label("做菜过程中的追问（比如“能不能改用空气炸锅”）需要接入后端的模型，后续版本提供。", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("食材与用量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showIngredients = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 做完

    private var finishView: some View {
        VStack(spacing: 22) {
            Spacer()
            Text("🎉").font(.system(size: 72))
            Text("做完了").font(.largeTitle.bold())
            Text(recipe.name).font(.title3).foregroundStyle(.secondary)

            Card {
                VStack(alignment: .leading, spacing: 14) {
                    Text("味道怎么样").font(.headline)
                    HStack(spacing: 8) {
                        Chip(title: "好吃", systemImage: "hand.thumbsup", selected: rating == .liked) {
                            rating = rating == .liked ? nil : .liked
                        }
                        Chip(title: "不喜欢", systemImage: "hand.thumbsdown", selected: rating == .disliked, tint: Theme.protein) {
                            rating = rating == .disliked ? nil : .disliked
                        }
                    }
                    Divider()
                    Toggle("把我吃的一人份记到今天", isOn: $logMeal)
                }
            }
            .padding(.horizontal, 20)

            Spacer()
            Button("完成") {
                if let rating {
                    store.record(rating, recipeID: recipe.id, recommendationID: recommendationID)
                }
                if logMeal {
                    store.logRecipe(recipe, servings: 1)
                }
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityIdentifier("cook.done")
        }
    }
}
