import Foundation
import UserNotifications

/// 饮水提醒：本地通知，按用户设定的时段和间隔发出，当天达标后停止。
enum WaterReminderScheduler {
    private static let prefix = "water-"
    private static let daysAhead = 4
    private static let maxPending = 48

    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// 一天里会提醒的时刻（从零点起的分钟数）。
    static func slots(_ settings: WaterReminderSettings) -> [Int] {
        let interval = max(30, settings.intervalMinutes)
        let start = settings.startHour * 60
        let end = max(start, settings.endHour * 60)
        return Array(stride(from: start, through: end, by: interval))
    }

    static func reschedule(settings: WaterReminderSettings, reachedGoalToday: Bool) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
        guard settings.enabled else { return }

        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        var count = 0
        for offset in 0..<daysAhead {
            // 今天达标后，今天剩下的提醒不再发。
            if offset == 0, reachedGoalToday { continue }
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            for minute in slots(settings) {
                guard count < maxPending,
                      let fire = calendar.date(byAdding: .minute, value: minute, to: day), fire > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "喝口水"
                content.body = "起来活动一下，顺手喝一杯。"
                content.sound = .default
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let request = UNNotificationRequest(identifier: "\(prefix)\(offset)-\(minute)", content: content, trigger: trigger)
                try? await center.add(request)
                count += 1
            }
        }
    }
}

/// 做菜计时：App 退到后台时也能响。
enum CookTimerNotifier {
    private static let identifier = "cook-timer"

    static func schedule(after seconds: Int, stepText: String) {
        guard seconds > 0 else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "计时结束"
            content.body = stepText
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(seconds), repeats: false)
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        }
    }

    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}
