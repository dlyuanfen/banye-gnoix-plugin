import SwiftUI
import UniformTypeIdentifiers

/// 全量备份：设置、书源、书籍（含进度）、目录、书签、过滤词、听书源一个文件。
struct ReaderBackup: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var defaults: [String: BackupValue] = [:]
    var sources: [BookSource] = []
    var books: [ShelfBook] = []
    var chapters: [String: [BookChapter]] = [:]
    var bookmarks: [String: [Bookmark]] = [:]
    /// 自定义阅读背景图（JPEG 数据），旧备份无此字段
    var backgroundImage: Data?
}

enum BackupValue: Codable {
    case string(String)
    case double(Double)
    case int(Int)
    case bool(Bool)
    case data(Data)

    private enum CodingKeys: String, CodingKey { case type, value }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .string(let v): try c.encode("s", forKey: .type); try c.encode(v, forKey: .value)
        case .double(let v): try c.encode("d", forKey: .type); try c.encode(v, forKey: .value)
        case .int(let v): try c.encode("i", forKey: .type); try c.encode(v, forKey: .value)
        case .bool(let v): try c.encode("b", forKey: .type); try c.encode(v, forKey: .value)
        case .data(let v): try c.encode("data", forKey: .type); try c.encode(v, forKey: .value)
        }
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "d": self = .double(try c.decode(Double.self, forKey: .value))
        case "i": self = .int(try c.decode(Int.self, forKey: .value))
        case "b": self = .bool(try c.decode(Bool.self, forKey: .value))
        case "data": self = .data(try c.decode(Data.self, forKey: .value))
        default: self = .string(try c.decode(String.self, forKey: .value))
        }
    }
    var raw: Any {
        switch self {
        case .string(let v): return v
        case .double(let v): return v
        case .int(let v): return v
        case .bool(let v): return v
        case .data(let v): return v
        }
    }
}

@MainActor
enum BackupManager {
    /// 备份的设置键：阅读排版/主题/翻页/过滤、启动、发现、搜索历史、听书
    static let defaultKeys = [
        "reader.themeId", "reader.darkMode", "reader.fontSize", "reader.lineSpacing", "reader.pageMargin",
        "reader.keepScreenOn", "reader.fontName", "reader.dim", "reader.pageTurnMode",
        "reader.filterEnabled", "reader.filterWords", "reader.immersive",
        "reader.keepScreenMode", "reader.homeIndicator", "reader.statusBarMode",
        "reader.longPressMenu", "reader.swipeExit", "reader.swipeExitSensitivity",
        "reader.titlePosition", "reader.titleSize", "reader.showTitle", "reader.scriptMode",
        "reader.tapLeft", "reader.tapCenter", "reader.tapRight", "reader.orientation",
        "reader.autoScrollGesture", "reader.autoScrollSeconds", "reader.autoScrollAnimation",
        "reader.ttsMode", "reader.layoutPreset",
        "shelf.autoResume", "discover.sourceUrl", "search.history",
        "tts.sourceId", "tts.voicePer", "tts.speed", "tts.customSources"
    ]

