import SwiftUI
import UIKit
import GnoixPluginKit

enum BanyePaths {
    static var bundle: Bundle {
        // 资源以 folder 引用进 framework 的 BanyeResources 子目录
        if let url = Bundle(for: BanyePluginEntry.self).url(forResource: "BanyeResources", withExtension: nil),
           let b = Bundle(url: url) { return b }
        return Bundle(for: BanyePluginEntry.self)
    }
}

@objc(BanyePluginEntry)
@MainActor
public final class BanyePluginEntry: NSObject, GnoixPluginEntryPoint {
    @objc public static func register() { BanyeModuleRegistrar.registerModule() }
}

@MainActor
public final class BanyeModule: GnoixModule {
    public static var descriptor: GnoixModuleDescriptor {
        GnoixModuleDescriptor(id: "banye", title: "半页", iconSystemName: "book.fill", order: 51, version: "1.0.0")
    }
    public static var capabilities: Set<GnoixCapability> { [.backgroundAudio, .largeCache] }
    private var context: GnoixModuleContext?
    public init() {}
    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        self.context = context
        return AnyView(BanyeRootView()
            .environmentObject(BookSourceRepository.shared)
            .environmentObject(BookshelfRepository.shared)
            .environmentObject(DownloadManager.shared)
            .tint(DS.accent))
    }
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        AnyView(SettingsView()
            .environmentObject(BookSourceRepository.shared)
            .environmentObject(BookshelfRepository.shared)
            .environmentObject(DownloadManager.shared))
    }
    public func moduleDidActivate() {}
    public func moduleDidDeactivate() { BanyeTTS.shared.stop() }
    public func moduleWillUnload() { context = nil }
}

enum BanyePage: Int { case shelf, discover, search, sources, settings }

/// 阅读页底栏显隐的内存状态。不用 @AppStorage：UserDefaults 写入 + 跨视图失效
/// 会在进出阅读转场中途触发整树重绘，是香色昨晚卡顿/底栏抖动的同类问题。
@MainActor
final class BanyeChromeState: ObservableObject {
    static let shared = BanyeChromeState()
    @Published var isReading = false
    private init() {}
    func setReading(_ value: Bool) {
        guard isReading != value else { return }
        var tx = Transaction(); tx.animation = nil
        withTransaction(tx) { isReading = value }
    }
}

