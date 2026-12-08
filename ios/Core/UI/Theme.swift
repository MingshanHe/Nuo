import SwiftUI
import NutritionCore

enum Theme {
    static let accent = Color(red: 0.13, green: 0.58, blue: 0.40)
    static let warm = Color(red: 0.95, green: 0.55, blue: 0.20)
    static let water = Color(red: 0.22, green: 0.55, blue: 0.93)
    static let protein = Color(red: 0.85, green: 0.35, blue: 0.40)
    static let screen = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let cornerRadius: CGFloat = 18
}

/// 圆角卡片容器。
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }
}

/// 可点选的标签。
struct Chip: View {
    let title: String
    var systemImage: String? = nil
    let selected: Bool
    var tint: Color = Theme.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage).font(.footnote)
                }
                Text(title).font(.subheadline)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? tint : Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 自动换行的横向布局，用来排标签。
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width
            widest = max(widest, x)
            x += spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 环形进度。
struct ProgressRing: View {
    let progress: Double
    var lineWidth: CGFloat = 12
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.15), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.4), value: progress)
    }
}

/// 一条横向进度，带标题和数值。
struct LabeledBar: View {
    let title: String
    let valueText: String
    let progress: Double
    var tint: Color = Theme.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(valueText).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.15))
                    Capsule().fill(tint).frame(width: geo.size.width * min(max(progress, 0), 1))
                }
            }
            .frame(height: 8)
            .animation(.easeOut(duration: 0.4), value: progress)
        }
    }
}

/// “估算”“规则生成”这类来源标注。
struct SourceTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(tint.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - 文案与格式

enum Fmt {
    /// 热量区间，例如“约 420–630 千卡”。
    static func kcalRange(_ n: Nutrients) -> String {
        let r = n.kcalRange
        return "约 \(r.lowerBound)–\(r.upperBound) 千卡"
    }

    static func grams(_ value: Double) -> String {
        if value >= 10 || value == value.rounded() { return "\(Int(value.rounded())) 克" }
        return String(format: "%.1f 克", value)
    }

    static func int(_ value: Double) -> String { "\(Int(value.rounded()))" }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今天" }
        if cal.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.month().day().weekday(.abbreviated))
    }

    static func duration(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    static func minutes(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds % 60 == 0 { return "\(seconds / 60) 分钟" }
        return "\(seconds / 60) 分 \(seconds % 60) 秒"
    }
}

extension BodyState {
    var symbol: String {
        switch self {
        case .tired: return "battery.25"
        case .postWorkout: return "figure.run"
        case .upsetStomach: return "cross.case"
        case .cold: return "thermometer.medium"
        case .lateNight: return "moon.zzz"
        case .afterDrinking: return "wineglass"
        case .noAppetite: return "fork.knife"
        case .treat: return "sparkles"
        }
    }
}

extension MealType {
    var symbol: String {
        switch self {
        case .breakfast: return "sunrise"
        case .lunch: return "sun.max"
        case .dinner: return "moon.stars"
        case .snack: return "cup.and.saucer"
        }
    }
}

extension DrinkType {
    var symbol: String {
        switch self {
        case .water: return "drop"
        case .tea: return "leaf"
        case .coffee: return "cup.and.saucer"
        case .sugary: return "waterbottle"
        }
    }
}
