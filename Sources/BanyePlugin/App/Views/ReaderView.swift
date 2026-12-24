import SwiftUI
import PhotosUI

/// 阅读器主题
struct ReadTheme: Identifiable, Hashable {
    let id: String
    let name: String
    let background: Color
    let text: Color

    static let all: [ReadTheme] = [
        .init(id: "paper", name: "纸白", background: Color(hex: 0xF8F6F1), text: Color(hex: 0x2B2B2B)),
        .init(id: "elegant", name: "淡雅黄", background: Color(hex: 0xF7EDD8), text: Color(hex: 0x3A3228)),
        .init(id: "warm", name: "牛皮黄", background: Color(hex: 0xEAD9B8), text: Color(hex: 0x3A3228)),
        .init(id: "green", name: "护眼绿", background: Color(hex: 0xCCE8CF), text: Color(hex: 0x2C3A2E)),
        .init(id: "purple", name: "锦葵紫", background: Color(hex: 0xE4D8F0), text: Color(hex: 0x352B45)),
        .init(id: "blue", name: "粉末蓝", background: Color(hex: 0xD6E6F2), text: Color(hex: 0x26313D)),
        .init(id: "gray", name: "灰白", background: Color(hex: 0xE8E8E8), text: Color(hex: 0x303030)),
        .init(id: "night", name: "夜间", background: Color(hex: 0x1A1A1A), text: Color(hex: 0xB0B0B0)),
        .init(id: "black", name: "纯黑", background: Color(hex: 0x000000), text: Color(hex: 0x9A9A9A))
    ]

    static func theme(for id: String) -> ReadTheme {
        all.first { $0.id == id } ?? all[0]
    }
}

/// 阅读正文可选字体（iOS 自带中文字体）。
struct ReaderFont: Identifiable {
    let name: String
    let postScript: String
    var id: String { postScript }

    static let all: [ReaderFont] = [
        .init(name: "宋体", postScript: "Songti SC"),
        .init(name: "苹方", postScript: "PingFang SC"),
        .init(name: "楷体", postScript: "Kaiti SC"),
        .init(name: "黑体", postScript: "Heiti SC")
    ]
}


/// 整页静态页：Equatable，翻页动画每帧只平移图层，不重排三页文本（不用 drawingGroup 位图缓存）。
private struct ReaderPageSheet: View, Equatable {
    let title: String
    let footerRight: String
    let bodyText: String
    let margin: Double
    let contentWidth: Double
    let contentHeight: Double
    let screenWidth: Double
    let screenHeight: Double
    let background: Color
    let textColor: Color
    let fontName: String
    let fontSize: Double
    let lineSpacing: Double
    let immersive: Bool
    let titlePosition: String
    let titleSize: Double
    let showTitle: Bool
    let backgroundRevision: Int
    /// 顶部安全区高度：背景铺满全屏，正文仍从安全区下方开始
    let topInset: Double

    var body: some View {
        VStack(spacing: 2) {
            // 1.5.11：页眉章节名/时间去掉，正文直接顶到顶部
            Text(bodyText)
                .font(Font(PageLayout.font(name: fontName, size: fontSize)))
                .lineSpacing(lineSpacing)
                .foregroundStyle(textColor)
                .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
                .clipped()
            if !immersive {
                HStack {
                    ReaderFooterLeft()
                    Spacer()
                    Text(footerRight)
                }
                .font(.system(size: 10)).monospacedDigit()
                .foregroundStyle(textColor.opacity(0.6)).frame(height: 14)
                // 1.5.7：页脚左右向中间内缩，避免贴边被圆角/遮盖
                .padding(.horizontal, margin + 12)
            }
        }
        .padding(.top, 2 + topInset) // 1.5.17 背景铺满顶部安全区，正文位置不变
        .padding(.bottom, 6) // 1.5.14 页脚只上移一点点
        // 1.6.0：章节名回到整页内（正文上方半行空档），翻页时和正文一起走
        .overlay(alignment: .topLeading) {
            if !immersive && showTitle {
                Text(title)
                    .font(.system(size: titleSize))
                    .foregroundStyle(textColor.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .frame(width: max(1, screenWidth - margin * 2),
                           alignment: titlePosition == "center" ? .center : (titlePosition == "right" ? .trailing : .leading))
                    .padding(.leading, margin)
                    .padding(.top, max(2, topInset - (fontSize + lineSpacing) / 2 - 7))
            }
        }
        .frame(width: screenWidth, height: screenHeight, alignment: .top)
        .background {
            ZStack {
                background
                if let image = ReaderBackgroundStore.shared.image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: screenWidth, height: screenHeight)
            .clipped()
        }
        .clipped()
    }
}

/// 按屏幕逐页阅读，保留章内文字位置并支持跨章翻页。
struct ReaderView: View {
    let book: Book
    let chapters: [BookChapter]
    let onSourceChange: (Book, [BookChapter], Int) -> Void

    @EnvironmentObject private var shelf: BookshelfRepository
    @EnvironmentObject private var sourceRepo: BookSourceRepository
    @EnvironmentObject private var downloader: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var systemColorScheme

    @AppStorage("reader.themeId") private var themeId = "paper"
    /// 深色模式：system 跟随系统 / light 单独浅色 / dark 单独深色（1.6.2）
    @AppStorage("reader.darkMode") private var darkMode = "system"
    @AppStorage("reader.fontSize") private var fontSize: Double = 19
    @AppStorage("reader.lineSpacing") private var lineSpacing: Double = 9
    @AppStorage("reader.pageMargin") private var pageMargin: Double = 20
    @AppStorage("reader.keepScreenOn") private var keepScreenOn = true
    @AppStorage("reader.fontName") private var fontName = "Songti SC"
    /// 阅读页内亮度覆盖，0 = 不变暗，最多压暗到 0.55
    @AppStorage("reader.dim") private var dim: Double = 0
    /// 翻页方式：scroll 滚动 / slide 滑动 / cover 覆盖 / simulation 仿真
    @AppStorage("reader.pageTurnMode") private var pageTurnMode = "slide"
    private var scrollMode: Bool { pageTurnMode == "scroll" }
    /// 广告过滤：开关 + 自定义过滤词（每行一个，命中整行删除或删词）
    @AppStorage("reader.filterEnabled") private var filterEnabled = true
    @AppStorage("reader.filterWords") private var filterWords = ""
    /// 沉浸阅读：隐藏章节标题与底部状态行
    @AppStorage("reader.immersive") private var immersive = false
    // 1.6.0 更多设置（照源阅读）：界面控制/标题/简繁/点击区域/方向/自动滚屏/听书方式
    @AppStorage("reader.keepScreenMode") private var keepScreenMode = "system" // system/always/never
    @AppStorage("reader.homeIndicator") private var homeIndicator = "auto" // auto/show/hide
    @AppStorage("reader.statusBarMode") private var statusBarMode = "always" // menu/always/hidden
    @AppStorage("reader.longPressMenu") private var longPressMenu = true
    @AppStorage("reader.swipeExit") private var swipeExit = true
    @AppStorage("reader.swipeExitSensitivity") private var swipeExitSensitivity: Double = 3
    @AppStorage("reader.titlePosition") private var titlePosition = "left"
    @AppStorage("reader.titleSize") private var titleSize: Double = 12
    @AppStorage("reader.showTitle") private var showTitle = true
    @AppStorage("reader.scriptMode") private var scriptMode = "default" // default/simplified/traditional
    @AppStorage("reader.tapLeft") private var tapLeft = "prev"
    @AppStorage("reader.tapCenter") private var tapCenter = "menu"
    @AppStorage("reader.tapRight") private var tapRight = "next"
    @AppStorage("reader.orientation") private var orientation = "system" // portrait/system/landscape
    @AppStorage("reader.autoScrollGesture") private var autoScrollGesture = true
    @AppStorage("reader.autoScrollSeconds") private var autoScrollSeconds: Double = 5
    @AppStorage("reader.autoScrollAnimation") private var autoScrollAnimation = "cover"
    @AppStorage("reader.ttsMode") private var ttsMode = "chapter" // chapter/page
    @AppStorage("reader.layoutPreset") private var layoutPreset = "custom"
    @State private var autoTurning = false
    @State private var showAutoScrollPopup = false
    /// 横屏自动滚屏倒计时进度 0~1，驱动透明细线从上滑到下（1.6.3）
    @State private var autoScrollProgress: Double = 0
    @State private var showPageTurn = false
    @State private var showCustomFontSize = false
    /// 听书跟随翻页：程序续章/按页续读时抑制 onChange 重启，避免打断
    @State private var ttsFollowSuppressUntil = Date.distantPast
    private var effectiveKeepScreenOn: Bool {
        keepScreenMode == "always" ? true : (keepScreenMode == "never" ? false : keepScreenOn)
    }
    @ObservedObject private var chrome = BanyeChromeState.shared
    @ObservedObject private var tts = BanyeTTS.shared
    @ObservedObject private var backgroundStore = ReaderBackgroundStore.shared
    @State private var backgroundPickerItem: PhotosPickerItem?
    @State private var showBookmarks = false
    @State private var bookmarkList: [Bookmark] = []

    @StateObject private var reader: ReadingSession
    @State private var showControls = false
    @State private var showSettings = false
    @State private var showBookDetail = false
    @State private var showCatalog = false
    @State private var showSourceSwitch = false
    @State private var showTTS = false
    private let progressThrottle = ProgressThrottle()
    @GestureState private var dragTranslation: CGSize = .zero
    @State private var settlingOffset: Double?
    @State private var settlingID = UUID()
    @State private var showCopyActions = false
    @State private var copyText = ""
    /// 滚动模式阅读进度（0~1）
    @State private var scrollProgress: Double = 0
    /// 阅读统计：本次会话开始时间
    @State private var sessionStart = Date()
    /// 阅读统计：本次会话浏览过的章节（去重）
    @State private var visitedChapters = Set<Int>()

