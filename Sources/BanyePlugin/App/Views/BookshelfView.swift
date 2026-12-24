import SwiftUI
import UniformTypeIdentifiers

/// 书架页：白色背景、无筛选行、无底部继续阅读；三列封面网格，
/// 封面左下已读%/未读，书名在下。本地导入由右上角菜单触发。
struct BookshelfView: View {
    @EnvironmentObject private var shelf: BookshelfRepository
    @EnvironmentObject private var sourceRepo: BookSourceRepository
    @EnvironmentObject private var downloader: DownloadManager

    var onDiscover: () -> Void = {}
    @ObservedObject private var chrome = BanyeChromeState.shared
    @State private var selectedBook: Book?
    @State private var reading: ShelfReading?
    @State private var isOpening = false
    @State private var toast: String?
    @State private var showImporter = false
    /// 书籍更新检测：上次检测时间，1 小时检测一次（1.6.3）
    @AppStorage("shelf.lastUpdateCheck") private var lastUpdateCheck: Double = 0
    @State private var checkingUpdates = false
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            Group {
                if shelf.books.isEmpty {
                    emptyContent
                } else if chrome.shelfListMode {
                    listContent
                } else {
                    gridContent
                }
            }
            .background(AppBackground())
            .navigationBarHidden(true)
            .fullScreenCover(item: $reading) { target in
                ReaderHostView(book: target.book, chapters: target.chapters,
                               startIndex: target.index, startPosition: target.position) { _, _ in }
                    .environmentObject(BookSourceRepository.shared)
                    .environmentObject(BookshelfRepository.shared)
                    .environmentObject(DownloadManager.shared)
            }
            .fullScreenCover(item: $selectedBook) { book in
                BookDetailView(book: book)
                    .environmentObject(BookSourceRepository.shared)
                    .environmentObject(BookshelfRepository.shared)
                    .environmentObject(DownloadManager.shared)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: {
                        Label("导入本地书", systemImage: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.plainText, .epub, .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .overlay(alignment: .top) {
                if isImporting || isOpening {
                    ProgressView(isOpening ? "正在打开…" : "正在导入…")
                        .padding(12)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .toast($toast)
            .onChange(of: chrome.importRequest) { _, _ in showImporter = true }
            .task {
                // 打开书架先看是否到期，之后应用打开期间每分钟醒一次，
                // 到 1 小时就检测一轮有无新章节
                while !Task.isCancelled {
                    if Date().timeIntervalSince1970 - lastUpdateCheck >= 3600 {
                        await checkBookUpdates()
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                }
            }
        }
    }

    private var emptyContent: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.blue)
            Text("书架空空如也")
                .font(.system(size: 20, weight: .semibold))
            Text("在「发现」中探索书源分类与热门好书，\n或一键导入本地 TXT / EPUB 书籍畅读")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button { onDiscover() } label: {
                    Label("前往发现", systemImage: "sparkles")
                        .font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 18).frame(height: 44)
                        .background(Capsule().fill(Color.blue))
                        .foregroundStyle(.white)
                }
                Button { showImporter = true } label: {
                    Label("导入本地", systemImage: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 18).frame(height: 44)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.top, 6)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gridContent: some View {
        GeometryReader { geo in
            // 1.6.1：一排最多 3 本，封面只比四列时大一点点（上限 96），
            // 剩余宽度全部分给间距，一排尺寸与间距平均分，不挤在一起
            let width = min(96, (geo.size.width - 32 - 40) / 3)
            let spacing = max(20, (geo.size.width - 32 - width * 3) / 2)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: 3),
                          spacing: 20) {
                    ForEach(shelf.books) { item in
                        Button { openReading(item.book) } label: {
                            gridCell(item, width: width)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { contextMenu(for: item) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 54)
                .padding(.bottom, 24)
            }
        }
    }

    private var listContent: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(shelf.books) { item in
                    Button { openReading(item.book) } label: {
                        HStack(spacing: 14) {
                            BookCover(url: item.book.displayCover, width: 52, height: 73,
                                      fallbackText: item.book.name)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.book.name).font(.system(size: 17))
                                    .foregroundStyle(.primary).lineLimit(1)
                                Text(item.progress > 0 ? "已读 \(Int(item.progress * 100))%" : "未读")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.hasUpdate {
                                Circle().fill(Color.red).frame(width: 10, height: 10)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { contextMenu(for: item) }
                    Divider().padding(.leading, 82)
                }
            }
            .padding(.top, 54)
            .padding(.bottom, 24)
        }
    }

    private func gridCell(_ item: ShelfBook, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                BookCover(url: item.book.displayCover, width: width, height: width * 1.4,
                          fallbackText: item.book.name)
                Text(item.progress > 0 ? "已读 \(Int(item.progress * 100))%" : "未读")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(.leading, 6)
                    .padding(.bottom, 5)
                if item.hasUpdate {
                    // 1.6.3 更新红点在封面右下角
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Circle().fill(Color.red).frame(width: 10, height: 10)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: width, height: width * 1.4)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.book.name)
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
        }
    }

    @ViewBuilder
    private func contextMenu(for item: ShelfBook) -> some View {
        Button { selectedBook = item.book } label: { Label("查看详情", systemImage: "info.circle") }
        if item.hasUpdate {
            Button { shelf.markUpdateSeen(bookUrl: item.book.bookUrl) } label: {
                Label("标记已读", systemImage: "checkmark.circle")
            }
        }
        Button(role: .destructive) {
            withAnimation { shelf.remove(item.book.bookUrl) }
            toast = "已从书架移除"
        } label: { Label("移出书架", systemImage: "trash") }
    }

    /// 书籍更新检测：逐本拉最新目录比章节数，有新章节的书封面右下角红点。
    /// 本地书/找不到书源的跳过；单本失败不影响其他书。
    private func checkBookUpdates() async {
        guard !checkingUpdates, !shelf.books.isEmpty else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        lastUpdateCheck = Date().timeIntervalSince1970
        let targets: [(Book, BookSource)] = shelf.books.compactMap { item in
            guard item.book.canUpdate,
                  let source = sourceRepo.source(for: item.book.origin) else { return nil }
            return (item.book, source)
        }
        guard !targets.isEmpty else { return }
        // 每批 4 本并发，避免书多时串行太久、也避免一口气打爆书源
        var index = 0
        while index < targets.count {
            let batch = Array(targets[index..<min(index + 4, targets.count)])
            index += batch.count
            await withTaskGroup(of: (String, [BookChapter])?.self) { group in
                for (book, source) in batch {
                    group.addTask {
                        guard let chapters = try? await WebBook.chapterList(source: source, book: book),
                              !chapters.isEmpty else { return nil }
                        return (book.bookUrl, chapters)
                    }
                }
                for await result in group {
                    if let (bookUrl, chapters) = result {
                        shelf.applyUpdateCheck(bookUrl: bookUrl, chapters: chapters)
                    }
                }
            }
        }
    }

    /// 书架点书直接进阅读（续上次进度），详情从阅读页右上角菜单进。
    private func openReading(_ book: Book) {
        guard !isOpening else { return }
        isOpening = true
        Task {
            defer { isOpening = false }
            var detail = book
            var chapters = shelf.loadChapters(for: book.bookUrl)
            if chapters.isEmpty {
                guard let source = sourceRepo.source(for: book.origin) else {
                    // 1.5.26：目录失败也能点进去，详情页提示换源，不只弹提示
                    selectedBook = detail
                    return
                }
                do {
                    detail = try await WebBook.bookInfo(source: source, book: detail)
                    chapters = try await WebBook.chapterList(source: source, book: detail)
                } catch {
                    selectedBook = detail
                    return
                }
            }
            guard let position = shelf.beginReading(book: detail, chapters: chapters) else {
                selectedBook = detail
                return
            }
            reading = ShelfReading(book: detail, chapters: chapters,
                                   index: position.chapter, position: position.offset)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let name = try await LocalBookImporter.importBook(from: url, shelf: shelf)
                toast = "已导入《\(name)》"
            } catch {
                toast = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}


/// 书架直达阅读目标，用于 fullScreenCover(item:)
private struct ShelfReading: Identifiable {
    let book: Book
    let chapters: [BookChapter]
    let index: Int
    let position: Int
    var id: String { book.bookUrl }
}
