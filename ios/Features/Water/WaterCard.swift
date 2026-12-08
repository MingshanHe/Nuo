import SwiftUI
import NutritionCore

/// 饮水进度和快捷记录：一杯、一瓶、自定义，点一次完成。
struct WaterCard: View {
    @Environment(AppStore.self) private var store
    @State private var showCustom = false

    var body: some View {
        let total = store.todaySummary.waterML
        let target = max(store.profile.goals.waterTargetML, 1)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("饮水", systemImage: "drop.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.water)
                    Spacer()
                    Text(verbatim: "\(total) / \(target) 毫升")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: min(Double(total) / Double(target), 1))
                    .tint(Theme.water)
                HStack(spacing: 8) {
                    quickButton("一杯", ml: store.settings.cupML)
                    quickButton("一瓶", ml: store.settings.bottleML)
                    Button {
                        showCustom = true
                    } label: {
                        Text("自定义")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                if total >= target {
                    Text("今天已达标。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $showCustom) {
            WaterCustomSheet()
                .presentationDetents([.medium])
        }
    }

    private func quickButton(_ title: String, ml: Int) -> some View {
        Button {
            store.addWater(ml: ml)
        } label: {
            Text("\(title) \(ml)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.water)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(Theme.water.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.success, trigger: store.waters.count)
        .accessibilityIdentifier("water.quick.\(ml)")
    }
}

/// 自定义容量和饮品类型。含糖饮料同时计入热量。
struct WaterCustomSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var drink: DrinkType = .water
    @State private var ml = 300.0

    var body: some View {
        NavigationStack {
            Form {
                Section("饮品") {
                    Picker("饮品", selection: $drink) {
                        ForEach(DrinkType.allCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("容量") {
                    Text("\(Int(ml)) 毫升").font(.title2.bold()).monospacedDigit()
                    Slider(value: $ml, in: 50...1000, step: 50)
                }
                if drink == .sugary {
                    Section {
                        Text("含糖饮料会计入今天的热量，约 \(Int((Double(Int(ml)) * drink.kcalPer100ML / 100).rounded())) 千卡（估算）。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("记录饮水")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("记录") {
                        store.addWater(ml: Int(ml), drink: drink)
                        dismiss()
                    }
                }
            }
        }
    }
}