    private var currentIndex: Int { reader.chapterIndex }

    /// 结算本次阅读会话：时长 >= 3 秒才记账，防误触抖动
    private func settleSession() {
        let elapsed = Int(Date().timeIntervalSince(sessionStart))
        guard elapsed >= 3 else { return }
        ReadingStatsStore.shared.recordReading(seconds: elapsed, chapters: visitedChapters.count)
        visitedChapters.removeAll()
    }

    private var isDarkEffective: Bool {
        darkMode == "dark" || (darkMode == "system" && systemColorScheme == .dark)
    }
    private var theme: ReadTheme {
        if isDarkEffective {
            return ReadTheme.theme(for: themeId == "black" ? "black" : "night")
        }
        return ReadTheme.theme(for: (themeId == "night" || themeId == "black") ? "paper" : themeId)
    }

    /// 简繁转换（系统 CFStringTransform）：默认不转，简体/繁体即时作用于正文显示
    private func converted(_ text: String) -> String {
        guard scriptMode != "default", !text.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        let transform = scriptMode == "traditional" ? "Hans-Hant" : "Hant-Hans"
        CFStringTransform(mutable, nil, transform as CFString, false)
        return mutable as String
    }

    init(book: Book, chapters: [BookChapter], startIndex: Int, startPosition: Int = 0,
         onSourceChange: @escaping (Book, [BookChapter], Int) -> Void) {
        self.book = book
        self.chapters = chapters
        self.onSourceChange = onSourceChange
        _reader = StateObject(wrappedValue: ReadingSession(
            chapterCount: chapters.count, startIndex: startIndex, startOffset: startPosition
        ))
    }

    /// 窗口真实顶部安全区（刘海/灵动岛高度），不受 ignoresSafeArea 影响
    private static var windowTopInset: Double {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let window = windows.first { $0.isKeyWindow } ?? windows.first
        return Double(window?.safeAreaInsets.top ?? 0)
    }

