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
        GnoixModuleDescriptor(id: "banye", title: "半页", iconSystemName: "book.fill", order: 51, version: "1.2.0")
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
    /// 右上角菜单「本地导入」触发书架文件选择器（计数变化即触发）
    @Published var importRequest = 0
    /// 书籍详情页打开计数：>0 时隐藏壳顶部导航（详情页全屏、只留自带二级栏）。
    /// 用计数不用 Bool：阅读页里再开详情时，底层详情 onDisappear 不会误恢复顶栏。
    @Published var detailOpenCount = 0
    /// 书架列表模式（false=网格，true=列表），右上角四格图标切换
    @Published var shelfListMode = false
    private init() {}
    func setReading(_ value: Bool) {
        guard isReading != value else { return }
        var tx = Transaction(); tx.animation = nil
        withTransaction(tx) { isReading = value }
    }
}

struct BanyeRootView: View {
    @State private var page: BanyePage = .shelf
    @State private var visited: Set<BanyePage> = [.shelf]
    @State private var pendingSearch: String?
    @State private var showSearch = false
    @State private var showSources = false
    @State private var showSettings = false
    @ObservedObject private var chrome = BanyeChromeState.shared

    var body: some View {
        ZStack {
            pageView(.shelf) { BookshelfView(onDiscover: { page = .discover }) }
            pageView(.discover) {
                DiscoverView { keyword in pendingSearch = keyword; showSearch = true }
            }
        }
        // 顶部导航毛玻璃：safeAreaInset 让书架/发现内容向上滑时从导航栏
        // 底下穿过，被 topBar 的 material 背景模糊遮住，不与导航文字重叠看清。
        .safeAreaInset(edge: .top, spacing: 0) {
            if chrome.detailOpenCount == 0 { topBar }
        }
        .background(Color(light: .white, dark: .black).ignoresSafeArea())
        // 搜索向上弹出 sheet，下拉关闭（按用户视频），不做整页跳转
        .sheet(isPresented: $showSearch) {
            SearchView(pendingKeyword: $pendingSearch, onBack: { showSearch = false })
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        // 设置/书源和搜索一样向上弹出 sheet、下拉关闭
        .sheet(isPresented: $showSources) {
            BookSourceView()
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .environmentObject(chrome)
        .onAppear { chrome.setReading(false) }
        .onChange(of: page) { _, newPage in visited.insert(newPage) }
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

    // 顶部小导航（按用户视频）：左小搜索圆、中间小分段书架/发现（无书海）、
    // 右上小胶囊（网格+···），原小房子内容全部集成到右上角菜单。
    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showSearch = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
            }
            .foregroundStyle(.primary)
            .accessibilityLabel("搜索")
            Spacer()
            HStack(spacing: 2) {
                segmentButton("书架", .shelf)
                segmentButton("发现", .discover)
            }
            .padding(3)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            Spacer()
            HStack(spacing: 16) {
                // 四格图标：书架列表模式选择（网格/列表切换），不是菜单
                Button { chrome.shelfListMode.toggle() } label: {
                    Image(systemName: chrome.shelfListMode ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 16, weight: .medium))
                }
                .accessibilityLabel(chrome.shelfListMode ? "切换为网格" : "切换为列表")
                // 三个点：选项菜单
                Menu {
                    Button { page = .shelf } label: { Label("书架", systemImage: "books.vertical") }
                    Button { page = .discover } label: { Label("发现", systemImage: "sparkles") }
                    Button { showSearch = true } label: { Label("搜索", systemImage: "magnifyingglass") }
                    Button { showSources = true } label: { Label("书源管理", systemImage: "square.stack.3d.up") }
                    Button {
                        page = .shelf
                        chrome.importRequest += 1
                    } label: { Label("本地导入 TXT/EPUB", systemImage: "square.and.arrow.down") }
                    Button { showSettings = true } label: { Label("设置", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 19))
                }
                .accessibilityLabel("更多选项")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        // 毛玻璃背景延伸到状态栏：内容滑到导航栏底下被模糊，
        // 只透出色块、看不清文字封面（按用户参考视频）。
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(light: .white, dark: .black).opacity(0.45)
            }
            .ignoresSafeArea(edges: .top)
        }
    }

    private func segmentButton(_ title: String, _ p: BanyePage) -> some View {
        Button { page = p } label: {
            Text(title)
                .font(.system(size: 14, weight: page == p ? .semibold : .regular))
                .foregroundStyle(page == p ? Color.primary : Color.secondary)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(Capsule().fill(page == p ? Color(.systemBackground) : Color.clear))
                .shadow(color: page == p ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
        }
    }
}
