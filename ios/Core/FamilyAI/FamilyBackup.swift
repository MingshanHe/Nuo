import Foundation

/// 家用版没有云端：数据只在手机上，定期提醒导出一份。
enum FamilyBackup {
    private static let key = "family.lastExport"
    /// 隔这么多天没导出就提醒。
    static let reminderDays = 7

    static var lastExport: Date? { UserDefaults.standard.object(forKey: key) as? Date }

    static func markExported(_ date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: key)
    }

    static var lastExportText: String {
        guard let lastExport else { return "还没有导出过" }
        return lastExport.formatted(date: .abbreviated, time: .omitted)
    }

    /// 有记录、而且距上次导出（或第一次提醒）超过一周。
    static func needsReminder(hasRecords: Bool, now: Date = Date()) -> Bool {
        guard hasRecords else { return false }
        let reminded = UserDefaults.standard.object(forKey: "family.lastReminder") as? Date
        let reference = [lastExport, reminded].compactMap { $0 }.max()
        guard let reference else { return true }
        return now.timeIntervalSince(reference) > Double(reminderDays) * 86_400
    }

    static func markReminded(_ date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: "family.lastReminder")
    }
}