    var body: some View {
        GeometryReader { geometry in
            let margin = min(44, max(10, pageMargin))
            // 1.5.19：根视图忽略上下安全区后 geometry.safeAreaInsets.top 为 0，
            // 正文会顶进刘海；改从窗口取真实顶部安全区，背景铺顶、正文下移安全区下
            // 1.5.22：正文比 1.5.21 上移一行（安全区下半行，原页眉位置），
            // 多出一行正文；底部页脚位置不动，分页高度同步增加一行
            let clampedFontSize = min(30, max(14, fontSize))
            let clampedLineSpacing = min(20, max(2, lineSpacing))
            let topInset = max(Double(geometry.safeAreaInsets.top), Self.windowTopInset)
                + (clampedFontSize + clampedLineSpacing) * 0.5
            // 1.5.21：整体下移一行半后，分页高度取整行会剩不到一行的余量，
            // 底部没铺满；把余量摊到每行行距里（每行只多约1pt），
            // 正文最后一行刚好落到页脚上方，底部无空档
            let rawHeight = max(1, Double(geometry.size.height) - topInset - 24)
            let lineCount = max(1, Int((rawHeight + clampedLineSpacing) / (clampedFontSize + clampedLineSpacing)))
            let filledLineSpacing = lineCount > 1
                ? max(clampedLineSpacing, (rawHeight - Double(lineCount) * clampedFontSize) / Double(lineCount - 1))
                : clampedLineSpacing
            let layout = PageLayout(
                width: max(1, Double(geometry.size.width) - margin * 2),
                height: rawHeight, // 顶2+正文+间距2+页脚14+底6=满屏，分页同步
                fontSize: clampedFontSize, lineSpacing: filledLineSpacing,
                fontName: fontName
            )
            ZStack {
                ReaderBackgroundView(fallback: theme.background)
                if scrollMode {
                    VStack(spacing: 6) {
                        scrollReader(layout: layout)
                            .frame(width: CGFloat(layout.width), height: CGFloat(max(1, Double(geometry.size.height) - topInset - 34)))
                        if !immersive { pageFooter(rightText: bookPercentText(chapterFraction: scrollProgress), margin: 0) }
                    }
                    .padding(.horizontal, margin).padding(.top, 2 + topInset).padding(.bottom, 10) // 1.5.14 页脚上移一点点
                } else {
                    // 整页翻：页眉/正文/页脚是一整张全屏页一起滑动，无框架感
                    page(layout: layout, screenWidth: Double(geometry.size.width),
                         screenHeight: Double(geometry.size.height), margin: margin, topInset: topInset)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                // 1.6.0：分页模式章节名在整页内随翻页移动；滚动模式保留顶层章节名
                if !immersive && scrollMode && showTitle {
                    Text(chapters[safe: currentIndex]?.title ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.text.opacity(0.55))
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .frame(width: max(1, geometry.size.width - margin * 2),
                               alignment: titlePosition == "center" ? .center : (titlePosition == "right" ? .trailing : .leading))
                        .padding(.leading, margin)
                        .padding(.top, max(2, topInset - (clampedFontSize + clampedLineSpacing) / 2 - 7))
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                        .allowsHitTesting(false)
                }
                // 阅读页调光：纯黑覆盖层压暗，不影响点击（allowsHitTesting false）
                if dim > 0 {
                    Color.black.opacity(min(0.55, max(0, dim)))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                if showCopyActions { selectTextOverlay(margin: margin) }
                controlOverlay
                // 1.6.3 横屏自动滚屏：一条细细的透明线从上滑到下，滑到底翻页；
                // 竖屏/滚动模式不显示，不影响阅读观感
                if autoTurning && geometry.size.width > geometry.size.height {
                    Rectangle()
                        .fill(theme.text.opacity(0.28))
                        .frame(width: geometry.size.width, height: 2)
                        .position(x: geometry.size.width / 2,
                                  y: CGFloat(autoScrollProgress) * geometry.size.height)
                        .allowsHitTesting(false)
                }
                if showAutoScrollPopup { autoScrollPopup }
            }
            .background {
                TwoFingerDoubleTap(enabled: autoScrollGesture && !scrollMode) {
                    autoTurning.toggle()
                    if autoTurning { pageTurnMode = autoScrollAnimation } // 滚动模式也切分页自动翻，否则计时到了没页可翻
                    reader.message = autoTurning ? "自动滚屏已开启" : "自动滚屏已关闭"
                }
            }
            .background {
                ReaderEdgeExit(enabled: swipeExit && !showControls && !showSettings && !showCatalog && !showBookmarks && !showSourceSwitch && !showCopyActions, sensitivity: swipeExitSensitivity) {
                    shelf.flush()
                    dismiss()
                }
            }
            .coordinateSpace(name: "readerScreen")
            // 主题切换不做颜色动画：根背景与整页背景同帧切换，两侧不闪边
            .task(id: layout) {
                resetDrag()
                startSession()
                reader.configure(layout)
            }
        }
        // 全屏：背景铺满顶部安全区（不再有白色条），页脚紧贴屏幕底部
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .statusBarHidden(statusBarMode == "hidden" || (statusBarMode == "menu" && !showControls))
        .persistentSystemOverlays(homeIndicator == "hide" ? .hidden : .automatic)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = effectiveKeepScreenOn
            sessionStart = Date()
            visitedChapters.insert(currentIndex)
        }
        .onDisappear {
            resetDrag()
            UIApplication.shared.isIdleTimerDisabled = false
            progressThrottle.flush(shelf: shelf, bookUrl: book.bookUrl, chapters: chapters)
            reader.stop()
            shelf.flush()
            settleSession()
        }
        .onAppear { chrome.setReading(true) }
        .onDisappear { chrome.setReading(false); tts.stop() }
            .onChange(of: scenePhase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .active && effectiveKeepScreenOn
            if phase != .active {
                resetDrag()
                shelf.flush()
                settleSession()
                sessionStart = Date()
            }
        }
        .onChange(of: reader.pagination.map(ObjectIdentifier.init)) { _, _ in resetDrag() }
        .sheet(isPresented: $showSettings) { settingsSheet.presentationDetents([.height(showCustomFontSize ? 385 : 300), .large]).presentationDragIndicator(.visible) }
        .fullScreenCover(isPresented: $showBookDetail) {
            BookDetailView(book: book)
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
        }
        .sheet(isPresented: $showTTS) { ttsSheet.presentationDetents([.height(540), .large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $showPageTurn) { pageTurnSheet.presentationDetents([.medium, .large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $showCatalog) { catalogSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $showBookmarks) { bookmarksSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $showSourceSwitch) {
            SourceSwitchView(book: book, chapterTitle: chapters[safe: currentIndex]?.title ?? "",
                             chapterIndex: currentIndex) { target, catalog, index, content in
                reader.stop()
                if let updated = shelf.replaceSource(bookUrl: book.bookUrl, with: target,
                                                     chapters: catalog, chapterIndex: index, content: content) {
                    onSourceChange(updated, catalog, index)
                } else {
                    reader.retry()
                    reader.message = "换源未完成，请重新进入阅读后再试"
                }
            }
        }
        .onChange(of: downloader.notice) { _, notice in
            guard let notice, notice.bookUrl == book.bookUrl else { return }
            reader.message = notice.message
        }
        .onChange(of: tts.errorMessage) { _, message in
            if let message { reader.message = message; tts.errorMessage = nil }
        }
        // 1.6.0 听书跟随：手动翻页后自动从新页继续听
        .onChange(of: reader.pageIndex) { _, _ in followTTSIfNeeded() }
        .onChange(of: currentIndex) { _, _ in followTTSIfNeeded() }
        .task(id: autoTurning) {
            // 1.6.5 重写：旧计时被 scenePhase/滚动模式/菜单状态卡住会永远不动
            // （Gnoix 宿主里 scenePhase 不一定是 .active）。现在只在弹窗/面板打开时暂停，
            // 到时翻页，动画没完成还有兜底直翻，绝不等着不动。
            guard autoTurning else { autoScrollProgress = 0; return }
            var elapsed: Double = 0
            while !Task.isCancelled && autoTurning {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard autoTurning else { break }
                let paused = showSettings || showCatalog || showTTS || showPageTurn
                    || showSourceSwitch || showBookmarks || showCopyActions || showAutoScrollPopup
                guard !paused else { continue }
                elapsed += 0.1
                let total = max(2, autoScrollSeconds)
                autoScrollProgress = min(1, elapsed / total)
                if elapsed >= total {
                    elapsed = 0
                    autoScrollProgress = 0
                    if scrollMode { pageTurnMode = autoScrollAnimation }
                    let chapterBefore = currentIndex
                    let pageBefore = reader.pageIndex
                    if settlingOffset != nil { resetDrag() }
                    animatedTurn(1, screenWidth: UIScreen.main.bounds.width)
                    // 兜底：翻页动画被宿主打断没完成时，直接翻过去
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    if autoTurning, currentIndex == chapterBefore,
                       reader.pageIndex == pageBefore, !reader.isLoading {
                        resetDrag()
                        turn(1)
                    }
                }
            }
            autoScrollProgress = 0
        }
        .preferredColorScheme(darkMode == "dark" ? .dark : (darkMode == "light" ? .light : nil))
        .toast($reader.message)
    }

    // MARK: - 上下滚动阅读模式

    /// 滚动位置与内容高度的流式上报（minY 相对滚动容器、总内容高）。
    private struct ScrollMetrics: Equatable {
        var minY: CGFloat = 0
        var contentHeight: CGFloat = 0
    }

    private struct ScrollMetricsKey: PreferenceKey {
        static var defaultValue = ScrollMetrics()
        static func reduce(value: inout ScrollMetrics, nextValue: () -> ScrollMetrics) {
            value = nextValue()
        }
    }

    private func scrollReader(layout: PageLayout) -> some View {
        let text = reader.pagination?.text ?? ""
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if text.isEmpty && reader.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    ForEach(Array(Self.splitByImages(text, anchors: reader.currentImageAnchors()).enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .text(let str):
                            Text(converted(str))
                                .font(Font(PageLayout.font(name: fontName, size: fontSize)))
                                .lineSpacing(lineSpacing)
                                .foregroundStyle(theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded { toggleControls() })
                                .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 8)
                                    .onEnded { _ in
                                        guard longPressMenu else { return }
                                        copyText = str
                                        showCopyActions = true
                                    })
                        case .image:
                            EmptyView()
                        }
                    }
                }
                if currentIndex < chapters.count - 1 {
                    Button {
                        scrollProgress = 0
                        reader.goToChapter(currentIndex + 1)
                    } label: {
                        Label("下一章", systemImage: "chevron.down.circle")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(theme.background.opacity(0.7), in: RoundedRectangle(cornerRadius: DS.Radius.md))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.accent)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 2).padding(.bottom, 12)
            .background(GeometryReader { geo in
                Color.clear.preference(
                    key: ScrollMetricsKey.self,
                    value: ScrollMetrics(minY: geo.frame(in: .named("readerScroll")).minY,
                                         contentHeight: geo.size.height)
                )
            })
        }
        .coordinateSpace(name: "readerScroll")
        .scrollDisabled(showControls)
        .onPreferenceChange(ScrollMetricsKey.self) { metrics in
            let viewport = layout.height
            let content = max(metrics.contentHeight, viewport + 1)
            let maxScroll = content - viewport
            let raw = maxScroll > 0 ? -metrics.minY / maxScroll : 0
            let clamped = min(1, max(0, raw))
            guard abs(clamped - scrollProgress) > 0.005 else { return }
            scrollProgress = clamped
            let len = (text as NSString).length
            reader.markProgress(offset: len > 0 ? Int(clamped * Double(len - 1)) : 0)
        }
        .onChange(of: currentIndex) { _, _ in
            visitedChapters.insert(currentIndex)
            scrollProgress = 0
        }
    }

    private func page(layout: PageLayout, screenWidth: Double, screenHeight: Double, margin: Double, topInset: Double) -> some View {
        ZStack {
            if reader.isLoading {
                ProgressView("正在加载正文…").tint(theme.text)
            } else if let error = reader.errorMessage {
                VStack(spacing: 16) {
                    Text(error).font(.footnote).multilineTextAlignment(.center)
                    Button("重新加载") { reader.retry() }.buttonStyle(.bordered)
                    Button("换源") { showSourceSwitch = true }.buttonStyle(.bordered)
                }
            } else if let pages = reader.pagination {
                renderedPage(pages, layout: layout, screenWidth: screenWidth, screenHeight: screenHeight, margin: margin, topInset: topInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.text)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { location in
            guard settlingOffset == nil, !showCopyActions else { return }
            if showControls { withAnimation(DS.Motion.quick) { showControls = false } }
            else {
                let action = location.x < screenWidth / 3 ? tapLeft
                    : (location.x > screenWidth * 2 / 3 ? tapRight : tapCenter)
                switch action {
                case "prev": animatedTurn(-1, screenWidth: screenWidth)
                case "next": animatedTurn(1, screenWidth: screenWidth)
                case "menu": withAnimation(DS.Motion.quick) { showControls = true }
                default: break
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("readerScreen"))
            .updating($dragTranslation) { value, translation, transaction in
                guard !PageTurnGesture.isExitEdge(startX: value.startLocation.x),
                      settlingOffset == nil, !showCopyActions, !showControls,
                      !reader.isLoading, reader.pagination != nil else { return }
                transaction.animation = nil
                translation = value.translation
            }
            .onEnded { value in
                guard !PageTurnGesture.isExitEdge(startX: value.startLocation.x) else { return }
                finishDrag(value.translation, layout: layout, screenWidth: screenWidth)
            })
        // 同时识别，不让点击和拖动等待系统 contextMenu 的长按判定。
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 8)
            .onEnded { _ in
                guard longPressMenu, settlingOffset == nil, !showControls,
                      let pages = reader.pagination else { return }
                copyText = pages.text(at: reader.pageIndex)
                showCopyActions = true
            })
    }

    @ViewBuilder
    private func pageContent(_ pages: TextPagination, page: Int) -> some View {
        if pages.text.isEmpty {
            Text("本章暂无正文（源站返回占位图），请换源").foregroundStyle(theme.text.opacity(0.6))
        } else {
            // 1.5.4：纯 SwiftUI 文本渲染，不用 CoreText 画布/位图缓存，正文绝不画图片
            Text(pages.text(at: page))
                .font(Font(PageLayout.font(name: fontName, size: fontSize)))
                .lineSpacing(lineSpacing)
                .foregroundStyle(theme.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
    }

    /// 全书进度百分比：(当前章 + 章内进度) / 总章数，两位小数，如 1.23%
    private func bookPercentText(chapterFraction: Double) -> String {
        guard !chapters.isEmpty else { return "0.00%" }
        let fraction = min(1, max(0, chapterFraction))
        let percent = min(1, max(0, (Double(currentIndex) + fraction) / Double(chapters.count)))
        return String(format: "%.2f%%", percent * 100)
    }

    private func pageFooter(rightText: String, margin: Double) -> some View {
        HStack {
            ReaderFooterLeft()
            Spacer()
            Text(rightText)
        }
        .font(.system(size: 10)).monospacedDigit()
        .foregroundStyle(theme.text.opacity(0.6)).frame(height: 16)
        .padding(.horizontal, margin + 12)
    }

    /// 一整张全屏页：背景铺满整屏，页眉页脚随页一起翻动。
    private func fullPageSheet<Content: View>(pageText: String, margin: Double,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 6) {
            content()
            if !immersive { pageFooter(rightText: pageText, margin: margin) }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    /// 页脚右侧：章内页码 + 全书百分比，如「3/7  1.23%」
    private func footerRightText(pages: TextPagination, relative: Int) -> String {
        let total = max(1, pages.ranges.count)
        let page = min(max(reader.pageIndex + relative + 1, 1), total)
        let fraction = Double(page - 1) / Double(total)
        return "\(page)/\(total)  \(bookPercentText(chapterFraction: fraction))"
    }


    /// 相邻页正文：章内取本章页；跨章取预载的相邻章首/末页，
    /// 未预载好则空白（绝不显示「上一章/下一章」占位页）。
    private func adjacentBodyText(pages: TextPagination, pageNumber: Int, relative: Int) -> String {
        if pages.ranges.indices.contains(pageNumber + relative) {
            return pages.text.isEmpty ? "本章暂无正文（源站返回占位图），请换源" : converted(pages.text(at: pageNumber + relative))
        }
        guard relative != 0, let adj = reader.adjacentPagination(relative), !adj.ranges.isEmpty else { return "" }
        return converted(adj.text(at: relative > 0 ? 0 : adj.ranges.count - 1))
    }

    /// 相邻页章节名：同章页用本章名，只有跨章页才用相邻章名，
    /// 否则同章翻页时前后页顶着别的章节名一起滑进来，闪烁重影（1.6.2 修）
    private func adjacentTitle(pages: TextPagination, pageNumber: Int, relative: Int) -> String {
        if pages.ranges.indices.contains(pageNumber + relative) {
            return chapters[safe: currentIndex]?.title ?? "正文"
        }
        return chapters[safe: currentIndex + relative]?.title ?? ""
    }

    private func adjacentFooterText(pages: TextPagination, pageNumber: Int, relative: Int) -> String {
        if pages.ranges.indices.contains(pageNumber + relative) {
            return footerRightText(pages: pages, relative: relative)
        }
        guard relative != 0, let adj = reader.adjacentPagination(relative), !adj.ranges.isEmpty else { return "" }
        let total = adj.ranges.count
        let page = relative > 0 ? 1 : total
        let chapter = currentIndex + relative
        let fraction = Double(page - 1) / Double(total)
        let percent = chapters.isEmpty ? 0 : min(1, max(0, (Double(chapter) + fraction) / Double(chapters.count))) * 100
        return "\(page)/\(total)  \(String(format: "%.2f%%", percent))"
    }

    private func renderedPage(_ pages: TextPagination, layout: PageLayout, screenWidth: Double, screenHeight: Double, margin: Double, topInset: Double) -> some View {
        let pageNumber = reader.pageIndex
        let label = pages.text.isEmpty ? "本章暂无正文" : pages.text(at: pageNumber)
        let offset = reduceMotion ? 0 : settlingOffset ?? PageTurnGesture.offset(
            horizontal: dragTranslation.width, vertical: dragTranslation.height, width: screenWidth)
        let visual = ZStack {
            ForEach(-1...1, id: \.self) { relative in
                ReaderPageSheet(
                    title: adjacentTitle(pages: pages, pageNumber: pageNumber, relative: relative),
                    footerRight: adjacentFooterText(pages: pages, pageNumber: pageNumber, relative: relative),
                    bodyText: adjacentBodyText(pages: pages, pageNumber: pageNumber, relative: relative),
                    margin: margin, contentWidth: layout.width, contentHeight: layout.height,
                    screenWidth: screenWidth, screenHeight: screenHeight,
                    background: theme.background, textColor: theme.text,
                    fontName: fontName, fontSize: layout.fontSize, lineSpacing: layout.lineSpacing,
                    immersive: immersive, titlePosition: titlePosition, titleSize: titleSize,
                    showTitle: showTitle, backgroundRevision: backgroundStore.revision, topInset: topInset)
                .equatable()
                .overlay(alignment: .leading) {
                    if shadowOpacity(relative: relative, offset: offset) != .clear {
                        Rectangle().fill(Color.black.opacity(0.12)).frame(width: 1)
                    }
                }
                .opacity(pageOpacity(relative: relative, offset: offset, width: screenWidth))
                .zIndex(pageZIndex(relative: relative, offset: offset))
                .offset(x: pageOffset(relative: relative, offset: offset, width: screenWidth))
                .accessibilityHidden(relative != 0)
            }
        }
        let accessible = visual
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text("第 \(pageNumber + 1) 页，共 \(pages.ranges.count) 页"))
            .accessibilityAction(named: Text("上一页")) { turn(-1) }
            .accessibilityAction(named: Text("下一页")) { turn(1) }
            .accessibilityAction(named: Text("阅读菜单")) { showControls.toggle() }
        return accessible
            .accessibilityScrollAction { (edge: Edge) in
                if edge == Edge.trailing { turn(1) }
                if edge == Edge.leading { turn(-1) }
            }
            .accessibilityAction(named: Text("复制本页正文")) {
                UIPasteboard.general.string = pages.text(at: pageNumber)
            }
    }

    /// 各翻页方式的页位移：滑动=三页联动；覆盖/仿真=当前页不动，
    /// 下一页从右盖入、上一页从左盖入（仿真带更深阴影模拟纸页）。
    private func pageOpacity(relative: Int, offset: Double, width: Double) -> Double {
        guard pageTurnMode == "fade" else { return 1 }
        let progress = min(1, abs(offset) / max(1, width))
        if relative == 0 { return 1 - progress }
        let incoming = offset < 0 ? 1 : -1
        return relative == incoming ? progress : 0
    }

    private func pageOffset(relative: Int, offset: Double, width: Double) -> Double {
        if pageTurnMode == "fade" { return 0 }
        switch pageTurnMode {
        case "cover", "simulation":
            if offset < 0 { // 向左拖：下一页盖入
                return relative == 1 ? width + offset : (relative == 0 ? 0 : -width)
            } else if offset > 0 { // 向右拖：上一页盖入
                return relative == -1 ? -width + offset : (relative == 0 ? 0 : width)
            }
            return Double(relative) * width
        default: // slide
            return Double(relative) * width + offset
        }
    }

    /// 覆盖/仿真时盖入页在最上层，旧页被完全遮住不透出重影
    private func pageZIndex(relative: Int, offset: Double) -> Double {
        if pageTurnMode == "fade" {
            if offset < 0 { return relative == 1 ? 2 : (relative == 0 ? 1 : 0) }
            if offset > 0 { return relative == -1 ? 2 : (relative == 0 ? 1 : 0) }
            return relative == 0 ? 1 : 0
        }
        if pageTurnMode == "slide" {
            // 滑入页压在当前页上，避免当前页盖住滑入页的章节名造成重影
            if offset < 0 { return relative == 1 ? 2 : (relative == 0 ? 1 : 0) }
            if offset > 0 { return relative == -1 ? 2 : (relative == 0 ? 1 : 0) }
            return relative == 0 ? 1 : 0
        }
        guard pageTurnMode == "cover" || pageTurnMode == "simulation" else { return 0 }
        if offset < 0 { return relative == 1 ? 2 : (relative == 0 ? 1 : 0) }
        if offset > 0 { return relative == -1 ? 2 : (relative == 0 ? 1 : 0) }
        return relative == 0 ? 1 : 0
    }

    private func shadowOpacity(relative: Int, offset: Double) -> Color {
        guard pageTurnMode == "cover" || pageTurnMode == "simulation", offset != 0 else { return .clear }
        let moving = (offset < 0 && relative == 1) || (offset > 0 && relative == -1)
        return moving ? Color.black.opacity(pageTurnMode == "simulation" ? 0.28 : 0.16) : .clear
    }

    // MARK: - 整本下载（阅读页入口）

    private var downloadingThis: Bool {
        downloader.isDownloading(bookUrl: book.bookUrl)
    }

    /// 缓存：从当前章起后 count 章，nil = 全部剩余
    private func startCache(count: Int?) {
        guard downloader.isDownloading == false else {
            reader.message = "已有下载任务在进行，请稍后再试"
            return
        }
        guard let source = sourceRepo.source(for: book.origin) else {
            reader.message = "找不到对应书源，无法缓存"
            return
        }
        guard !chapters.isEmpty else { return }
        let end = count.map { min(chapters.count, currentIndex + $0) } ?? chapters.count
        let range = Array(currentIndex..<max(currentIndex, end))
        guard !range.isEmpty else { return }
        downloader.start(book: book, chapters: chapters, source: source, shelf: shelf, range: range)
        if downloadingThis { reader.message = "开始缓存 \(downloader.progress.total) 章" }
    }

    private func turn(_ direction: Int) {
        resetDrag()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { reader.turn(direction) }
    }

    /// 点击翻页：整页平滑滑过去（旧版瞬时跳页，看着眼花）
    private func animatedTurn(_ direction: Int, screenWidth: Double) {
        guard settlingOffset == nil, !reader.isLoading, let pages = reader.pagination else { return }
        if reduceMotion { turn(direction); return }
        if !pages.ranges.indices.contains(reader.pageIndex + direction),
           !chapters.indices.contains(currentIndex + direction) {
            reader.turn(direction) // 全书边界提示
            return
        }
        let id = UUID()
        settlingID = id
        settlingOffset = 0
        let chapter = currentIndex
        let page = reader.pageIndex
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.32), completionCriteria: .removed) {
            settlingOffset = -Double(direction) * screenWidth
        } completion: {
            guard settlingID == id else { return }
            if reader.pagination === pages, currentIndex == chapter, reader.pageIndex == page {
                turn(direction)
            } else {
                resetDrag()
            }
        }
    }

    private func resetDrag() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            settlingID = UUID()
            settlingOffset = nil
        }
    }

