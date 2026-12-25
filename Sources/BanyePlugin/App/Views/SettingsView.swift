import SwiftUI
import UIKit
import PhotosUI
import WebKit
import UniformTypeIdentifiers

/// 设置页：聚合缓存管理、阅读默认排版、启动行为与关于信息。
///
/// 阅读排版键与 `ReaderView` 共用同一批 `reader.*`，改动即时反映到阅读器；
/// 缓存大小与清理复用 `BookshelfRepository` 已有能力。
struct SettingsView: View {
    @EnvironmentObject private var shelf: BookshelfRepository
    @EnvironmentObject private var sourceRepo: BookSourceRepository
    @EnvironmentObject private var downloader: DownloadManager

    @AppStorage("reader.themeId") private var themeId = "paper"
    @AppStorage("reader.darkMode") private var darkMode = "system"
    @AppStorage("reader.fontSize") private var fontSize: Double = 19
    @AppStorage("reader.lineSpacing") private var lineSpacing: Double = 9
    @AppStorage("reader.pageMargin") private var pageMargin: Double = 20
    @AppStorage("reader.keepScreenOn") private var keepScreenOn = true
    @AppStorage("shelf.autoResume") private var autoResume = true

    /// 缓存占用字节数，进入时异步计算，避免阻塞界面
    @State private var cacheBytes: Int64 = 0
    @State private var isCalculating = false
    @State private var showClearConfirm = false
    @State private var toast: String?
    @State private var exportDocument: BackupDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var pendingImport: Data?
    @State private var showImportConfirm = false
    @ObservedObject private var backgroundStore = ReaderBackgroundStore.shared
    @ObservedObject private var githubBackup = GitHubBackupManager.shared
    @State private var showGitHubRestoreConfirm = false
    @State private var showCancelLoginConfirm = false
    @State private var authWebURL: URL?
    @State private var showResetConfirm = false
    @State private var backgroundPickerItem: PhotosPickerItem?

