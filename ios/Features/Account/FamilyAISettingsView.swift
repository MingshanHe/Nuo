import SwiftUI
import NutritionCore

/// 家用版的 AI 设置。
///
/// 安装包里内置了模型和密钥时，家人只看到开关、连通测试和用量；
/// 没有内置时（自己编译的开发版），可以手动填文字和拍照两条路线的接口、模型和密钥。
struct FamilyAISettingsView: View {
    let family: FamilyAI

    @State private var draft = ModelSettings()
    @State private var textKeyInput = ""
    @State private var visionKeyInput = ""
    @State private var testing = false
    @State private var testResult: String?
    @State private var confirmRemoveKeys = false

    var body: some View {
        Form {
            Section {
                Toggle("使用 AI", isOn: binding(\.enabled))
                LabeledContent("状态", value: status)
                    .accessibilityIdentifier("family.status")
            } footer: {
                Text("关掉或今天的次数用完时，推荐、做菜问答、每周回顾由本机规则给出，拍照后手动添加食物。")
            }

            Section {
                LabeledContent("文字", value: draft.text.model)
                LabeledContent("拍照识别", value: draft.vision.model)
                Button(testing ? "正在测试…" : "测试连接") {
                    testing = true
                    testResult = nil
                    Task {
                        testResult = await family.testConnection()
                        testing = false
                    }
                }
                .disabled(testing || !family.hasKey)
                .accessibilityIdentifier("family.test")
                if let testResult {
                    Text(testResult).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("模型")
            } footer: {
                Text(family.isBundled
                     ? "模型和密钥已经内置在这个安装包里，不用设置。推荐、出去吃、做菜问答、每周回顾用文字模型；拍照识别用视觉模型。"
                     : "推荐、出去吃、做菜问答、每周回顾用文字模型；拍照识别用视觉模型。")
            }

            if !family.isBundled {
                manualSections
            }

            Section {
                LabeledContent("今天", value: "\(family.today.calls) / \(draft.dailyCap) 次")
                LabeledContent("最近 30 天估算", value: money(family.monthCost))
            } header: {
                Text("用量")
            } footer: {
                Text("每天最多 \(draft.dailyCap) 次，到了就改用规则，第二天恢复。花费按模型返回的 token 数估算，以服务商的账单为准。")
            }

            if !family.usage.isEmpty {
                Section("最近的用量") {
                    ForEach(family.usage.suffix(14).reversed(), id: \.day) { day in
                        LabeledContent(day.day) {
                            Text("\(day.calls) 次 · \(day.inputTokens + day.outputTokens) token · " + money(day.spent ?? 0))
                                .font(.footnote.monospacedDigit())
                        }
                    }
                    Button("清空用量记录", role: .destructive) { family.clearUsage() }
                }
            }

            if let error = family.lastError {
                Section("最近一次出错") {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("AI 设置")
        .onAppear { draft = family.settings }
        .confirmationDialog("删除这台手机上的模型密钥？", isPresented: $confirmRemoveKeys, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                family.setKey(nil, slot: .text)
                family.setKey(nil, slot: .vision)
            }
        }
    }

    /// 没有内置时：手动填两条路线。
    @ViewBuilder
    private var manualSections: some View {
        Section {
            routeFields(\.text)
            TextField("附加参数（JSON），例如 {\"enable_thinking\": false}", text: binding(\.text.extraJSON))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote.monospaced())
            keyField(family.hasKey, input: $textKeyInput, slot: .text)
        } header: {
            Text("文字模型")
        } footer: {
            Text("兼容 OpenAI 格式的 Chat Completions 接口。用不思考的模式，回答才快。")
        }

        Section {
            routeFields(\.vision)
            keyField(family.hasOwnVisionKey, input: $visionKeyInput, slot: .vision)
        } header: {
            Text("拍照识别模型")
        } footer: {
            Text("要能看图。和文字模型是同一家服务商时，密钥可以不填，沿用上面的。")
        }

        Section {
            Stepper("每天最多 \(draft.dailyCap) 次", value: binding(\.dailyCap), in: 1...200)
            Toggle("要求按 JSON Schema 输出", isOn: binding(\.strictSchema))
            if family.hasKey {
                Button("删除这台手机上的密钥", role: .destructive) { confirmRemoveKeys = true }
            }
        } footer: {
            Text("密钥只存在这台手机的钥匙串里，不会导出、不会上传。")
        }
    }

    @ViewBuilder
    private func routeFields(_ route: WritableKeyPath<ModelSettings, ModelRoute>) -> some View {
        TextField("接口地址", text: binding(route.appending(path: \.baseURL)))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        TextField("模型", text: binding(route.appending(path: \.model)))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    @ViewBuilder
    private func keyField(_ saved: Bool, input: Binding<String>, slot: ModelKeyStore.Slot) -> some View {
        if saved {
            LabeledContent("密钥", value: "已保存")
        } else {
            SecureField("粘贴 API 密钥", text: input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("保存密钥") {
                family.setKey(input.wrappedValue, slot: slot)
                input.wrappedValue = ""
            }
            .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var status: String {
        if !draft.enabled { return "已关闭" }
        if !family.hasKey { return "还没有密钥" }
        if family.reachedCap { return "今天的次数用完了" }
        return family.isBundled ? "可用（已内置）" : "可用"
    }

    private func money(_ value: Double) -> String {
        draft.currency + String(format: "%.3f", value)
    }

    /// 改动即时保存。
    private func binding<Value>(_ keyPath: WritableKeyPath<ModelSettings, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { value in
                draft[keyPath: keyPath] = value
                family.update(draft)
                draft = family.settings
            }
        )
    }
}