struct BanyeRootView: View {
    @EnvironmentObject private var shelf: BookshelfRepository
    @State private var page: BanyePage = .shelf
    @State private var visited: Set<BanyePage> = [.shelf]
    @State private var pendingSearch: String?
    @State private var showHouseMenu = false
    @State private var resume: ResumeSession?
    @ObservedObject private var chrome = BanyeChromeState.shared
    @State private var cachedResume: BookshelfRepository.ResumeTarget?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topBar
                ZStack {
                    pageView(.shelf) { BookshelfView() }
                    pageView(.discover) {
                        DiscoverView { keyword in pendingSearch = keyword; page = .search }
                    }
                    pageView(.search) { SearchView(pendingKeyword: $pendingSearch) }
                    pageView(.sources) { BookSourceView() }
                    pageView(.settings) { SettingsView() }
                }
            }
            // 底胶囊常驻挂载，只切透明度/命中：移除/插入会触发布局重算，
            // 退出阅读转场中途重新插入正是底栏抖动/不回来的来源。
            bottomCapsule
                .opacity(chrome.isReading ? 0 : 1)
                .allowsHitTesting(!chrome.isReading)
                .accessibilityHidden(chrome.isReading)
        }
        .fullScreenCover(item: $resume) { session in
            ReaderHostView(book: session.target.book, chapters: session.target.chapters,
                           startIndex: session.target.chapterIndex,
                           startPosition: session.target.position) { _, _ in }
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
        }
        .environmentObject(chrome)
        .onAppear { chrome.setReading(false); refreshResume() }
        .onChange(of: page) { _, newPage in visited.insert(newPage) }
        .onChange(of: chrome.isReading) { _, reading in
            if !reading { refreshResume() }
        }
    }

    @ViewBuilder
    private func pageView<Content: View>(_ p: BanyePage, @ViewBuilder content: () -> Content) -> some View {
        // 只挂载访问过的页面：五页全常驻会让每次重绘/转场都布局全部页面，
        // 是进入阅读卡顿的来源之一。访问过后保持挂载，保住各页状态。
        if visited.contains(p) {
            content()
                .opacity(page == p ? 1 : 0)
                .allowsHitTesting(page == p)
                .accessibilityHidden(page != p)
        }
    }

    // 顶部：左圆形搜索、中间书架/发现分段、右菜单+•••胶囊（按用户截图，无书海）
    private var topBar: some View {
        HStack(spacing: 12) {
            Button { page = .search } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
            }
            .foregroundStyle(.primary)
            Spacer()
            HStack(spacing: 2) {
                segmentButton("书架", .shelf)
                segmentButton("发现", .discover)
            }
            .padding(4)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            Spacer()
            HStack(spacing: 18) {
                Menu {
                    Button { page = .sources } label: { Label("书源管理", systemImage: "square.stack.3d.up") }
                    Button { page = .settings } label: { Label("设置", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 20, weight: .medium))
                }
                Menu {
                    Button { page = .search } label: { Label("搜索", systemImage: "magnifyingglass") }
                    Button { page = .settings } label: { Label("设置", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 24))
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .frame(height: 52)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func segmentButton(_ title: String, _ p: BanyePage) -> some View {
        Button { page = p } label: {
            Text(title)
                .font(.system(size: 17, weight: page == p ? .semibold : .regular))
                .foregroundStyle(page == p ? Color.primary : Color.secondary)
                .padding(.horizontal, 22)
                .frame(height: 40)
                .background(Capsule().fill(page == p ? Color(.systemBackground) : Color.clear))
        }
    }

    // 底部：继续阅读短胶囊 + 小房子同排等高、约 1mm 间隔
    private var bottomCapsule: some View {
        HStack(spacing: 6) {
            Button {
                if let target = cachedResume {
                    resume = ResumeSession(target: target)
                } else { page = .shelf }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "book.pages").font(.system(size: 15))
                    Text(continueTitle).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            }
            .foregroundStyle(.primary)
            Button { showHouseMenu = true } label: {
                Image(systemName: "house.fill")
                    .font(.system(size: 20))
                    .frame(width: 52, height: 52)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            }
            .foregroundStyle(.primary)
            .confirmationDialog("半页", isPresented: $showHouseMenu, titleVisibility: .hidden) {
                Button("书架") { page = .shelf }
                Button("搜索") { page = .search }
                Button("书源") { page = .sources }
                Button("设置") { page = .settings }
                Button("取消", role: .cancel) {}
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var continueTitle: String {
        if let target = cachedResume {
            return "继续阅读 · \(target.book.name)"
        }
        return "继续阅读"
    }

    /// resumeCandidate() 会同步读盘解码整本目录，绝不能在 body 里调（每次渲染都读）。
    /// 只在出现/退出阅读时刷新缓存，读盘放后台。
    private func refreshResume() {
        let repository = shelf
        guard let entry = shelf.books
            .filter({ $0.lastReadAt != nil })
            .max(by: { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) })
        else { cachedResume = nil; return }
        Task.detached(priority: .utility) {
            let chapters = repository.loadChapters(for: entry.book.bookUrl)
            guard !chapters.isEmpty else {
                await MainActor.run { cachedResume = nil }
                return
            }
            let index = max(0, min(entry.book.durChapterIndex, chapters.count - 1))
            let target = BookshelfRepository.ResumeTarget(
                book: entry.book, chapters: chapters,
                chapterIndex: index, position: max(0, entry.book.durChapterPos))
            await MainActor.run { cachedResume = target }
        }
    }
}

struct ResumeSession: Identifiable {
    let target: BookshelfRepository.ResumeTarget
    var id: String { target.book.bookUrl }
}
