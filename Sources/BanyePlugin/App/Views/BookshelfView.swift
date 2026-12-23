import SwiftUI
import UniformTypeIdentifiers

/// 书架页（按用户截图）：无继续阅读大卡片；筛选行全部/在读/未读/已读完/本地带计数；
/// 三列封面网格，封面左下已读%/未读，书名在下。
struct BookshelfView: View {
    @EnvironmentObject private var shelf: BookshelfRepository
    @EnvironmentObject private var sourceRepo: BookSourceRepository
    @EnvironmentObject private var downloader: DownloadManager

    @State private var filter: ShelfFilter = .all
    @State private var selectedBook: Book?
    @State private var toast: String?
    @State private var showImporter = false
    @State private var isImporting = false

    enum ShelfFilter: String, CaseIterable {
        case all = "全部", reading = "在读", unread = "未读", finished = "已读完", local = "本地"
        func matches(_ item: ShelfBook) -> Bool {
            switch self {
            case .all: return true
            case .reading: return item.progress > 0 && item.progress < 1
            case .unread: return item.progress <= 0
            case .finished: return item.progress >= 1
            case .local: return item.book.origin == LocalBookImporter.origin
            }
        }
    }

    private var filtered: [ShelfBook] { shelf.books.filter { filter.matches($0) } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterRow
                if shelf.books.isEmpty {
                    EmptyStateView(
                        icon: "books.vertical",
                        title: "书架还是空的",
                        message: "导入本地 TXT/EPUB，或到书源页导入书源后搜索"
                    )
                } else if filtered.isEmpty {
                    EmptyStateView(icon: "tray", title: "这个分类还没有书")
                } else {
                    gridContent
                }
            }
            .background(AppBackground())
            .navigationBarHidden(true)
            .navigationDestination(item: $selectedBook) { book in
                BookDetailView(book: book)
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
                if isImporting {
                    ProgressView("正在导入…")
                        .padding(12)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .toast($toast)
        }
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(ShelfFilter.allCases, id: \.self) { f in
                    let count = shelf.books.filter { f.matches($0) }.count
                    Button { filter = f } label: {
                        Text("\(f.rawValue) \(count)")
                            .font(.system(size: 17, weight: filter == f ? .semibold : .regular))
                            .foregroundStyle(filter == f ? Color.white : Color.primary)
                            .padding(.horizontal, filter == f ? 18 : 0)
                            .frame(height: 40)
                            .background(Capsule().fill(filter == f ? Color.blue : Color.clear))
                    }
                }
                Button { showImporter = true } label: {
                    Label("导入", systemImage: "plus")
                        .font(.system(size: 17))
                }
                .foregroundStyle(.primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var gridContent: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 16
            let width = (geo.size.width - 32 - spacing * 2) / 3
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: 3),
                          spacing: 22) {
                    ForEach(filtered) { item in
                        Button { selectedBook = item.book } label: {
                            gridCell(item, width: width)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { contextMenu(for: item) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 84)
            }
        }
    }

    private func gridCell(_ item: ShelfBook, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                BookCover(url: item.book.displayCover, width: width, height: width * 1.4,
                          fallbackText: item.book.name)
                Text(item.progress > 0 ? "已读 \(Int(item.progress * 100))%" : "未读")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(.leading, 8)
                    .padding(.bottom, 6)
                if item.hasUpdate {
                    VStack {
                        HStack {
                            Spacer()
                            Circle().fill(Color.red).frame(width: 10, height: 10)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        }
                        Spacer()
                    }
                    .padding(6)
                }
            }
            .frame(width: width, height: width * 1.4)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.book.name)
                .font(.system(size: 17))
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

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let name = try await LocalBookImporter.importBook(from: url, shelf: shelf)
                toast = "已导入《\(name)》"
                filter = .local
            } catch {
                toast = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}
