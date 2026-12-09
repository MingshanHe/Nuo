import SwiftUI
import NutritionCore

/// 可以修改的记录卡片：每样食物一行，份量可调，可以增删。热量是估算值，所以整个流程围绕“用户能改”。
struct MealEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @Environment(\.dismiss) private var dismiss

    private let original: MealEntry
    @State private var draft: MealEntry
    @State private var showSearch = false
    @FocusState private var gramsFocused: Bool

    // 拍照识别
    @State private var recognizing = false
    @State private var recognitionNote: String?
    @State private var askUpload = false
    @State private var checkedUpload = false
    /// 识别出来、已经对上成分表的行（识别时的原样），用来判断用户之后改没改。
    @State private var recognized: [MealItemEntry] = []
    /// 识别出来但成分表里对不上的，等用户来选。
    @State private var pending: [PhotoDraft.Item] = []
    @State private var resolving: PhotoDraft.Item?
    @State private var warnings: [String] = []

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
                        if recognizing {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("正在识别照片里的食物…").foregroundStyle(.secondary)
                            }
                        } else if canRecognize {
                            Button {
                                recognize()
                            } label: {
                                Label(recognized.isEmpty && pending.isEmpty ? "上传并识别食物" : "重新识别", systemImage: "sparkles")
                            }
                            .accessibilityIdentifier("meal.recognize")
                        }
                        if let recognitionNote {
                            Text(recognitionNote).font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.warm)
                        }
                    } footer: {
                        Text(photoFooter)
                    }
                }

                if !pending.isEmpty {
                    Section {
                        ForEach(pending) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(item.name) · 约 \(Fmt.int(item.grams)) 克")
                                FlowLayout(spacing: 8) {
                                    ForEach(item.alternatives, id: \.self) { option in
                                        Button(option.name) {
                                            resolve(item, foodID: option.foodID)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                    Button("搜索") {
                                        resolving = item
                                        showSearch = true
                                    }
                                    .buttonStyle(.bordered)
                                    Button("不记这个") {
                                        pending.removeAll { $0.id == item.id }
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("需要你确认")
                    } footer: {
                        Text("这几样在成分表里没有对上。选一个相近的，或者不记。")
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
                        resolving = nil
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
                    if let item = resolving {
                        resolve(item, foodID: food.id)
                    } else {
                        draft.items.append(MealItemEntry(foodID: food.id, name: food.name, grams: food.defaultGrams))
                    }
                }
            }
            .confirmationDialog("上传这张照片来识别食物？", isPresented: $askUpload, titleVisibility: .visible) {
                Button("上传并识别，以后也这样") {
                    store.settings.photoRecognition = true
                    recognize()
                }
                Button("以后都不自动识别") {
                    store.settings.photoRecognition = false
                }
                Button("这次不用", role: .cancel) {}
            } message: {
                Text(AppConfig.isFamily
                     ? "缩小后的照片（不含位置信息）会由手机直接发给国内的大模型服务（阿里云百炼）来识别。识别结果是估算，保存前请核对。可以在“我”里随时更改。"
                     : "缩小后的照片（不含位置信息）会发给服务器上的视觉模型，识别完不保留。识别结果是估算，保存前请核对。可以在“我”里随时更改。")
            }
            .task {
                // 新拍的照片：按用户之前的选择自动识别；还没选过就先问。
                guard !checkedUpload else { return }
                checkedUpload = true
                guard canRecognize, draft.items.isEmpty else { return }
                switch store.settings.photoRecognition {
                case true?: recognize()
                case false?: break
                case nil: askUpload = true
                }
            }
        }
    }

    // MARK: 拍照识别

    /// 只有刚拍的、还没保存的照片可以识别，而且后端的识别功能要可用。
    private var canRecognize: Bool {
        isNew && draft.photoFile != nil && backend.canRecognizePhoto
    }

    private var photoFooter: String {
        if backend.canRecognizePhoto {
            return AppConfig.isFamily
                ? "照片保存在本机。识别时会把缩小后的照片（不含位置信息）直接发给国内的大模型服务（阿里云百炼）。"
                : "照片保存在本机。识别时会把缩小后的照片（不含位置信息）发给服务器，识别完不保留。"
        }
        return "照片只保存在本机。现在没有连上识别服务，请在下面手动添加食物。"
    }

    private func recognize() {
        guard !recognizing, let photo = draft.photoFile, let jpeg = PhotoStore.data(photo) else { return }
        recognizing = true
        recognitionNote = nil
        Task {
            defer { recognizing = false }
            do {
                apply(try await backend.recognizePhoto(jpeg: jpeg))
            } catch let error as APIError {
                recognitionNote = "\(error.message) 可以在下面手动添加。"
            } catch {
                recognitionNote = "这次没能识别，可以在下面手动添加。"
            }
        }
    }

    /// 把识别结果填进卡片。上一次识别填的、用户没动过的行先去掉，避免重复。
    private func apply(_ result: PhotoDraft) {
        draft.items.removeAll { item in recognized.contains(item) }
        recognized = []
        pending = []
        warnings = []
        guard result.isFood, !result.items.isEmpty else {
            recognitionNote = "没有认出食物。可以在下面手动添加。"
            return
        }
        for item in result.items {
            if let foodID = item.foodID, let food = store.db.food(foodID) {
                let entry = MealItemEntry(foodID: food.id, name: food.name, grams: item.grams, method: item.method,
                                          oilLevel: item.oilLevel, confidence: item.confidence)
                draft.items.append(entry)
                recognized.append(entry)
                if let warning = item.warning { warnings.append("\(food.name)：\(warning)") }
            } else {
                pending.append(item)
            }
        }
        recognitionNote = "\(backend.aiLabel)，份量是估算。保存前请核对每一行。"
    }

    /// 用户给一样没对上的食物选定了成分表里的条目。
    private func resolve(_ item: PhotoDraft.Item, foodID: String) {
        guard let food = store.db.food(foodID) else { return }
        draft.items.append(MealItemEntry(foodID: food.id, name: food.name, grams: item.grams, method: item.method,
                                         oilLevel: item.oilLevel, confidence: item.confidence, userEdited: true))
        pending.removeAll { $0.id == item.id }
        resolving = nil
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
        let before = Dictionary((original.items + recognized).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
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
