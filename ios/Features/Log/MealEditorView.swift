import SwiftUI
import NutritionCore

/// 可以修改的记录卡片：每样食物一行，份量可调，可以增删。热量是估算值，所以整个流程围绕“用户能改”。
struct MealEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private let original: MealEntry
    @State private var draft: MealEntry
    @State private var showSearch = false
    @FocusState private var gramsFocused: Bool

    init(meal: MealEntry) {
        original = meal
        _draft = State(initialValue: meal)
    }

    private var isNew: Bool { !store.isSaved(original) }

    var body: some View {
        NavigationStack {
            Form {
                if let photo = draft.photoFile, let image = PhotoStore.load(photo) {
                    Section {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity)
                            .frame(height: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .listRowInsets(EdgeInsets())
                    } footer: {
                        Text("照片只保存在本机。自动识别食物需要接入后端的视觉模型，后续版本提供；现在请在下面手动添加。")
                    }
                }

                Section {
                    Picker("餐次", selection: $draft.mealType) {
                        ForEach(MealType.allCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    DatePicker("时间", selection: $draft.date, in: ...Date())
                }

                Section {
                    ForEach($draft.items) { $item in
                        MealItemRow(item: $item, food: store.db.food(item.foodID), focused: $gramsFocused)
                    }
                    .onDelete { offsets in
                        draft.items.remove(atOffsets: offsets)
                    }
                    Button {
                        showSearch = true
                    } label: {
                        Label("添加食物", systemImage: "plus.circle.fill")
                    }
                    .accessibilityIdentifier("meal.addFood")
                } header: {
                    Text("食物")
                } footer: {
                    Text("炒、煎、炸的菜会按常见用量把看不见的油算进去；觉得油少或油多，可以在每一行调整。")
                }

                if !draft.items.isEmpty {
                    Section {
                        totals
                    } header: {
                        HStack {
                            Text("这一餐")
                            SourceTag(text: "估算")
                        }
                    }
                }

                if !isNew {
                    Section {
                        Button("删除这条记录", role: .destructive) {
                            store.delete(meal: original)
                            dismiss()
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "记录一餐" : "修改记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        // 新建时取消，拍下的照片不留在本机。
                        if isNew, let photo = draft.photoFile { PhotoStore.delete(photo) }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(draft.items.isEmpty)
                    .accessibilityIdentifier("meal.save")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { gramsFocused = false }
                }
            }
            .sheet(isPresented: $showSearch) {
                FoodSearchView { food in
                    draft.items.append(MealItemEntry(foodID: food.id, name: food.name, grams: food.defaultGrams))
                }
            }
        }
    }

    @ViewBuilder
    private var totals: some View {
        let n = draft.nutrients(db: store.db)
        if !store.settings.hideCalories {
            LabeledContent("热量", value: Fmt.kcalRange(n))
        }
        LabeledContent("蛋白质", value: "\(Fmt.int(n.protein)) 克")
        LabeledContent("脂肪", value: "\(Fmt.int(n.fat)) 克")
        LabeledContent("碳水", value: "\(Fmt.int(n.carbs)) 克")
    }

    private func save() {
        var meal = draft
        meal.items.removeAll { $0.grams <= 0 }
        // 记下用户改过哪些行，之后用来校正份量估计。
        let before = Dictionary(original.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for index in meal.items.indices {
            if let old = before[meal.items[index].id], old != meal.items[index] {
                meal.items[index].userEdited = true
            }
        }
        guard !meal.items.isEmpty else { return }
        store.save(meal: meal)
        dismiss()
    }
}

struct MealItemRow: View {
    @Binding var item: MealItemEntry
    let food: Food?
    var focused: FocusState<Bool>.Binding

    private var canHaveHiddenOil: Bool {
        guard let food else { return false }
        switch food.category {
        case .dish, .oil, .condiment, .drink: return false
        default: return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.name)
                Spacer()
                TextField("克", value: $item.grams, format: .number.precision(.fractionLength(0...1)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                    .focused(focused)
                Text("克").foregroundStyle(.secondary)
            }
            if canHaveHiddenOil {
                HStack {
                    Picker("做法", selection: $item.method) {
                        ForEach(CookingMethod.allCases) { method in
                            Text(method.label).tag(method)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    Spacer()
                    if item.method.usesOil {
                        Picker("用油", selection: $item.oilLevel) {
                            ForEach(OilLevel.allCases) { level in
                                Text(level.label).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 180)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// 搜索食物成分表。
struct FoodSearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let onPick: (Food) -> Void

    var body: some View {
        NavigationStack {
            List {
                let trimmed = query.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    ForEach(FoodCategory.allCases, id: \.self) { category in
                        let foods = store.db.foods.filter { $0.category == category }
                        if !foods.isEmpty {
                            Section(category.label) {
                                ForEach(foods) { food in
                                    row(food)
                                }
                            }
                        }
                    }
                } else {
                    let hits = store.db.search(trimmed)
                    if hits.isEmpty {
                        Text("成分表里没有“\(trimmed)”。内置表目前只有常见食物，可以先选一个相近的。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hits) { food in
                            row(food)
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索食物，例如 鸡胸肉")
            .navigationTitle("添加食物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func row(_ food: Food) -> some View {
        Button {
            onPick(food)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(food.name).foregroundStyle(.primary)
                    Text("每 100 克：\(Fmt.int(food.kcal)) 千卡 · 蛋白质 \(Fmt.int(food.protein)) 克")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "plus.circle").foregroundStyle(Theme.accent)
            }
        }
        .accessibilityIdentifier("food.\(food.id)")
    }
}
