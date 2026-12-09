import SwiftUI
import NutritionCore

/// 家用版的 AI 设置：接口、模型、密钥、每日上限、连通测试和用量。
struct FamilyAISettingsView: View {
    let family: FamilyAI

    @State private var draft = ModelSettings()
    @State private var keyInput = ""
    @State private var testing = false
    @State private var testResult: String?
    @State private var confirmRemoveKey = false

    var body: some View {
        Form {
            Section {
                Toggle("使用 AI", isOn: binding(\.enabled))
                LabeledContent("状态", value: status)
                    .accessibilityIdentifier("family.status")
            } footer: {
                Text("关掉或没有密钥时，推荐、做菜问答、每周回顾都由本机规则给出，拍照后手动添加食物。")
            }

            Section {
                if family.hasKey {
                    LabeledContent("密钥", value: "已保存在这台手机上")
                    Button("删除密钥", role: .destructive) { confirmRemoveKey = true }
                } else {
                    SecureField("粘贴模型服务的 API 密钥", text: $keyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("family.key")
                    Button("保存密钥") {
                        family.setKey(keyInput)
                        keyInput = ""
                    }
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("密钥")
            } footer: {
                Text("密钥只存在这台手机的钥匙串里，不会导出、不会上传。请用单独为家里人建的密钥，并在模型服务的控制台里设好用量上限、关闭用数据训练。")
            }

            Section {
                TextField("接口地址", text: binding(\.baseURL))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("模型", text: binding(\.model))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("拍照识别用的模型（留空同上）", text: binding(\.visionModel))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("要求按 JSON Schema 输出", isOn: binding(\.strictSchema))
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
                Text("模型接口")
            } footer: {
                Text("兼容 OpenAI 格式的 Chat Completions 接口，默认是 Sakana 的 Fugu。照片、画像摘要和今天的摄入会发给这个服务；位置和店名不发。")
            }

            Section {
                Stepper("每天最多 \(draft.dailyCap) 次", value: binding(\.dailyCap), in: 1...200)
                LabeledContent("今天", value: "\(family.today.calls) 次")
                LabeledContent("最近 30 天估算", value: String(format: "约 $%.2f", family.monthCost))
                HStack {
                    Text("价格（美元 / 百万 token）")
                    Spacer()
                    TextField("输入", value: binding(\.inputPrice), format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 56)
                    Text("/")
                    TextField("输出", value: binding(\.outputPrice), format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 56)
                }
                .font(.subheadline)
            } header: {
                Text("用量与花费")
            } footer: {
                Text("到了每天的上限就改用规则，第二天恢复。花费按模型返回的 token 数和上面的价格估算，以模型服务的账单为准。")
            }

            if !family.usage.isEmpty {
                Section("最近的用量") {
                    ForEach(family.usage.suffix(14).reversed(), id: \.day) { day in
                        LabeledContent(day.day) {
                            Text("\(day.calls) 次 · \(day.inputTokens + day.outputTokens) token · "
                                 + String(format: "$%.3f", day.cost(inputPrice: draft.inputPrice, outputPrice: draft.outputPrice)))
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
        .confirmationDialog("删除这台手机上的模型密钥？", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
            Button("删除", role: .destructive) { family.setKey(nil) }
        }
    }

    private var status: String {
        if !draft.enabled { return "已关闭" }
        if !family.hasKey { return "还没有密钥" }
        if family.reachedCap { return "今天的次数用完了" }
        return "可用"
    }

    /// 改动即时保存。
    private func binding<Value>(_ keyPath: WritableKeyPath<ModelSettings, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { value in
                draft[keyPath: keyPath] = value
                family.update(draft)
            }
        )
    }
}
