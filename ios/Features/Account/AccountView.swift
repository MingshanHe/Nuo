import SwiftUI
import UniformTypeIdentifiers
import NutritionCore

/// “我”标签页：画像、账户与登录、健康数据授权、导出与删除。
struct AccountView: View {
    @Environment(AppStore.self) private var store

    @State private var showConsent = false
    @State private var confirmRevoke = false
    @State private var confirmDelete = false
    @State private var exporting = false
    @State private var exportDocument = JSONExportDocument(data: Data())
    @State private var healthMessage: String?

    var body: some View {
        @Bindable var store = store
        List {
            Section("画像") {
                NavigationLink {
                    GoalsSettingsView()
                } label: {
                    row("目标与身体信息", "target", detail: store.profile.goals.goal.label)
                }
                NavigationLink {
                    ConstraintsSettingsView()
                } label: {
                    row("过敏与忌口", "checkmark.shield", detail: constraintCount)
                }
                NavigationLink {
                    TasteSettingsView()
                } label: {
                    row("口味", "flame", detail: TastePreferences.spicyLabels[min(max(store.profile.taste.spicy, 0), 3)])
                }
                NavigationLink {
                    KitchenSettingsView()
                } label: {
                    row("厨房", "frying.pan", detail: Kitchen.skillLabels[min(max(store.profile.kitchen.skill, 1), 3) - 1])
                }
            }

            Section {
                Toggle("不显示热量数字", isOn: $store.settings.hideCalories)
            } header: {
                Text("显示")
            } footer: {
                Text("开启后，各处只显示蛋白质和记录情况，不显示热量。")
            }

            Section("饮水") {
                NavigationLink {
                    WaterSettingsView()
                } label: {
                    row("目标与提醒", "drop", detail: "\(store.profile.goals.waterTargetML) 毫升")
                }
            }

            healthSection

            Section {
                LabeledContent("当前身份", value: "游客")
                LabeledContent("登录与云同步", value: "后续版本提供")
            } header: {
                Text("账户")
            } footer: {
                Text("现在是游客模式，画像和记录只保存在这台设备上。接入后端后，这里会加入 Apple 登录和邮箱登录，登录后本机数据并入账户。")
            }

            Section {
                if store.healthConsentGranted {
                    Button("撤回健康信息同意", role: .destructive) {
                        confirmRevoke = true
                    }
                } else {
                    Button("同意收集健康信息") {
                        showConsent = true
                    }
                }
                Button("导出我的数据") {
                    exportDocument = JSONExportDocument(data: store.exportData())
                    exporting = true
                }
                Button("删除全部数据", role: .destructive) {
                    confirmDelete = true
                }
            } header: {
                Text("隐私与数据")
            } footer: {
                Text(store.healthConsentGranted
                     ? "你已同意收集身体信息和身体状态。撤回后，这两类信息会被删除。"
                     : "你没有同意收集健康信息：目标用通用默认值，推荐不参考身体状态。")
            }

            Section("关于") {
                LabeledContent("版本", value: "\(AppConfig.region.label) \(AppConfig.version)")
                LabeledContent("推荐引擎", value: AppConfig.isLocalMode ? "本机规则引擎" : "后端 Agent")
                NavigationLink("说明与免责声明") {
                    AboutView()
                }
            }
        }
        .navigationTitle("我")
        .sheet(isPresented: $showConsent) {
            HealthConsentSheet()
        }
        .confirmationDialog("撤回后会删除身体信息和所有状态记录，目标改用通用默认值。", isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button("撤回并删除", role: .destructive) {
                store.setHealthConsent(false)
            }
        }
        .confirmationDialog("这会删除本机上的画像、全部记录和照片，无法恢复。", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除全部数据", role: .destructive) {
                store.deleteAllData()
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: "饮食助手数据导出") { _ in }
        .alert("Apple 健康", isPresented: Binding(get: { healthMessage != nil }, set: { if !$0 { healthMessage = nil } })) {
            Button("好") {}
        } message: {
            Text(healthMessage ?? "")
        }
    }