    private var theme: ReadTheme { ReadTheme.theme(for: themeId) }

    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
        NavigationStack {
            Form {
                readingSection
                startupSection
                storageSection
                sourceSection
                backupSection
                githubBackupSection
                resetSection
                aboutSection
            }
            .edgeSwipeBack { dismiss() }
            .onAppear { githubBackup.resumePendingLoginIfNeeded() }
            // 1.6.6：从浏览器授权切回时页面可能不重走 onAppear，回前台就恢复轮询
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                githubBackup.resumePendingLoginIfNeeded()
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .task { await recalcCache() }
            .onChange(of: backgroundPickerItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    if let data = try? await item.loadTransferable(type: Data.self),
                       backgroundStore.save(data) {
                        toast = "已设置阅读背景"
                    } else {
                        toast = "背景图片读取失败"
                    }
                    backgroundPickerItem = nil
                }
            }
            .toast($toast)
            .fileExporter(isPresented: $showExporter, document: exportDocument,
                          contentType: .json, defaultFilename: "阅读备份.json") { result in
                if case .success = result { toast = "备份已导出" }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    toast = "备份文件读取失败"
                    return
                }
                pendingImport = data
                showImportConfirm = true
            }
            .confirmationDialog("导入备份将覆盖当前设置、书源和书架，继续？",
                                isPresented: $showImportConfirm, titleVisibility: .visible) {
                Button("导入并覆盖", role: .destructive) {
                    if let data = pendingImport,
                       let summary = BackupManager.restore(data, shelf: shelf, sourceRepo: sourceRepo) {
                        toast = summary
                    } else {
                        toast = "备份格式不对，导入失败"
                    }
                    pendingImport = nil
                }
                Button("取消", role: .cancel) { pendingImport = nil }
            }
            .confirmationDialog(
                "清除全部缓存？",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("清除全部缓存", role: .destructive) { clearAllCache() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除所有已下载正文和目录缓存，书架和阅读进度会保留。")
            }
        }
        // 1.6.8：授权页用插件内嵌 WKWebView 全屏覆盖显示，不走 sheet present、
        // 不外部跳转。1.6.7 实测 Gnoix 宿主里 sheet 上再 present Safari sheet
        // 会把下层设置页一起收掉回书架；覆盖层在插件自身视图层级内，无 present。
        if let authWebURL {
            GitHubAuthWebView(url: authWebURL,
                              userCode: githubBackup.pendingUserCode) {
                self.authWebURL = nil
                githubBackup.resumePendingLoginIfNeeded()
            }
            .transition(.move(edge: .bottom))
            .zIndex(10)
        }
        }
        .animation(.easeInOut(duration: 0.25), value: authWebURL != nil)
        .onChange(of: githubBackup.isLoggedIn) { _, loggedIn in
            if loggedIn { authWebURL = nil }
        }
    }

    // MARK: - 阅读排版

    private var readingSection: some View {
        Section("阅读") {
            Picker("深色模式", selection: $darkMode) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
            Picker("主题", selection: $themeId) {
                ForEach(ReadTheme.all) { item in
                    Text(item.name).tag(item.id)
                }
            }
            .onChange(of: themeId) { _, newValue in
                darkMode = (newValue == "night" || newValue == "black") ? "dark" : "light"
            }
            stepperRow(title: "字号", value: $fontSize, range: 14...30, step: 1)
            stepperRow(title: "行距", value: $lineSpacing, range: 2...20, step: 1)
            stepperRow(title: "边距", value: $pageMargin, range: 10...44, step: 2)
            HStack {
                Text("自定义背景")
                Spacer()
                if let image = backgroundStore.image {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Text("未设置").foregroundStyle(.secondary)
                }
            }
            PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                Label(backgroundStore.hasImage ? "更换背景图片" : "选择背景图片",
                      systemImage: "photo")
            }
            if backgroundStore.hasImage {
                Button(role: .destructive) {
                    backgroundStore.clear()
                    toast = "已清除背景图片"
                } label: {
                    Label("清除背景图片", systemImage: "trash")
                }
            }
            Toggle("阅读时屏幕常亮", isOn: $keepScreenOn)
        }
    }

    // MARK: - 启动

    private var startupSection: some View {
        Section {
            Toggle("启动后自动续看", isOn: $autoResume)
        } header: {
            Text("启动")
        } footer: {
            Text("打开 App 时自动进入上次阅读的书；关闭后停留在书架。")
        }
    }

    // MARK: - 存储

    private var storageSection: some View {
        Section {
            HStack {
                Text("缓存占用")
                Spacer()
                if isCalculating {
                    ProgressView().controlSize(.small)
                } else {
                    Text(Self.formatBytes(cacheBytes))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Text("清除全部缓存")
            }
            .disabled(cacheBytes == 0 || isCalculating || downloader.isDownloading)
        } header: {
            Text("存储")
        } footer: {
            if downloader.isDownloading {
                Text("下载进行中，暂不能清除缓存。")
            } else {
                Text("清除后离线正文需要重新下载，书架和阅读进度不受影响。")
            }
        }
    }

    // MARK: - 书源

    private var sourceSection: some View {
        Section("书源") {
            HStack {
                Text("已导入书源")
                Spacer()
                Text("\(sourceRepo.sources.count) 个")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack {
                Text("已启用")
                Spacer()
                Text("\(sourceRepo.enabledSources.count) 个")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    // MARK: - 备份

    private var backupSection: some View {
        Section {
            Button {
                if let data = BackupManager.makeBackup(shelf: shelf, sourceRepo: sourceRepo) {
                    exportDocument = BackupDocument(data: data)
                    showExporter = true
                } else {
                    toast = "备份生成失败"
                }
            } label: {
                Label("备份全部数据", systemImage: "square.and.arrow.up")
            }
            Button {
                showImporter = true
            } label: {
                Label("导入备份", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("备份")
        } footer: {
            Text("一个文件备份全部：设置、书源、书籍与阅读进度、目录、书签、过滤词、听书源。导入会覆盖当前数据。")
        }
    }

    // MARK: - GitHub 备份

    private var githubBackupSection: some View {
        Section {
            if githubBackup.isLoggedIn {
                HStack {
                    Label("已登录 GitHub", systemImage: "person.crop.circle.badge.checkmark")
                    Spacer()
                    Text(githubBackup.username ?? "")
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task { await githubBackup.backupNow(shelf: shelf, sourceRepo: sourceRepo) }
                } label: {
                    Label("立即备份到 GitHub", systemImage: "icloud.and.arrow.up")
                }
                .disabled(githubBackup.isBusy)
                Button {
                    showGitHubRestoreConfirm = true
                } label: {
                    Label("从 GitHub 还原", systemImage: "icloud.and.arrow.down")
                }
                .disabled(githubBackup.isBusy)
                Toggle("自动备份", isOn: $githubBackup.autoBackupEnabled)
                if githubBackup.autoBackupEnabled {
                    Picker("自动备份间隔", selection: $githubBackup.autoIntervalHours) {
                        ForEach(GitHubBackupManager.autoIntervalOptions, id: \.self) { hours in
                            Text("每 \(hours) 小时").tag(hours)
                        }
                    }
                }
                if let last = githubBackup.lastBackupAt {
                    HStack {
                        Text("上次备份")
                        Spacer()
                        Text(last.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                }
                Button(role: .destructive) {
                    githubBackup.logout()
                } label: {
                    Label("退出 GitHub 登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else if let code = githubBackup.pendingUserCode {
                // 1.6.6：验证码/授权链接/取消必须各占一行。挤在同一 Form 行时
                // 点「打开授权页」会连带触发同行的「取消登录」，一点就取消。
                Text("在浏览器打开 GitHub 授权页，输入下面验证码：")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    Text(code)
                        .font(.title2.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        // 复制纯验证码（去掉横杠），粘贴到 GitHub 直接可用
                        UIPasteboard.general.string = code.replacingOccurrences(of: "-", with: "")
                        toast = "已复制验证码（无横杠）"
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                }
                if let url = githubBackup.pendingVerificationURL {
                    // 1.6.8：插件内嵌 WKWebView 覆盖层打开，不外部跳转、
                    // 不 sheet present（1.6.7 Safari sheet 在宿主里把设置页
                    // 一起收掉）。关掉覆盖层直接回设置页，轮询在单例里继续。
                    Button {
                        authWebURL = url
                    } label: {
                        Label("打开 GitHub 授权页", systemImage: "safari")
                    }
                    .buttonStyle(.borderless)
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        toast = "已复制授权链接，可手动切浏览器打开"
                    } label: {
                        Label("复制授权链接", systemImage: "link")
                    }
                    .buttonStyle(.borderless)
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("等待授权中，返回后自动继续").foregroundStyle(.secondary)
                }
                // 1.6.7：取消必须二次确认。即使 Form 点击被连带触发，
                // 也只是打开确认弹窗，不会直接取消登录、不会清 pending。
                Button(role: .destructive) {
                    showCancelLoginConfirm = true
                } label: {
                    Text("取消登录")
                }
                .buttonStyle(.borderless)
            } else {
                Button {
                    githubBackup.startLogin()
                } label: {
                    Label("登录 GitHub 账号", systemImage: "person.crop.circle.badge.plus")
                }
                .disabled(githubBackup.isBusy)
            }
            if githubBackup.isBusy && githubBackup.pendingUserCode == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("处理中…").foregroundStyle(.secondary)
                }
            }
            if !githubBackup.statusMessage.isEmpty {
                Text(githubBackup.statusMessage).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("GitHub 备份")
        } footer: {
            Text("登录自己的 GitHub 后，全部设置、书源、书籍与阅读进度备份到你账号下的私有仓库 yuedu-backup，别人看不到。每个人备份在各自账号里。自动备份在应用打开期间按间隔检查。")
        }
        .confirmationDialog("从 GitHub 还原将覆盖当前设置、书源和书架，继续？",
                            isPresented: $showGitHubRestoreConfirm, titleVisibility: .visible) {
            Button("还原并覆盖", role: .destructive) {
                Task {
                    if let summary = await githubBackup.restoreNow(shelf: shelf, sourceRepo: sourceRepo) {
                        toast = summary
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("确定取消 GitHub 登录？验证码将作废。",
                            isPresented: $showCancelLoginConfirm,
                            titleVisibility: .visible) {
            Button("取消登录", role: .destructive) { githubBackup.cancelLogin() }
            Button("继续等待授权", role: .cancel) {}
        }
    }

    // MARK: - 一键还原

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                Label("一键还原（重置本机）", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("重置")
        } footer: {
            Text("重置手机里的全部设置、书源、书籍与阅读进度。只清本机，不会删除 GitHub 备份，之后可以从 GitHub 还原回来。")
        }
        .confirmationDialog("一键还原将重置本机全部设置、书源和书籍，GitHub 备份不受影响，继续？",
                            isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("重置本机", role: .destructive) {
                BackupManager.resetLocal(shelf: shelf, sourceRepo: sourceRepo)
                cacheBytes = 0
                toast = "已重置本机，GitHub 备份还在"
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            HStack {
                Text("阅读")
                Spacer()
                Text(Self.appVersion)
                    .foregroundStyle(.secondary)
            }
            Link(destination: URL(string: "https://github.com/dlyuanfen/yuedu")!) {
                HStack {
                    Text("仓库地址").foregroundStyle(.primary)
                    Spacer()
                    Text("github.com/dlyuanfen/yuedu")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack {
                Text("书架藏书")
                Spacer()
                Text("\(shelf.books.count) 本")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("免责声明")
                Text("本应用仅为阅读工具，不提供、不存储任何书籍内容。书源与书籍均由用户自行导入或添加，相关内容的版权归原作者及权利方所有；请仅访问你有权阅读的内容，不要将本应用用于任何侵权用途。因使用第三方书源或内容产生的纠纷与责任，由用户自行承担。GitHub 备份保存在用户自己的账号中，请妥善保管自己的账号与凭据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - 组件

    private func stepperRow(
        title: String, value: Binding<Double>,
        range: ClosedRange<Double>, step: Double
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
            Text("\(Int(value.wrappedValue))")
                .monospacedDigit()
                .frame(minWidth: 32)
            Button {
                value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.primary)
    }

    // MARK: - 逻辑

    private func recalcCache() async {
        isCalculating = true
        cacheBytes = await shelf.cacheSizeAsync()
        isCalculating = false
    }

    private func clearAllCache() {
        shelf.clearAllCache()
        shelf.flush()
        cacheBytes = 0
        toast = "已清除全部缓存"
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static var appVersion: String {
        let version = Bundle(for: BanyePluginEntry.self).infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle(for: BanyePluginEntry.self).infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }
}

// MARK: - 内嵌授权页（1.6.8 GitHub 设备码授权）

/// 插件自身视图层级内的全屏覆盖授权页：WKWebView 打开
/// github.com/login/device 完成登录授权，关闭按钮回设置页。
/// 不走 sheet/fullScreenCover present、不外部跳转，避开宿主收页。
private struct GitHubAuthWebView: View {
    let url: URL
    let userCode: String?
    let onClose: () -> Void
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    onClose()
                } label: {
                    Label("关闭", systemImage: "xmark")
                }
                .buttonStyle(.borderless)
                Spacer()
                VStack(spacing: 2) {
                    Text("GitHub 授权").font(.headline)
                    if let userCode {
                        Text("验证码 \(userCode)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Color.clear.frame(width: 44, height: 1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            AuthWebViewRepresentable(url: url, isLoading: $isLoading)
        }
        .background(Color(.systemBackground))
        .ignoresSafeArea(edges: .bottom)
    }
}

private struct AuthWebViewRepresentable: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isLoading: $isLoading) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 默认 websiteDataStore 保留 cookie，GitHub 登录态可复用
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var isLoading: Bool
        init(isLoading: Binding<Bool>) { _isLoading = isLoading }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading = false
        }
        // target=_blank 链接在同一 WebView 内打开，不新开窗口/不跳外部
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let target = navigationAction.request.url {
                webView.load(URLRequest(url: target))
            }
            return nil
        }
    }
}