    private func finishDrag(_ translation: CGSize, layout: PageLayout, screenWidth: Double) {
        guard settlingOffset == nil, !showCopyActions, !showControls,
              !reader.isLoading, let pages = reader.pagination else { return }
        var direction = PageTurnGesture.direction(horizontal: translation.width, vertical: translation.height)
        if reduceMotion {
            if direction != 0 { turn(direction) }
            return
        }
        // 全书边界只回弹；章内展示已分页的相邻页，跨章仍交给 ReadingSession 加载。
        if direction != 0, !pages.ranges.indices.contains(reader.pageIndex + direction),
           !chapters.indices.contains(currentIndex + direction) {
            reader.turn(direction)
            direction = 0
        }
        let offset = PageTurnGesture.offset(horizontal: translation.width, vertical: translation.height, width: screenWidth)
        guard offset != 0 else { return }
        let id = UUID()
        settlingID = id
        settlingOffset = offset
        let chapter = currentIndex
        let page = reader.pageIndex
        // 手指离开后仅补完剩余位移；点击翻页不经过此动画。
        withAnimation(.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.26), completionCriteria: .removed) {
            settlingOffset = direction == 0 ? 0 : -Double(direction) * screenWidth
        } completion: {
            guard settlingID == id else { return }
            if reader.pagination === pages, currentIndex == chapter, reader.pageIndex == page, direction != 0 {
                turn(direction)
            } else {
                resetDrag()
            }
        }
    }

    // MARK: - 控制层

    private func toggleControls() {
        guard settlingOffset == nil, !showCopyActions,
              !showSettings, !showCatalog, !showBookmarks, !showSourceSwitch else { return }
        withAnimation(reduceMotion ? nil : DS.Motion.quick) { showControls.toggle() }
    }

