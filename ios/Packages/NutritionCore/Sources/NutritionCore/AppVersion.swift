import Foundation

/// App 版本号的比较，用于后端下发的“最低可用版本”检查。
public enum AppVersion {
    /// current 是否低于 minimum。按点分的数字逐段比较，缺的段当作 0。
    /// 任何一边读不懂（空的、带字母的）都不算低，免得误挡住用户。
    public static func isOlder(_ current: String, than minimum: String) -> Bool {
        guard let left = parts(current), let right = parts(minimum) else { return false }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    static func parts(_ version: String) -> [Int]? {
        let pieces = version.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty else { return nil }
        var result: [Int] = []
        for piece in pieces {
            guard let number = Int(piece), number >= 0 else { return nil }
            result.append(number)
        }
        return result
    }
}