    private func row(_ title: String, _ symbol: String, detail: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
        }
    }

    private var constraintCount: String {
        let c = store.profile.constraints
        let count = c.allergens.count + c.dietRules.count + AvoidOption.all.filter { $0.isSelected(in: c) }.count
        return count == 0 ? "未设置" : "\(count) 项"
    }

    // MARK: Apple 健康

    private var healthSection: some View {
        Section {
            Toggle("同步到 Apple 健康", isOn: Binding(
                get: { store.settings.healthSyncEnabled },
                set: { enabled in
                    if enabled {
                        Task { await enableHealthSync() }
                    } else {
                        store.settings.healthSyncEnabled = false
                    }
                }
            ))
            if store.settings.healthSyncEnabled {
                Button("从 Apple 健康同步体重") {
                    Task {
                        let added = await store.syncWeightsFromHealth()
                        healthMessage = added > 0 ? "已同步 \(added) 条体重记录。" : "没有读到体重数据。请确认已在“健康”App 里允许读取体重。"
                    }
                }
            }
        } header: {
            Text("Apple 健康")
        } footer: {
            Text("开启后，新的饮食和饮水记录会写入 Apple 健康，并读取体重和运动消耗。来自 Apple 健康的数据不会用于广告。")
        }
    }

    private func enableHealthSync() async {
        guard store.health.isAvailable else {
            healthMessage = "这台设备不支持 Apple 健康。"
            return
        }
        let ok = await store.health.requestAuthorization()
        store.settings.healthSyncEnabled = ok
        if !ok {
            healthMessage = "没有拿到 Apple 健康的授权。"
        }
    }
}

struct JSONExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - 画像的各个设置页

struct GoalsSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("目标") {
                GoalPicker(goal: Binding(
                    get: { store.profile.goals.goal },
                    set: { newGoal in
                        store.profile.goals.goal = newGoal
                        if !store.profile.goals.isCustom { store.recalculateGoals() }
                    }
                ))
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                .listRowBackground(Color.clear)
            }

            if store.healthConsentGranted {
                Section {
                    BodyInfoEditor(info: $store.profile.body)
                        .padding(.vertical, 6)
                    Button("按身体信息重新估算目标") {
                        store.recalculateGoals()
                    }
                } header: {
                    Text("身体信息")
                } footer: {
                    Text("用 Mifflin-St Jeor 公式估算基础代谢，再按活动量和目标调整。")
                }
            } else {
                Section("身体信息") {
                    Text("你没有同意收集健康信息，所以这里不保存身高体重。可以在“我 › 隐私与数据”里同意。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Stepper(value: custom(\.kcalTarget), in: 1000...4500, step: 50) {
                    LabeledContent("热量", value: "\(store.profile.goals.kcalTarget) 千卡")
                }
                Stepper(value: custom(\.proteinTarget), in: 30...250, step: 5) {
                    LabeledContent("蛋白质", value: "\(store.profile.goals.proteinTarget) 克")
                }
            } header: {
                Text("每日目标")
            } footer: {
                Text("这些是估算出的建议值，不是医疗建议。有疾病或特殊情况，请先咨询医生或营养师。")
            }
        }
        .navigationTitle("目标与身体信息")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 手动改过的目标不再被自动估算覆盖。
    private func custom(_ keyPath: WritableKeyPath<Goals, Int>) -> Binding<Int> {
        Binding(
            get: { store.profile.goals[keyPath: keyPath] },
            set: { value in
                var goals = store.profile.goals
                goals[keyPath: keyPath] = value
                goals.isCustom = true
                store.profile.goals = goals
            }
        )
    }
}