    private var controlOverlay: some View {
        VStack(spacing: 0) {
            if showControls {
                topBar
                    .transition(.move(edge: .top).combined(with: .opacity))
                // 接住中间区域的触摸，不穿透到滚动正文或翻页手势。
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { toggleControls() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// 顶栏（白色背景）：左返回+书名，右换源胶囊 + ···（详情/书签/复制/缓存）
    private var topBar: some View {
        HStack(spacing: DS.Spacing.lg) {
            Button { shelf.flush(); dismiss() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 17, weight: .medium))
                    Text(book.name).font(.headline).lineLimit(1)
                }
            }.accessibilityLabel("退出阅读")
            // 1.6.3 顶栏书名旁改为自动滚屏按钮（夜间模式移到底栏）；
            // 点开弹一个非常小的小窗调速度，点开始小窗缩放回去
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    showAutoScrollPopup.toggle()
                }
            } label: {
                Image(systemName: autoTurning ? "pause.circle.fill" : "text.line.first.and.arrowtriangle.forward")
                    .font(.system(size: 19))
                    .foregroundStyle(autoTurning ? DS.accent : Color.black.opacity(0.75))
            }.accessibilityLabel("自动滚屏")
            Spacer()
            Button { showSourceSwitch = true } label: {
                Text("换源").font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.black.opacity(0.06), in: Capsule())
            }.accessibilityLabel("换源")
            Menu {
                Button { showBookDetail = true } label: { Label("书籍详情", systemImage: "info.circle") }
                Button { showBookmarks = true } label: { Label("书签列表", systemImage: "bookmark") }
                Button {
                    UIPasteboard.general.string = reader.pagination?.text(at: reader.pageIndex) ?? ""
                    reader.message = "已复制本页正文"
                } label: { Label("复制本页正文", systemImage: "doc.on.doc") }
                Divider()
                if downloadingThis {
                    Button(role: .destructive) { downloader.cancel() } label: {
                        Label("停止缓存（\(downloader.progress.handled)/\(downloader.progress.total)）",
                              systemImage: "stop.circle")
                    }
                } else {
                    Menu {
                        Button("缓存后 50 章") { startCache(count: 50) }
                        Button("缓存后 100 章") { startCache(count: 100) }
                        Button("缓存全部") { startCache(count: nil) }
                    } label: { Label("缓存", systemImage: "arrow.down.to.line") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 19, weight: .medium))
            }.accessibilityLabel("更多")
        }
        .foregroundStyle(.black)
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
        .padding(.top, 44) // 1.5.17 全屏后顶栏避开刘海，白底仍铺到顶（不用 safeAreaPadding，根视图已忽略顶部安全区时其值为 0）
        .background(Color.white)
    }

    /// 底栏（白色背景）：上一章/进度条/下一章 + 目录/听书/翻页/设置（缓存仍在顶栏···里原样）
    private var bottomBar: some View {
        VStack(spacing: DS.Spacing.md) {
            HStack(spacing: DS.Spacing.md) {
                Button { goTo(currentIndex - 1) } label: { Text("上一章") }
                    .disabled(currentIndex <= 0)
                Slider(
                    value: Binding(
                        get: { Double(currentIndex) },
                        set: { goTo(Int($0.rounded())) }
                    ),
                    in: 0...Double(max(0, chapters.count - 1)),
                    step: 1
                )
                .tint(.gray)
                Button { goTo(currentIndex + 1) } label: { Text("下一章") }
                    .disabled(currentIndex >= chapters.count - 1)
            }
            .font(.subheadline)
            if downloadingThis {
                VStack(spacing: 4) {
                    HStack {
                        Text("缓存中 \(downloader.progress.handled)/\(downloader.progress.total) 章")
                            .font(.caption2).monospacedDigit()
                        Spacer()
                        Button("停止") { downloader.cancel() }.font(.caption2)
                    }
                    ProgressView(value: downloader.progress.fraction).tint(DS.accent)
                }
            }
            HStack(spacing: 0) {
                bottomBarButton("目录", "list.bullet") { showCatalog = true }
                bottomBarButton("听书", tts.isSpeaking && !tts.isPaused ? "headphones.circle.fill" : "headphones") {
                    showTTS = true
                }
                bottomBarButton("翻页", "rectangle.on.rectangle") { showPageTurn = true }
                // 1.6.3 底栏五个：目录/听书/翻页/夜间/设置
                bottomBarButton(isDarkEffective ? "日间" : "夜间",
                                isDarkEffective ? "sun.max.fill" : "moon.fill") {
                    var tx = Transaction(); tx.animation = nil
                    withTransaction(tx) { darkMode = isDarkEffective ? "light" : "dark" }
                }
                bottomBarButton("设置", "textformat.size") { showSettings = true }
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.top, DS.Spacing.md)
        .padding(.bottom, 28)
        .background(Color.white)
    }

    private func bottomBarButton(_ title: String, _ icon: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.black)
        .accessibilityLabel(title)
    }

    // MARK: - 听书面板

    @State private var newTTSName = ""
    @State private var newTTSTemplate = ""
    @State private var baiduAPIKeyInput = ""
    @State private var baiduSecretKeyInput = ""

    private var ttsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: DS.Spacing.lg) {
                        Button {
                            if tts.isSpeaking {
                                tts.togglePause()
                            } else {
                                startTTSFromCurrentPage()
                            }
                        } label: {
                            Label(tts.isSpeaking ? (tts.isPaused ? "继续" : "暂停") : "开始听书",
                                  systemImage: tts.isSpeaking && !tts.isPaused ? "pause.fill" : "play.fill")
                        }
                        if tts.isSpeaking {
                            Button(role: .destructive) { tts.stop() } label: {
                                Label("停止", systemImage: "stop.fill")
                            }
                        }
                    }
                }
                Section("听书源") {
                    ForEach(tts.allSources) { source in
                        Button {
                            tts.selectedSourceId = source.id
                        } label: {
                            HStack {
                                Text(source.name).foregroundStyle(.primary)
                                Spacer()
                                if tts.selectedSourceId == source.id {
                                    Image(systemName: "checkmark").foregroundStyle(DS.accent)
                                }
                            }
                        }
                        .swipeActions {
                            if !source.builtin {
                                Button(role: .destructive) { tts.deleteCustomSource(source) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                if tts.selectedSourceId == TTSSource.baiduCustom.id {
                    Section {
                        SecureField(tts.hasBaiduKey ? "百度 API Key（已保存，留空不改）" : "百度 API Key",
                                    text: $baiduAPIKeyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(tts.hasBaiduKey ? "百度 Secret Key（已保存，留空不改）" : "百度 Secret Key",
                                    text: $baiduSecretKeyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        HStack(spacing: DS.Spacing.lg) {
                            Button {
                                tts.testBaiduVoice(apiKey: baiduAPIKeyInput,
                                                   secretKey: baiduSecretKeyInput)
                                baiduAPIKeyInput = ""
                                baiduSecretKeyInput = ""
                            } label: {
                                Label(tts.isTestingBaiduKey ? "测试中…" : "保存并测试发音",
                                      systemImage: "play.circle")
                            }
                            .disabled(tts.isTestingBaiduKey)
                            if tts.hasBaiduKey {
                                Button(role: .destructive) { tts.clearBaiduKey() } label: {
                                    Label("清除Key", systemImage: "trash")
                                }
                            }
                        }
                        if let status = tts.baiduKeyStatus {
                            Text(status).font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("自定义 Key")
                    } footer: {
                        Text("在百度智能云语音应用里复制 API Key 和 Secret Key 填进来，保存后用你自己的额度合成。Key 只存在本机，不会进入备份。选好下面的发音人再点测试，就能试听。")
                    }
                }
                if tts.selectedSourceId == TTSSource.baidu.id
                    || tts.selectedSourceId == TTSSource.baiduCustom.id {
                    Section("发音人") {
                        Picker("发音人", selection: $tts.voicePer) {
                            ForEach(TTSVoice.baiduVoices) { voice in
                                Text(voice.name).tag(voice.per)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                Section("语速") {
                    Picker("语速", selection: $tts.speed) {
                        ForEach(BanyeTTS.speedOptions, id: \.self) { option in
                            Text("\(option, specifier: "%.2g")x").tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    TextField("名称（如：我的听书源）", text: $newTTSName)
                    TextField("链接模板，含 {{speakText}}", text: $newTTSTemplate, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.caption.monospaced())
                    Button("添加听书源") {
                        tts.addCustomSource(name: newTTSName, template: newTTSTemplate)
                        newTTSName = ""
                        newTTSTemplate = ""
                    }
                    .disabled(newTTSTemplate.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("添加自己的听书源")
                } footer: {
                    Text("粘贴链接模板：{{speakText}} 为正文，{{speakSpeed}} 为语速档位，{{per}} 为百度发音人编号。例如百度：https://tts.baidu.com/text2audio?per={{per}}&spd={{speakSpeed}}&tex={{speakText}}")
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.height(540), .large])
    }

    /// 从当前阅读页开始听：取当前页起始偏移到本章末尾，
    /// 听完自动续下一章（滚动模式按滚动进度估算起始偏移）。
    /// 手动翻页时听书跟随到新页（续章/按页续读的程序翻页被抑制窗挡住）
    private func followTTSIfNeeded() {
        guard tts.isSpeaking, !tts.isPaused, Date() > ttsFollowSuppressUntil,
              !reader.isLoading, reader.pagination != nil else { return }
        ttsFollowSuppressUntil = Date().addingTimeInterval(1.2)
        startTTSFromCurrentPage()
    }

    private func startTTSWhenReady(attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if reader.isLoading, attempts > 0 {
                startTTSWhenReady(attempts: attempts - 1)
            } else {
                startTTSFromCurrentPage()
            }
        }
    }

    private func startTTSFromCurrentPage() {
        guard let pages = reader.pagination, !pages.text.isEmpty else { return }
        let ns = pages.text as NSString
        let start: Int
        if scrollMode {
            start = min(ns.length - 1, max(0, Int(scrollProgress * Double(ns.length))))
        } else {
            start = pages.ranges[safe: reader.pageIndex]?.location ?? 0
        }
        if ttsMode == "page", !scrollMode, let range = pages.ranges[safe: reader.pageIndex] {
            // 按页听书：只读本页，读完自动翻下一页继续
            tts.onFinished = {
                ttsFollowSuppressUntil = Date().addingTimeInterval(1.2)
                turn(1)
                startTTSWhenReady(attempts: 25)
            }
            tts.speak(title: "", text: ns.substring(with: range))
            return
        }
        let text = ns.substring(from: start)
        tts.onFinished = { continueTTSNextChapter() }
        tts.speak(title: "", text: text)
    }

    private func continueTTSNextChapter() {
        guard currentIndex < chapters.count - 1 else { return }
        ttsFollowSuppressUntil = Date().addingTimeInterval(3)
        reader.goToChapter(currentIndex + 1)
        Task {
            for _ in 0..<50 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let pages = reader.pagination, !pages.text.isEmpty, !reader.isLoading {
                    tts.onFinished = { continueTTSNextChapter() }
                    tts.speak(title: chapters[safe: currentIndex]?.title ?? book.name,
                              text: pages.text)
                    return
                }
            }
        }
    }

    // MARK: - 设置面板（半窗快捷 + 更多设置详细，照源阅读）

    private var settingsSheet: some View {
        NavigationStack {
            VStack(spacing: 10) {
                // 排版预设：自定义/紧凑型/中号型
                HStack(spacing: 10) {
                    presetButton("自定义", "custom")
                    presetButton("紧凑型", "compact")
                    presetButton("中号型", "medium")
                }
                if showCustomFontSize {
                    // 点「自定义」向下弹出字号，改动正文即时生效（1.6.2）
                    HStack(spacing: 12) {
                        Text("字号").font(.subheadline)
                        Button { fontSize = max(14, fontSize - 1) } label: {
                            Image(systemName: "minus.circle").font(.title3)
                        }.buttonStyle(.plain)
                        Slider(value: $fontSize, in: 14...30, step: 1).tint(DS.accent)
                        Button { fontSize = min(30, fontSize + 1) } label: {
                            Image(systemName: "plus.circle").font(.title3)
                        }.buttonStyle(.plain)
                        Text("\(Int(fontSize))").monospacedDigit().frame(minWidth: 26)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                // 背景色
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ReadTheme.all.filter { $0.id != "night" && $0.id != "black" }) { item in
                            Button { themeId = item.id; darkMode = "light"; backgroundStore.clear() } label: {
                                Text(item.name)
                                    .font(.caption)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(item.background, in: Capsule())
                                    .foregroundStyle(item.text)
                                    .overlay(Capsule().strokeBorder(
                                        themeId == item.id ? DS.accent : Color.black.opacity(0.12),
                                        lineWidth: themeId == item.id ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                        // 1.6.3 背景滑动到最后加自定义背景，点选自己照片
                        PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                            HStack(spacing: 4) {
                                Image(systemName: "photo").font(.caption2)
                                Text(backgroundStore.hasImage ? "自定义背景 ✓" : "自定义背景")
                            }
                            .font(.caption)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color.black.opacity(0.05), in: Capsule())
                            .foregroundStyle(.primary)
                            .overlay(Capsule().strokeBorder(
                                backgroundStore.hasImage ? DS.accent : Color.black.opacity(0.25),
                                style: StrokeStyle(lineWidth: backgroundStore.hasImage ? 2 : 1,
                                                   dash: backgroundStore.hasImage ? [] : [4, 3])))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
                // 简繁
                Picker("简繁", selection: $scriptMode) {
                    Text("简体").tag("simplified")
                    Text("默认").tag("default")
                    Text("繁体").tag("traditional")
                }
                .pickerStyle(.segmented)
                HStack(spacing: 10) {
                    Button {
                        themeId = themeId == "green" ? "paper" : "green"; darkMode = "light"
                    } label: {
                        Text("护眼模式").frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(themeId == "green" ? DS.accent.opacity(0.18) : Color.black.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    NavigationLink {
                        detailedSettingsForm
                    } label: {
                        Text("字体").frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                    NavigationLink {
                        detailedSettingsForm
                    } label: {
                        Text("更多选项").frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                // 亮度
                HStack(spacing: 10) {
                    Image(systemName: "sun.min").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { 0.55 - dim }, set: { dim = 0.55 - $0 }), in: 0...0.55)
                        .tint(DS.accent)
                    Image(systemName: "sun.max").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
            // 1.6.4 去掉「阅读设置」标题，面板上下缩紧贴近选项，不留大片空白
            .navigationBarHidden(true)
            .onChange(of: backgroundPickerItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        backgroundStore.save(data)
                    }
                    backgroundPickerItem = nil
                }
            }
        }
    }

    /// 自动滚屏小窗：非常小的弹出窗调速度，点开始缩放回去（1.6.3，带弹出缩放动画）
    private var autoScrollPopup: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自动滚屏").font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        showAutoScrollPopup = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                Text("慢").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { 32 - autoScrollSeconds },
                    set: { autoScrollSeconds = min(30, max(2, 32 - $0)) }
                ), in: 2...30, step: 1).tint(DS.accent)
                Text("快").font(.caption).foregroundStyle(.secondary)
            }
            Text("每页 \(Int(autoScrollSeconds)) 秒").font(.caption).foregroundStyle(.secondary)
            Button {
                if autoTurning {
                    autoTurning = false
                    reader.message = "自动滚屏已关闭"
                } else {
                    pageTurnMode = autoScrollAnimation // 1.6.5：滚动模式点开始也切分页自动翻页+横屏透明线
                    autoTurning = true
                    reader.message = "自动滚屏已开启"
                }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    showAutoScrollPopup = false
                    showControls = false
                }
            } label: {
                Label(autoTurning ? "停止" : "开始",
                      systemImage: autoTurning ? "stop.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(DS.accent, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 230)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, 16)
        .padding(.top, 118)
        .transition(.scale(scale: 0.55, anchor: .topLeading).combined(with: .opacity))
    }

    private func presetButton(_ title: String, _ id: String) -> some View {
        Button {
            layoutPreset = id
            switch id {
            case "compact": fontSize = 17; lineSpacing = 6; pageMargin = 16; showCustomFontSize = false
            case "medium": fontSize = 19; lineSpacing = 9; pageMargin = 20; showCustomFontSize = false
            default:
                withAnimation(.easeInOut(duration: 0.2)) { showCustomFontSize.toggle() }
            }
        } label: {
            Text(title)
                .font(.subheadline)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(layoutPreset == id ? DS.accent.opacity(0.16) : Color.black.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                    layoutPreset == id ? DS.accent : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func applyOrientation() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let mask: UIInterfaceOrientationMask = orientation == "portrait" ? .portrait
            : (orientation == "landscape" ? .landscape : .allButUpsideDown)
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    /// 翻页半窗：仿真/平移/覆盖/淡出/滚动 + 点击区域 + 方向（照源阅读截图）
    private var pageTurnSheet: some View {
        NavigationStack {
            Form {
                Section("翻页方式") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                        GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        pageTurnModeButton("仿真", "simulation")
                        pageTurnModeButton("平移", "slide")
                        pageTurnModeButton("覆盖", "cover")
                        pageTurnModeButton("淡出", "fade")
                    }
                    pageTurnModeButton("滚动（全屏滚动）", "scroll")
                }
                Section("点击翻页区域") {
                    tapActionPicker("左侧点击", $tapLeft)
                    tapActionPicker("中间点击", $tapCenter)
                    tapActionPicker("右侧点击", $tapRight)
                }
                Section("方向") {
                    Picker("方向", selection: $orientation) {
                        Text("竖屏").tag("portrait")
                        Text("跟随系统").tag("system")
                        Text("横屏").tag("landscape")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: orientation) { _, _ in applyOrientation() }
                }
            }
            .navigationTitle("翻页")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func pageTurnModeButton(_ title: String, _ id: String) -> some View {
        Button { pageTurnMode = id } label: {
            Text(title)
                .font(.subheadline)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(pageTurnMode == id ? DS.accent.opacity(0.14) : Color.black.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                    pageTurnMode == id ? DS.accent : Color.black.opacity(0.15),
                    lineWidth: pageTurnMode == id ? 2 : 1))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func tapActionPicker(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("上一页").tag("prev")
            Text("菜单").tag("menu")
            Text("下一页").tag("next")
            Text("无").tag("none")
        }
    }

    private var detailedSettingsForm: some View {
            Form {
                Section("界面控制") {
                    Picker("深色模式", selection: $darkMode) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    Picker("屏幕常亮", selection: $keepScreenMode) {
                        Text("跟随系统").tag("system")
                        Text("常亮").tag("always")
                        Text("不常亮").tag("never")
                    }
                    .onChange(of: keepScreenMode) { _, _ in
                        UIApplication.shared.isIdleTimerDisabled = effectiveKeepScreenOn
                    }
                    Picker("底部小横条", selection: $homeIndicator) {
                        Text("自动隐藏").tag("auto")
                        Text("显示").tag("show")
                        Text("隐藏").tag("hide")
                    }
                    Picker("系统状态栏", selection: $statusBarMode) {
                        Text("菜单页").tag("menu")
                        Text("始终显示").tag("always")
                        Text("始终隐藏").tag("hidden")
                    }
                    Toggle("长按弹出菜单", isOn: $longPressMenu)
                    Toggle("滑动退出阅读", isOn: $swipeExit)
                    HStack {
                        Text("滑动退出灵敏度")
                        Spacer()
                        Text(String(format: "%.2f", swipeExitSensitivity)).monospacedDigit()
                        Stepper("", value: $swipeExitSensitivity, in: 1...6, step: 0.5).labelsHidden()
                    }
                    Toggle("全屏滚动", isOn: Binding(
                        get: { scrollMode },
                        set: { pageTurnMode = $0 ? "scroll" : "slide" }))
                }
                Section("阅读内容配置") {
                    Picker("标题位置", selection: $titlePosition) {
                        Text("靠左").tag("left")
                        Text("居中").tag("center")
                        Text("靠右").tag("right")
                    }
                    Toggle("显示章节标题", isOn: $showTitle)
                    stepperRow(title: "标题字号", value: $titleSize, range: 10...18, step: 1, unit: "")
                    Picker("简繁转换", selection: $scriptMode) {
                        Text("默认").tag("default")
                        Text("简体").tag("simplified")
                        Text("繁体").tag("traditional")
                    }
                }
                Section("翻页配置") {
                    Toggle("双指双击启动/关闭自动滚屏", isOn: $autoScrollGesture)
                    Toggle("自动滚屏（自动翻页）", isOn: $autoTurning)
                        .onChange(of: autoTurning) { _, on in
                            if on { pageTurnMode = autoScrollAnimation }
                        }
                    HStack {
                        Text("自动滚屏单页时间")
                        Spacer()
                        Text("\(Int(autoScrollSeconds)) 秒").monospacedDigit()
                        Stepper("", value: $autoScrollSeconds, in: 2...30, step: 1).labelsHidden()
                    }
                    Picker("自动滚屏动画", selection: $autoScrollAnimation) {
                        Text("覆盖").tag("cover")
                        Text("平移").tag("slide")
                        Text("淡出").tag("fade")
                        Text("仿真").tag("simulation")
                    }
                    .onChange(of: autoScrollAnimation) { _, newValue in
                        if autoTurning { pageTurnMode = newValue }
                    }
                    tapActionPicker("左侧点击", $tapLeft)
                    tapActionPicker("中间点击", $tapCenter)
                    tapActionPicker("右侧点击", $tapRight)
                    Picker("方向", selection: $orientation) {
                        Text("竖屏").tag("portrait")
                        Text("跟随系统").tag("system")
                        Text("横屏").tag("landscape")
                    }
                    .onChange(of: orientation) { _, _ in applyOrientation() }
                }
                Section("听书配置") {
                    Picker("听书方式", selection: $ttsMode) {
                        Text("按章听书").tag("chapter")
                        Text("按页听书").tag("page")
                    }
                    Text("听书时手动翻页会自动跟随到新页继续读。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("主题") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DS.Spacing.md) {
                            ForEach(ReadTheme.all) { item in
                                Button {
                                    themeId = item.id
                                    darkMode = (item.id == "night" || item.id == "black") ? "dark" : "light"
                                } label: {
                                    VStack(spacing: DS.Spacing.xs) {
                                        RoundedRectangle(cornerRadius: DS.Radius.md)
                                            .fill(item.background)
                                            .frame(width: 52, height: 52)
                                            .overlay(
                                                Text("文")
                                                    .font(.system(size: 20, design: .serif))
                                                    .foregroundStyle(item.text)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: DS.Radius.md)
                                                    .strokeBorder(
                                                        themeId == item.id ? DS.accent : DS.separator,
                                                        lineWidth: themeId == item.id ? 2.5 : 1
                                                    )
                                            )
                                        Text(item.name).font(.caption2)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, DS.Spacing.xs)
                    }
                }

                Section {
                    PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                        Label(backgroundStore.hasImage ? "更换背景图片" : "选择背景图片",
                              systemImage: "photo")
                    }
                    if backgroundStore.hasImage {
                        Button(role: .destructive) {
                            backgroundStore.clear()
                        } label: {
                            Label("清除背景图片", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("自定义背景")
                } footer: {
                    Text("从相册选一张图当阅读背景，全屏铺满；清除后恢复主题色。")
                }

                Section("翻页方式") {
                    Picker("翻页方式", selection: $pageTurnMode) {
                        Text("滚动").tag("scroll")
                        Text("滑动").tag("slide")
                        Text("覆盖").tag("cover")
                        Text("仿真").tag("simulation")
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("广告过滤", isOn: $filterEnabled)
                    TextField("自定义过滤词（每行一个）", text: $filterWords, axis: .vertical)
                        .lineLimit(2...5)
                        .font(.caption)
                    Button("应用过滤并重新加载本章") {
                        reader.clearCache()
                        reader.retry()
                        showSettings = false
                    }
                } header: {
                    Text("过滤")
                } footer: {
                    Text("内置规则去除「请记住本书首发域名」等广告行；自定义词命中整行删除。")
                }

                Section("排版") {
                    stepperRow(
                        title: "字号", value: $fontSize,
                        range: 14...30, step: 1, unit: ""
                    )
                    stepperRow(
                        title: "行距", value: $lineSpacing,
                        range: 2...20, step: 1, unit: ""
                    )
                    stepperRow(
                        title: "边距", value: $pageMargin,
                        range: 10...44, step: 2, unit: ""
                    )
                    Picker("字体", selection: $fontName) {
                        ForEach(ReaderFont.all) { f in
                            Text(f.name).tag(f.postScript)
                        }
                    }
                }

                Section("亮度") {
                    HStack {
                        Image(systemName: "sun.min")
                            .foregroundStyle(.secondary)
                        Slider(value: $dim, in: 0...0.55)
                            .tint(DS.accent)
                        Image(systemName: "moon")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle("沉浸阅读（隐藏标题与状态行）", isOn: $immersive)
                    Toggle("阅读时常亮", isOn: $keepScreenOn)
                        .onChange(of: keepScreenOn) { _, newValue in
                            UIApplication.shared.isIdleTimerDisabled = newValue
                        }
                }

                Section("预览") {
                    Text("　　这是一段用于预览当前排版效果的示例文字，可据此调整字号与行距到最舒适的状态。")
                        .font(Font(PageLayout.font(name: fontName, size: fontSize)))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(theme.text)
                        .padding(.vertical, DS.Spacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowBackground(
                            ZStack {
                                theme.background
                                if let image = backgroundStore.image {
                                    Image(uiImage: image).resizable().scaledToFill()
                                }
                            }.clipped()
                        )
                }
            }
            .navigationTitle("更多设置")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: backgroundPickerItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        backgroundStore.save(data)
                    }
                    backgroundPickerItem = nil
                }
            }
    }

    private func stepperRow(
        title: String, value: Binding<Double>,
        range: ClosedRange<Double>, step: Double, unit: String
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button {
                value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            Text("\(Int(value.wrappedValue))\(unit)")
                .monospacedDigit()
                .frame(minWidth: 36)
            Button {
                value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.primary)
    }

    // MARK: - 目录面板

    // MARK: - 书签面板

    private var bookmarksSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        addBookmarkHere()
                    } label: {
                        Label("为当前位置添加书签", systemImage: "bookmark.fill")
                    }
                    .disabled(currentBookmarked)
                }
                if bookmarkList.isEmpty {
                    Text("还没有书签，读到想标记的地方点上面按钮即可。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Section("已保存 \(bookmarkList.count) 处") {
                        ForEach(bookmarkList) { bm in
                            Button {
                                reader.goToChapter(bm.chapterIndex, offset: bm.position)
                                showBookmarks = false
                            } label: {
                                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                                    Text(bm.chapterTitle)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !bm.excerpt.isEmpty {
                                        Text(bm.excerpt)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            for i in offsets {
                                shelf.removeBookmark(bookUrl: book.bookUrl, id: bookmarkList[i].id)
                            }
                            bookmarkList = shelf.bookmarks(for: book.bookUrl)
                        }
                    }
                }
            }
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showBookmarks = false }
                }
            }
            .task { bookmarkList = shelf.bookmarks(for: book.bookUrl) }
        }
        .presentationDetents([.medium, .large])
    }

    /// 当前章节+偏移是否已加书签
    private var currentBookmarked: Bool {
        shelf.hasBookmark(bookUrl: book.bookUrl, chapterIndex: currentIndex, position: reader.anchor)
    }

    /// 长按原地选字：就在当前页上选中（不弹新页），菜单含「过滤」。
    private func selectTextOverlay(margin: Double) -> some View {
        // 1.5.8：VStack 固定布局。旧版 ZStack 里 UITextView 按内容固有宽度撑出
        // 屏幕，正文重排错位、右侧被裁，「关闭」按钮被挤到屏外无从取消。
        VStack(spacing: 0) {
            HStack(spacing: DS.Spacing.lg) {
                Text("长按选中文字，菜单里点「过滤」")
                    .font(.caption).foregroundStyle(theme.text.opacity(0.6))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("复制本页") {
                    UIPasteboard.general.string = copyText
                    reader.message = "已复制本页正文"
                }
                .font(.subheadline)
                Button("取消") { showCopyActions = false }
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.top, 54)
            .padding(.bottom, DS.Spacing.md)
            SelectableTextView(
                text: copyText,
                fontName: fontName,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                textColor: theme.text,
                background: backgroundStore.hasImage ? .clear : theme.background,
                onFilter: { selected in addFilterWords(selected) },
                scrollEnabled: true,
                inset: UIEdgeInsets(top: 4, left: margin, bottom: 16, right: margin)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Button("取消选择，返回阅读") { showCopyActions = false }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReaderBackgroundView(fallback: theme.background))
        .ignoresSafeArea()
    }

    /// 选中文字加入自定义过滤词（多行逐行加、去重），开启过滤并重载本章应用。
    private func addFilterWords(_ selected: String) {
        let lines = selected
            .split(whereSeparator: { $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        var existing = filterWords
            .split(whereSeparator: { $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let added = lines.filter { !existing.contains($0) }
        existing.append(contentsOf: added)
        filterWords = existing.joined(separator: "\n")
        filterEnabled = true
        showCopyActions = false
        reader.clearCache()
        reader.retry()
        let shown = added.first ?? lines[0]
        reader.message = added.isEmpty
            ? "过滤词已存在：\(shown.prefix(20))"
            : "已添加过滤：\(shown.prefix(20))"
    }

    private func addBookmarkHere() {
        let title = chapters[safe: currentIndex]?.title ?? "第 \(currentIndex + 1) 章"
        let excerpt = reader.pagination?.text(at: reader.pageIndex) ?? ""
        shelf.addBookmark(bookUrl: book.bookUrl, chapterIndex: currentIndex,
                          chapterTitle: title, position: reader.anchor,
                          excerpt: excerpt.trimmingCharacters(in: .whitespacesAndNewlines))
        bookmarkList = shelf.bookmarks(for: book.bookUrl)
        reader.message = "已添加书签"
    }

    private var catalogSheet: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                let indexes = shelf.cachedChapters(for: book.bookUrl).indexes
                List(chapters.indices, id: \.self) { index in
                    Button {
                        goTo(index)
                        showCatalog = false
                    } label: {
                        HStack {
                            Text(chapters[index].title)
                                .font(.subheadline)
                                .foregroundStyle(
                                    index == currentIndex ? DS.accent : .primary
                                )
                                .lineLimit(1)
                            Spacer()
                            if index == currentIndex {
                                Image(systemName: "location.fill")
                                    .font(.caption2)
                                    .foregroundStyle(DS.accent)
                            } else if indexes.contains(index) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary.opacity(0.5))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .id(index)
                }
                .listStyle(.plain)
                .onAppear { proxy.scrollTo(currentIndex, anchor: .center) }
            }
            .navigationTitle("目录 · \(chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showCatalog = false }
                }
            }
        }
    }

    // MARK: - 数据

    private func goTo(_ index: Int) {
        reader.goToChapter(index)
    }

    /// 把正文中的 `<img>` 替换为占位符 `\u{FFFC}`，返回清洗后的文本与图片锚点。
    /// - 图片 src 以章节 URL 为基准绝对化
    /// - 锚点 offset 是替换后文本的 UTF-16 偏移，与分页器的字符偏移一致
    private nonisolated static func parseImages(_ raw: String, baseURL: String) -> (text: String, anchors: [ImageAnchor]) {
        // 1.5.4：正文图片全部剥掉，只留纯文本，永不生成图片锚点
        (TextFormatter.format(raw), [])
    }

    /// 滚动模式：按图片锚点把正文切成文本/图片块。
    private enum ScrollBlock {
        case text(String)
        case image(String)
    }

    private static func splitByImages(_ text: String, anchors: [ImageAnchor]) -> [ScrollBlock] {
        guard !anchors.isEmpty else { return [.text(text)] }
        let sorted = anchors.sorted { $0.offset < $1.offset }
        let ns = text as NSString
        var blocks: [ScrollBlock] = []
        var cursor = 0
        for anchor in sorted {
            let offset = min(max(0, anchor.offset), ns.length)
            if offset > cursor {
                blocks.append(.text(ns.substring(with: NSRange(location: cursor, length: offset - cursor))))
            }
            if offset < ns.length {
                blocks.append(.image(anchor.url))
            }
            cursor = min(ns.length, offset + 1)
        }
        if cursor < ns.length {
            blocks.append(.text(ns.substring(from: cursor)))
        }
        return blocks
    }

    private func startSession() {
        let repository = shelf
        let sources = sourceRepo
        let currentBook = book
        let catalog = chapters
        reader.start(load: { index in
            let raw: String
            // 缓存读盘放后台，避免进入阅读转场期间主线程同步 IO 卡顿
            let cached = await Task.detached(priority: .userInitiated) {
                repository.loadContent(bookUrl: currentBook.bookUrl, chapterIndex: index)
            }.value
            if let cached {
                raw = cached
            } else {
                guard let source = sources.source(for: currentBook.origin) else {
                    throw ReaderError.missingSource
                }
                raw = try await WebBook.content(
                    source: source, book: currentBook, chapter: catalog[index],
                    nextChapterUrl: catalog[safe: index + 1]?.url
                )
                try Task.checkCancellation()
                repository.saveContent(raw, bookUrl: currentBook.bookUrl, chapterIndex: index)
            }
            let base = catalog[safe: index]?.url ?? currentBook.bookUrl
            let filterOn = filterEnabled
            let words = filterWords
            let parsed = await Task.detached(priority: .userInitiated) {
                let images = Self.parseImages(raw, baseURL: base)
                let text = filterOn ? Self.applyFilter(images.text, customWords: words) : images.text
                return (text: text, anchors: images.anchors)
            }.value
            reader.setImageAnchors(parsed.anchors, forChapter: index)
            return parsed.text
        }, onProgress: { [progressThrottle] index, position in
            // 翻页路径节流：进度写盘+书架重绘每页都做是卡顿来源，
            // 章节变化立即存，章内最多 3 秒存一次，退出时 flush 补存。
            progressThrottle.report(index: index, position: position,
                                    shelf: repository, bookUrl: currentBook.bookUrl,
                                    chapters: catalog)
        })
    }

    /// 广告过滤：内置广告行模式 + 自定义过滤词，命中整行删除。
    private nonisolated static func applyFilter(_ text: String, customWords: String) -> String {
        let adPatterns = [
            "请记住本书首发域名", "本书首发", "一秒记住", "天才一秒记住",
            "最新网址", "手机版阅读", "手机阅读", "章节错误", "点此举报",
            "加入书签", "推荐阅读", "笔趣阁", "www\\.[a-z0-9-]+\\.(com|net|org|cc|io)",
            "m\\.[a-z0-9-]+\\.(com|net|org|cc)"
        ]
        let custom = customWords
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let regexes = adPatterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let kept = lines.filter { line in
            let str = String(line)
            if custom.contains(where: { str.contains($0) }) { return false }
            let range = NSRange(location: 0, length: (str as NSString).length)
            return !regexes.contains { $0.firstMatch(in: str, range: range) != nil }
        }
        return kept.joined(separator: "\n")
    }

    private enum ReaderError: LocalizedError {
        case missingSource
        var errorDescription: String? { "本章尚未缓存，且找不到对应书源" }
    }

}

extension Array {
    /// 安全下标，越界返回 nil
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// 阅读页脚左侧：小电池图标（无数字、填充按电量比例）+ 时间（HH:mm）。
/// 监听系统电量与充电状态变化；模拟器电量不可用（-1）时填充为空；时间每 30 秒刷新。
struct ReaderFooterLeft: View {
    @State private var level: Float = -1
    @State private var charging = false

    var body: some View {
        HStack(spacing: 4) {
            BatteryIconView(level: level)
            if charging {
                Image(systemName: "bolt.fill").font(.system(size: 7))
            }
            TimelineView(.periodic(from: Date(), by: 30)) { context in
                Text(Self.timeFormatter.string(from: context.date))
            }
        }
        .font(.system(size: 10)).monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("电量 \(level >= 0 ? "\(Int((level * 100).rounded()))%" : "未知")")
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.batteryLevelDidChangeNotification
        )) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.batteryStateDidChangeNotification
        )) { _ in refresh() }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()


    private func refresh() {
        let device = UIDevice.current
        charging = device.batteryState == .charging || device.batteryState == .full
        // 模拟器返回 -1：保持未知，填充为空
        level = device.batteryLevel
    }
}


/// 小电池图标：无数字，填充条按电量比例，右侧带正极小头（1.5.16 按确认效果图）。
private struct BatteryIconView: View {
    let level: Float // 0~1，-1 未知

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(lineWidth: 1)
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 1)
                        .frame(width: max(0, (geo.size.width - 2) * CGFloat(min(1, max(0, level)))))
                        .padding(1)
                }
            }
            .frame(width: 18, height: 9)
            // 电池正极小头
            RoundedRectangle(cornerRadius: 0.5)
                .frame(width: 2, height: 4)
                .opacity(0.7)
        }
    }
}

/// 阅读进度节流器（引用类型，供 loader 闭包捕获）：
/// 章节变化立即保存，章内翻页最多 3 秒保存一次，退出时 flush。
@MainActor
final class ProgressThrottle {
    private var lastSave = Date.distantPast
    private var lastChapter = -1
    private var pending: (index: Int, position: Int)?

    func report(index: Int, position: Int, shelf: BookshelfRepository,
                bookUrl: String, chapters: [BookChapter]) {
        pending = (index, position)
        let now = Date()
        guard index != lastChapter || now.timeIntervalSince(lastSave) >= 3 else { return }
        save(shelf: shelf, bookUrl: bookUrl, chapters: chapters)
    }

    func flush(shelf: BookshelfRepository, bookUrl: String, chapters: [BookChapter]) {
        guard pending != nil else { return }
        save(shelf: shelf, bookUrl: bookUrl, chapters: chapters)
    }

    private func save(shelf: BookshelfRepository, bookUrl: String, chapters: [BookChapter]) {
        guard let pending else { return }
        lastSave = Date()
        if pending.index != lastChapter {
            shelf.markUpdateSeen(bookUrl: bookUrl)
        }
        lastChapter = pending.index
        shelf.updateProgress(bookUrl: bookUrl, chapterIndex: pending.index,
                             chapterTitle: chapters[safe: pending.index]?.title,
                             position: pending.position)
        self.pending = nil
    }
}
