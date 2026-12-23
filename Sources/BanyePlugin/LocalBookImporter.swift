import Foundation
import Compression

/// 本地 TXT/EPUB 导入：拆章后写入书架目录与正文缓存，
/// 阅读器走原有缓存路径，无需书源。
enum LocalBookImporter {
    static let origin = "local"

    enum ImportError: LocalizedError {
        case unsupported, empty, badEpub
        var errorDescription: String? {
            switch self {
            case .unsupported: return "只支持 TXT / EPUB"
            case .empty: return "文件是空的"
            case .badEpub: return "EPUB 解析失败"
            }
        }
    }

    @MainActor
    static func importBook(from url: URL, shelf: BookshelfRepository) async throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()
        let title = url.deletingPathExtension().lastPathComponent
        let chaptersText: [(title: String, text: String)]
        switch ext {
        case "txt", "text":
            chaptersText = splitTXT(decodeText(data))
        case "epub":
            chaptersText = try parseEPUB(data)
        default:
            throw ImportError.unsupported
        }
        guard !chaptersText.isEmpty else { throw ImportError.empty }

        var book = Book()
        book.bookUrl = "local://\(UUID().uuidString)"
        book.origin = origin
        book.originName = "本地"
        book.name = title
        book.totalChapterNum = chaptersText.count
        book.canUpdate = false

        let chapters: [BookChapter] = chaptersText.enumerated().map { i, c in
            var ch = BookChapter()
            ch.url = "\(book.bookUrl)/\(i)"
            ch.title = c.title
            ch.bookUrl = book.bookUrl
            ch.index = i
            return ch
        }
        shelf.add(book)
        shelf.saveChapters(chapters, for: book.bookUrl)
        for (i, c) in chaptersText.enumerated() {
            shelf.saveContent(c.text, bookUrl: book.bookUrl, chapterIndex: i)
        }
        shelf.updateChapterCount(bookUrl: book.bookUrl, count: chapters.count)
        return title
    }

    private static func decodeText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func splitTXT(_ raw: String) -> [(String, String)] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let pattern = #"(?m)^[ \t]*(第[0-9零一二三四五六七八九十百千万两]+[章节回卷部集][^\n]{0,40}|Chapter\s+\d+[^\n]{0,40})[ \t]*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [("正文", text)]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else {
            // 无章节标记：按约 8000 字切分
            var parts: [(String, String)] = []
            var idx = text.startIndex
            var n = 1
            while idx < text.endIndex {
                let end = text.index(idx, offsetBy: 8000, limitedBy: text.endIndex) ?? text.endIndex
                parts.append(("第\(n)节", String(text[idx..<end])))
                idx = end; n += 1
            }
            return parts.filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        var result: [(String, String)] = []
        for (i, m) in matches.enumerated() {
            let title = ns.substring(with: m.range).trimmingCharacters(in: .whitespaces)
            let bodyStart = m.range.location + m.range.length
            let bodyEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result.append((title, body))
        }
        return result
    }

    // MARK: - EPUB（最小 zip 读取 + OPF spine 顺序 + 去标签）

    private static func parseEPUB(_ data: Data) throws -> [(String, String)] {
        let entries = try unzip(data)
        guard let container = entries["META-INF/container.xml"],
              let opfPath = firstMatch(in: String(decoding: container, as: UTF8.self),
                                       pattern: #"full-path="([^"]+)""#),
              let opfData = entries[opfPath] else { throw ImportError.badEpub }
        let opf = String(decoding: opfData, as: UTF8.self)
        let base = (opfPath as NSString).deletingLastPathComponent

        var manifest: [String: String] = [:]
        for m in allMatches(in: opf, pattern: #"<item[^>]+>"#) {
            if let id = firstMatch(in: m, pattern: #"id="([^"]+)""#),
               let href = firstMatch(in: m, pattern: #"href="([^"]+)""#) {
                manifest[id] = href.removingPercentEncoding ?? href
            }
        }
        var result: [(String, String)] = []
        for idref in allMatches(in: opf, pattern: #"<itemref[^>]+idref="([^"]+)""#, group: 1) {
            guard let href = manifest[idref] else { continue }
            let path = base.isEmpty ? href : "\(base)/\(href)"
            guard let htmlData = entries[path] ?? entries[href] else { continue }
            let html = String(decoding: htmlData, as: UTF8.self)
            let title = firstMatch(in: html, pattern: #"(?is)<title[^>]*>(.*?)</title>"#)
                .map(stripTags)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = stripTags(html).trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.count > 20 else { continue }
            result.append(((title?.isEmpty == false ? title! : "第\(result.count + 1)章"), body))
        }
        guard !result.isEmpty else { throw ImportError.badEpub }
        return result
    }

    private static func stripTags(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: #"(?is)<(script|style)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(p|div|h[1-6]|li|tr)>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br[^>]*>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                        "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    private static func firstMatch(in s: String, pattern: String, group: Int = 1) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)),
              m.numberOfRanges > group else { return nil }
        return (s as NSString).substring(with: m.range(at: group))
    }

    private static func allMatches(in s: String, pattern: String, group: Int = 0) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: group)) }
    }

    /// 最小 zip 读取（stored + deflate），够 EPUB 用。
    private static func unzip(_ data: Data) throws -> [String: Data] {
        var result: [String: Data] = [:]
        var offset = 0
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        while offset + 30 <= bytes.count, u32(offset) == 0x04034b50 {
            let method = u16(offset + 8)
            let compSize = u32(offset + 18)
            let nameLen = u16(offset + 26)
            let extraLen = u16(offset + 28)
            let nameStart = offset + 30
            guard nameStart + nameLen + extraLen + compSize <= bytes.count else { break }
            let name = String(decoding: bytes[nameStart..<nameStart + nameLen], as: UTF8.self)
            let bodyStart = nameStart + nameLen + extraLen
            let comp = Data(bytes[bodyStart..<bodyStart + compSize])
            if method == 0 {
                result[name] = comp
            } else if method == 8, let inflated = inflate(comp) {
                result[name] = inflated
            }
            offset = bodyStart + compSize
        }
        guard !result.isEmpty else { throw ImportError.badEpub }
        return result
    }

    private static func inflate(_ data: Data) -> Data? {
        var out = Data()
        let chunk = 1 << 16
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: dummy, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { return nil }
        defer { compression_stream_destroy(&stream) }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data? in
            stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = data.count
            var buffer = [UInt8](repeating: 0, count: chunk)
            while true {
                let status = buffer.withUnsafeMutableBufferPointer { dst -> compression_status in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                out.append(buffer, count: chunk - stream.dst_size)
                if status == COMPRESSION_STATUS_END { return out }
                if status != COMPRESSION_STATUS_OK { return nil }
                if stream.src_size == 0 && stream.dst_size != 0 { return out.isEmpty ? nil : out }
            }
        }
    }
}
