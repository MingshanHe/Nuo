import SwiftUI
import PhotosUI
import NutritionCore

/// “记录”标签页：拍照、搜索添加、饮水快捷按钮、体重，以及今天已记的内容。
struct LogView: View {
    @Environment(AppStore.self) private var store

    @State private var editing: MealEntry?
    @State private var showCamera = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showWeight = false

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                actions
                WaterCard()
                weightCard
                todayMeals
            }
            .padding(16)
        }
        .background(Theme.screen)
        .navigationTitle("记录")
        .sheet(item: $editing) { meal in
            MealEditorView(meal: meal)
        }
        .sheet(isPresented: $showWeight) {
            WeightSheet()
                .presentationDetents([.medium])
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                // 等相机收起后再弹出记录卡片，两个弹层不能同时切换。
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    startPhotoMeal(with: image)
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: pickedPhoto) {
            guard let item = pickedPhoto else { return }
            pickedPhoto = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    startPhotoMeal(with: image)
                }
            }
        }
    }

    // MARK: 记录入口

    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if cameraAvailable {
                    Button {
                        showCamera = true
                    } label: {
                        actionLabel("拍照记录", "camera.fill", Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    actionLabel("从相册选", "photo.on.rectangle", Theme.accent)
                }
                .buttonStyle(.plain)
            }
            Button {
                editing = MealEntry(date: Date(), mealType: MealType.suggested(at: Date()), source: .manual)
            } label: {
                actionLabel("搜索添加食物", "magnifyingglass", Theme.warm)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("log.manual")
        }
    }

    private func actionLabel(_ title: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.headline)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }

    private func startPhotoMeal(with image: UIImage) {
        let file = PhotoStore.save(image)
        editing = MealEntry(date: Date(), mealType: MealType.suggested(at: Date()), source: .photo, photoFile: file)
    }

    // MARK: 体重

    private var weightCard: some View {
        Card {
            HStack {
                Label("体重", systemImage: "scalemass").font(.headline)
                Spacer()
                if let last = store.weights.last {
                    Text("\(String(format: "%.1f", last.kg)) 公斤 · \(Fmt.day(last.date))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("记一下") {
                    showWeight = true
                }
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    // MARK: 今天已记

    @ViewBuilder
    private var todayMeals: some View {
        let meals = store.meals(on: Date())
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("今天已记").font(.headline)
                if meals.isEmpty {
                    Text("还没有记录。漏了可以随时补记。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(meals) { meal in
                        Button {
                            editing = meal
                        } label: {
                            MealRow(meal: meal)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// 一条饮食记录的摘要行。
struct MealRow: View {
    @Environment(AppStore.self) private var store
    let meal: MealEntry

    var body: some View {
        let n = meal.nutrients(db: store.db)
        HStack(spacing: 12) {
            if let photo = meal.photoFile, let image = PhotoStore.load(photo) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: meal.mealType.symbol)
                    .font(.body)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(meal.displayTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(detail(n)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func detail(_ n: Nutrients) -> String {
        var parts = ["\(meal.mealType.label) \(Fmt.time(meal.date))"]
        if !store.settings.hideCalories { parts.append(Fmt.kcalRange(n)) }
        parts.append("蛋白质 \(Fmt.int(n.protein)) 克")
        return parts.joined(separator: " · ")
    }
}

struct WeightSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var kg = 60.0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(String(format: "%.1f", kg)) 公斤").font(.title.bold()).monospacedDigit()
                    Slider(value: $kg, in: 35...150, step: 0.1)
                    Stepper("微调 0.1 公斤", value: $kg, in: 35...150, step: 0.1)
                }
            }
            .navigationTitle("记录体重")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.addWeight(kg: (kg * 10).rounded() / 10)
                        dismiss()
                    }
                }
            }
            .onAppear {
                kg = store.weights.last?.kg ?? store.profile.body.weightKG ?? 60
            }
        }
    }
}

/// 系统相机。
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: CameraPicker

        init(_ parent: CameraPicker) {
            self.parent = parent
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            } else {
                parent.dismiss()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
