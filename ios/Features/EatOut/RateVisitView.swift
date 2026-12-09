import SwiftUI
import NutritionCore

/// 吃完之后：打 1 到 5 星，选几个固定标签，再把吃的菜式按估算值记进当天。没有文字评价。
struct RateVisitView: View {
    let visit: PendingVisit

    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @Environment(\.dismiss) private var dismiss

    @State private var stars = 0
    @State private var tags: Set<PlaceRatingTag> = []
    @State private var share = true
    @State private var eaten: Set<String> = []
    @State private var saving = false
    @State private var message: String?

    private var guide: DishGuide { DishGuide.bundled }
    private var cuisine: GuideCuisine? { guide.cuisine(visit.cuisineID) }
    private var dishes: [GuideDish] { visit.dishIDs.compactMap { id in guide.dishes.first { $0.id == id } } }
    private var title: String { visit.appleName ?? "那家\(cuisine?.name ?? "店")" }
    /// 只有 Apple 登录的账户评分才计入平均分；游客的只影响自己的推荐。
    private var counted: Bool { backend.isSignedIn }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        ForEach(1...5, id: \.self) { value in
                            Button {
                                stars = value
                            } label: {
                                Image(systemName: value <= stars ? "star.fill" : "star")
                                    .font(.title)
                                    .foregroundStyle(value <= stars ? Theme.warm : .secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(value) 星")
                            .accessibilityIdentifier("rate.star.\(value)")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    FlowLayout(spacing: 8) {
                        ForEach(PlaceRatingTag.allCases) { tag in
                            Chip(title: tag.label, selected: tags.contains(tag)) {
                                if tags.contains(tag) { tags.remove(tag) } else { tags.insert(tag) }
                            }
                        }
                    }
                } header: {
                    Text("\(title)吃得怎么样")
                }

                if backend.isEnabled {
                    Section {
                        Toggle("和其他用户共享这个评分", isOn: $share)
                    } footer: {
                        Text(shareFooter)
                    }
                }

                if !dishes.isEmpty {
                    Section {
                        ForEach(dishes) { dish in
                            Toggle(isOn: Binding(
                                get: { eaten.contains(dish.id) },
                                set: { on in if on { eaten.insert(dish.id) } else { eaten.remove(dish.id) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dish.name)
                                    if !store.settings.hideCalories {
                                        let range = EatOutAdvisor.kcalRange(dish.kcal)
                                        Text("约 \(range.lowerBound)–\(range.upperBound) 千卡").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("顺便记进今天")
                    } footer: {
                        Text("按这类店的常见做法估算，记录里标为估算，之后可以改份量。不记录店名。")
                    }
                }

                if let message {
                    Section { Text(message).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("吃得怎么样")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("没去") { finish(rated: false) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(saving || (stars == 0 && eaten.isEmpty))
                        .accessibilityIdentifier("rate.save")
                }
            }
            .onAppear {
                share = store.eatOut.shareRatings ?? true
            }
        }
    }

    private var shareFooter: String {
        var text = "共享时，服务器会记下“这个账户给这家店打了几星”，只存店铺编号，不存店名和位置；别人只能看到满 5 人之后的平均分，看不到是谁评的。"
        if !counted { text += "游客的评分不计入平均分，只影响给你自己的推荐。" }
        text += "关掉则评分只留在这台手机上。"
        return text
    }

    private func save() {
        saving = true
        var state = store.eatOut
        if backend.isEnabled { state.shareRatings = share }
        if stars > 0 {
            let key = EatOutHistory.placeKey(visit.source, visit.placeID)
            state.ratings[key] = LocalPlaceRating(source: visit.source, placeID: visit.placeID, stars: stars,
                                                  tags: PlaceRatingTag.allCases.filter(tags.contains),
                                                  cuisineID: visit.cuisineID, date: Date(), shared: false)
        }
        state.pendingVisit = nil
        store.eatOut = state
        logDishes()
        guard stars > 0, share, let client = backend.client else {
            dismiss()
            return
        }
        let chosen = PlaceRatingTag.allCases.filter(tags.contains)
        let visit = visit
        let value = stars
        Task {
            do {
                try await client.rate(source: visit.source, placeID: visit.placeID, stars: value, tags: chosen)
                var updated = store.eatOut
                updated.ratings[EatOutHistory.placeKey(visit.source, visit.placeID)]?.shared = true
                store.eatOut = updated
                dismiss()
            } catch let error as APIError {
                // 没传上去也不丢：评分已经留在手机上。
                message = error.message + " 评分已经保存在手机上。"
                saving = false
            } catch {
                dismiss()
            }
        }
    }

    private func logDishes() {
        let picked = dishes.filter { eaten.contains($0.id) }
        guard !picked.isEmpty else { return }
        let items = picked.map { MealItemEntry(foodID: $0.id, name: $0.name, grams: $0.grams, method: .asIs) }
        let date = Calendar.current.isDateInToday(visit.date) ? visit.date : Date()
        store.save(meal: MealEntry(date: date, mealType: visit.mealType, source: .manual,
                                   title: "在外面吃：\(cuisine?.name ?? "餐厅")（估算）", items: items))
    }

    private func finish(rated: Bool) {
        var state = store.eatOut
        state.pendingVisit = nil
        store.eatOut = state
        dismiss()
    }
}
