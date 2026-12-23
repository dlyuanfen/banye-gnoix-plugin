// Swift 实现及修改：Yuedu 项目，2026-09-14。
// 来源与许可见仓库根目录 THIRD_PARTY_NOTICES.md（GPL-3.0）。
import Foundation

/// 书源验证结果持久化：bookSourceUrl -> 可用/不可用。
///
/// 验证结果以前只存在书源页的 @State 里，离开页面就丢，
/// 搜索也用不上。落盘后搜索可优先查验证可用的源、把不可用的排最后。
public enum SourceValidationStore {
    private static let key = "source.validation.v1"

    public static func load() -> [String: Bool] {
        guard let dict = UserDefaults.standard.dictionary(forKey: key) else { return [:] }
        var result: [String: Bool] = [:]
        for (url, value) in dict {
            if let flag = value as? Bool { result[url] = flag }
        }
        return result
    }

    public static func save(_ validation: [String: Bool]) {
        UserDefaults.standard.set(validation, forKey: key)
    }
}