struct ConstraintsSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                AllergenEditor(constraints: $store.profile.constraints).padding(.vertical, 6)
            } header: {
                Text("过敏")
            } footer: {
                Text("过敏原由规则逐项检查，任何推荐都不会包含。")
            }
            Section("饮食方式") {
                DietRuleEditor(constraints: $store.profile.constraints).padding(.vertical, 6)
            }
            Section("不吃的食材") {
                AvoidEditor(constraints: $store.profile.constraints).padding(.vertical, 6)
            }
            Section {
                Text("内置的食物表和食谱是起步用的示例数据。过敏严重的话，做菜前请再核对一遍食材和调味料的配料表。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("过敏与忌口")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TasteSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                TasteEditor(taste: $store.profile.taste).padding(.vertical, 6)
            }
            if !store.profile.taste.dislikedRecipeIDs.isEmpty {
                Section {
                    ForEach(store.profile.taste.dislikedRecipeIDs.sorted(), id: \.self) { id in
                        HStack {
                            Text(store.library.recipe(id)?.name ?? id)
                            Spacer()
                            Button("恢复") {
                                store.profile.taste.dislikedRecipeIDs.remove(id)
                            }
                        }
                    }
                } header: {
                    Text("不再推荐的菜")
                }
            }
        }
        .navigationTitle("口味")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct KitchenSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                KitchenEditor(kitchen: $store.profile.kitchen).padding(.vertical, 6)
            }
        }
        .navigationTitle("厨房")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WaterSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var notificationDenied = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Stepper(value: $store.profile.goals.waterTargetML, in: 800...4000, step: 100) {
                    LabeledContent("每日目标", value: "\(store.profile.goals.waterTargetML) 毫升")
                }
                Stepper(value: $store.settings.cupML, in: 100...500, step: 50) {
                    LabeledContent("一杯", value: "\(store.settings.cupML) 毫升")
                }
                Stepper(value: $store.settings.bottleML, in: 300...1000, step: 50) {
                    LabeledContent("一瓶", value: "\(store.settings.bottleML) 毫升")
                }
            } header: {
                Text("目标")
            } footer: {
                Text("默认值参考《中国居民膳食指南（2022）》：温和气候、低身体活动水平下，成年男性 1,700 毫升，成年女性 1,500 毫升。慢性肾脏病和心血管疾病患者的饮水量要先咨询医生。")
            }

            Section {
                Toggle("饮水提醒", isOn: Binding(
                    get: { store.settings.waterReminder.enabled },
                    set: { enabled in
                        if enabled {
                            Task {
                                let granted = await WaterReminderScheduler.requestAuthorization()
                                store.settings.waterReminder.enabled = granted
                                notificationDenied = !granted
                            }
                        } else {
                            store.settings.waterReminder.enabled = false
                        }
                    }
                ))
                if store.settings.waterReminder.enabled {
                    Stepper(value: $store.settings.waterReminder.startHour, in: 5...12) {
                        LabeledContent("开始", value: "\(store.settings.waterReminder.startHour):00")
                    }
                    Stepper(value: $store.settings.waterReminder.endHour, in: 13...23) {
                        LabeledContent("结束", value: "\(store.settings.waterReminder.endHour):00")
                    }
                    Stepper(value: $store.settings.waterReminder.intervalMinutes, in: 30...240, step: 30) {
                        LabeledContent("间隔", value: "\(store.settings.waterReminder.intervalMinutes) 分钟")
                    }
                }
            } header: {
                Text("提醒")
            } footer: {
                Text(notificationDenied
                     ? "没有通知权限。请到系统“设置 › 通知”里允许后再开启。"
                     : "只在设定的时段内提醒，当天喝够目标后不再提醒。")
            }
        }
        .navigationTitle("饮水")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section("这是什么") {
                Text("一个饮食决策助手：用一份长期的口味和忌口画像，加上当下的身体状态和当天已经吃过的东西，回答“这顿吃什么”。")
            }
            Section("数字从哪里来") {
                Text("热量和营养数值由食物成分表按用量计算，都是估算值，所以显示为区间。内置的成分表和食谱是起步用的示例数据。")
                Text("现在的推荐由本机的规则引擎给出，没有调用任何模型，数据不离开这台设备。接入后端后，由模型生成的内容会标明“AI 生成”。")
            }
            Section("不能替代什么") {
                Text("这里的内容是一般性的饮食建议，不是医疗建议，不用于疾病的诊断或治疗。有慢性病、孕期或其他特殊情况，请先咨询医生或注册营养师。")
            }
        }
        .navigationTitle("说明与免责声明")
        .navigationBarTitleDisplayMode(.inline)
    }
}