    static func makeBackup(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) -> Data? {
        var backup = ReaderBackup()
        let defaults = UserDefaults.standard
        // 按键的已知类型取值，避免 NSNumber 把 Double 0 误判成 Bool
        let doubleKeys: Set<String> = ["reader.fontSize", "reader.lineSpacing",
                                       "reader.pageMargin", "reader.dim", "tts.speed",
                                       "reader.swipeExitSensitivity", "reader.titleSize",
                                       "reader.autoScrollSeconds"]
        let boolKeys: Set<String> = ["reader.keepScreenOn", "reader.filterEnabled",
                                     "reader.immersive", "shelf.autoResume",
                                     "reader.longPressMenu", "reader.swipeExit",
                                     "reader.showTitle", "reader.autoScrollGesture"]
        for key in defaultKeys {
            guard defaults.object(forKey: key) != nil else { continue }
            if doubleKeys.contains(key) {
                backup.defaults[key] = .double(defaults.double(forKey: key))
            } else if boolKeys.contains(key) {
                backup.defaults[key] = .bool(defaults.bool(forKey: key))
            } else if key == "tts.voicePer" {
                backup.defaults[key] = .int(defaults.integer(forKey: key))
            } else if key == "tts.customSources" {
                if let data = defaults.data(forKey: key) { backup.defaults[key] = .data(data) }
            } else if let value = defaults.string(forKey: key) {
                backup.defaults[key] = .string(value)
            }
        }
        backup.backgroundImage = ReaderBackgroundStore.shared.storedData
        backup.sources = sourceRepo.sources
        backup.books = shelf.books
        for entry in shelf.books {
            let chapters = shelf.loadChapters(for: entry.book.bookUrl)
            if !chapters.isEmpty { backup.chapters[entry.book.bookUrl] = chapters }
            let marks = shelf.bookmarks(for: entry.book.bookUrl)
            if !marks.isEmpty { backup.bookmarks[entry.book.bookUrl] = marks }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(backup)
    }

    /// 合并备份（1.6.4）：新备份与 GitHub 旧备份取并集，只补新增不覆盖丢失。
    /// 书源按地址、书籍按书址合并（同书保留阅读进度更靠前的），
    /// 目录取更长的，书签去重合并，设置新值优先但旧独有键保留，背景图新优先。
    static func mergeBackup(newData: Data, oldData: Data) -> Data? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var merged = try? decoder.decode(ReaderBackup.self, from: newData),
              let old = try? decoder.decode(ReaderBackup.self, from: oldData) else { return nil }
        for (key, value) in old.defaults where merged.defaults[key] == nil {
            merged.defaults[key] = value
        }
        var sourceByUrl: [String: BookSource] = [:]
        for source in old.sources { sourceByUrl[source.bookSourceUrl] = source }
        for source in merged.sources { sourceByUrl[source.bookSourceUrl] = source }
        merged.sources = Array(sourceByUrl.values)
        var bookByUrl: [String: ShelfBook] = [:]
        for entry in old.books { bookByUrl[entry.book.bookUrl] = entry }
        for entry in merged.books {
            if let existing = bookByUrl[entry.book.bookUrl] {
                let oldProgress = (existing.book.durChapterIndex, existing.book.durChapterPos)
                let newProgress = (entry.book.durChapterIndex, entry.book.durChapterPos)
                bookByUrl[entry.book.bookUrl] = newProgress >= oldProgress ? entry : existing
            } else {
                bookByUrl[entry.book.bookUrl] = entry
            }
        }
        merged.books = Array(bookByUrl.values)
        for (url, chapters) in old.chapters {
            if let current = merged.chapters[url] {
                if chapters.count > current.count { merged.chapters[url] = chapters }
            } else {
                merged.chapters[url] = chapters
            }
        }
        for (url, marks) in old.bookmarks {
            var seen = Set((merged.bookmarks[url] ?? []).map(\.id))
            var combined = merged.bookmarks[url] ?? []
            for mark in marks where !seen.contains(mark.id) {
                combined.append(mark)
                seen.insert(mark.id)
            }
            merged.bookmarks[url] = combined
        }
        if merged.backgroundImage == nil { merged.backgroundImage = old.backgroundImage }
        merged.exportedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(merged)
    }

    /// 一键还原（重置本机）：清掉本机全部设置、书源、书籍、进度、目录、
    /// 书签、缓存、背景图、阅读统计与听书设置。只动手机端，
    /// 不删除 GitHub 备份，也不退出 GitHub 登录，之后可从 GitHub 还原（1.6.2）。
    static func resetLocal(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) {
        let defaults = UserDefaults.standard
        for key in defaultKeys { defaults.removeObject(forKey: key) }
        sourceRepo.replaceAll([])
        shelf.replaceAll(books: [], chapters: [:], bookmarks: [:])
        shelf.clearAllLocalData()
        shelf.flush()
        ReaderBackgroundStore.shared.clear()
        ReadingStatsStore.shared.reset()
        BanyeTTS.shared.reloadFromDefaults()
    }

    /// 导入备份：整体覆盖当前设置/书源/书架，返回摘要或 nil（格式不对）
    static func restore(_ data: Data, shelf: BookshelfRepository,
                        sourceRepo: BookSourceRepository) -> String? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(ReaderBackup.self, from: data) else { return nil }
        let defaults = UserDefaults.standard
        for (key, value) in backup.defaults where defaultKeys.contains(key) {
            defaults.set(value.raw, forKey: key)
        }
        sourceRepo.replaceAll(backup.sources)
        shelf.replaceAll(books: backup.books, chapters: backup.chapters, bookmarks: backup.bookmarks)
        if let imageData = backup.backgroundImage {
            ReaderBackgroundStore.shared.save(imageData)
        }
        BanyeTTS.shared.reloadFromDefaults()
        return "已导入备份：书源 \(backup.sources.count) 个，书籍 \(backup.books.count) 本"
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
