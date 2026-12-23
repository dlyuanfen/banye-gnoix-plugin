import SwiftUI
import UniformTypeIdentifiers

/// 书源管理页：导入、分组筛选、启停、调试、删除。
struct BookSourceView: View {
    @EnvironmentObject private var repo: BookSourceRepository

    @State private var searchText = ""
    @State private var selectedGroup: String?
    @State private var showImport = false
    @State private var showFileImporter = false
    @State private var importURL = ""
    @State private var importText = ""
    @State private var importTab = 0
    @State private var isImporting = false
    @State private var toast: String?
    @State private var toastIsError = false
    @State private var debugSource: BookSource?
    /// 验证结果：bookSourceUrl -> 可用/不可用（无记录=未验证），落盘供搜索排序用
    @State private var validation: [String: Bool] = SourceValidationStore.load()
    @State private var isValidating = false
    @State private var validateDone = 0
    @State private var validateTotal = 0
    @State private var showDeleteInvalid = false
    @State private var validateTask: Task<Void, Never>?
    @State private var validateDisableInvalid = true
    @State private var validateBad = 0
    private var invalidSources: [BookSource] {
        repo.sources.filter { validation[$0.bookSourceUrl] == false }
    }

    private var filtered: [BookSource] {
        var list = repo.search(keyword: searchText)
        if let selectedGroup {
            list = list.filter { $0.groups.contains(selectedGroup) }
        }
        return list
    }

    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if repo.sources.isEmpty {
                    EmptyStateView(
                        icon: "square.and.arrow.down",
                        title: "还没有书源",
                        message: "书源决定了能搜到什么书。\n可以从网络地址导入，或粘贴 JSON 内容。",
                        actionTitle: "导入书源",
                        action: { showImport = true }
                    )
                } else {
                    sourceList
                }
            }
            .background(AppBackground())
            .edgeSwipeBack { dismiss() }
            .navigationTitle("书源")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索书源名称 / 网址")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showImport = true
                        } label: {
                            Label("导入书源", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("从文件导入", systemImage: "folder")
                        }
                        if !repo.sources.isEmpty {
                            Divider()
                            if isValidating {
                                Button(role: .destructive) {
                                    validateTask?.cancel()
                                } label: {
                                    Label("停止检测（\(validateDone)/\(validateTotal)）", systemImage: "stop.circle")
                                }
                            } else {
                                Button {
                                    validateSources(disableInvalid: true)
                                } label: {
                                    Label("连通检测并禁用失效项", systemImage: "checkmark.shield")
                                }
                                Button {
                                    validateSources(disableInvalid: false)
                                } label: {
                                    Label("仅检测不禁用", systemImage: "stethoscope")
                                }
                            }
                            if !invalidSources.isEmpty {
                                Button(role: .destructive) {
                                    showDeleteInvalid = true
                                } label: {
                                    Label("删除已验证不可用（\(invalidSources.count)）", systemImage: "trash")
                                }
                            }
                            Button {
                                let removed = repo.deleteDuplicates()
                                toast = removed > 0 ? "已删除 \(removed) 个重复书源" : "没有重复书源"
                            } label: {
                                Label("删除重复书源", systemImage: "doc.on.doc")
                            }
                            Button {
                                repo.setEnabledForAll(true, in: repo.sources)
                                toast = "已启用全部 \(repo.sources.count) 个书源"
                            } label: {
                                Label("一键启用全部", systemImage: "checkmark.circle")
                            }
                            Button {
                                validation = [:]
                                SourceValidationStore.save(validation)
                                toast = "检测标记已重置，下次检测全部重查"
                            } label: {
                                Label("重置检测标记", systemImage: "arrow.counterclockwise")
                            }
                            .disabled(isValidating)
                            Button {
                                repo.setEnabledForAll(false, in: filtered)
                                toast = "已停用 \(filtered.count) 个书源"
                            } label: {
                                Label("全部停用", systemImage: "xmark.circle")
                            }
                            ShareLink(
                                item: exportFileURL(),
                                preview: SharePreview("书源导出.json")
                            ) {
                                Label("导出全部", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                if !repo.allGroups.isEmpty {
                    groupBar
                }
            }
            .sheet(isPresented: $showImport) { importSheet.presentationDetents([.large]).presentationDragIndicator(.visible) }
            .sheet(item: $debugSource) { source in
                SourceDebugView(source: source)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json, .text, .plainText, .data, .item]
            ) { result in
                handleFileImport(result)
            }
            .confirmationDialog("删除 \(invalidSources.count) 个不可用书源？",
                                isPresented: $showDeleteInvalid, titleVisibility: .visible) {
                Button("全选删除不可用书源", role: .destructive) {
                    let targets = invalidSources
                    for source in targets {
                        repo.delete(source)
                        validation[source.bookSourceUrl] = nil
                    }
                    SourceValidationStore.save(validation)
                    toast = "已删除 \(targets.count) 个不可用书源"
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("验证时搜索无结果或请求失败的书源将被删除，此操作不可恢复。")
            }
            .overlay(alignment: .bottom) {
                if isValidating {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("检测中 \(validateDone)/\(validateTotal)，失效 \(validateBad)")
                            .font(.subheadline)
                        Button("停止") { validateTask?.cancel() }
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                }
            }
            .toast($toast, isError: toastIsError)
        }
    }

    // MARK: - 分组栏

    private var groupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Spacing.sm) {
                groupChip(title: "全部 \(repo.sources.count)", isSelected: selectedGroup == nil) {
                    selectedGroup = nil
                }
                ForEach(repo.allGroups, id: \.self) { group in
                    groupChip(title: group, isSelected: selectedGroup == group) {
                        selectedGroup = selectedGroup == group ? nil : group
                    }
                }
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.sm)
        }
        .background(.bar)
    }

    private func groupChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, DS.Spacing.sm)
                .background(isSelected ? DS.accent : DS.accent.opacity(0.1))
                .foregroundStyle(isSelected ? .white : DS.accent)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 列表

    private var sourceList: some View {
        List {
            Section {
                ForEach(filtered) { source in
                    row(source)
                        .listRowBackground(DS.card)
                }
                .onDelete { offsets in
                    repo.delete(at: offsets, in: filtered)
                    toast = "已删除"
                }
            } footer: {
                Text("已启用 \(repo.enabledSources.count) / 共 \(repo.sources.count) 个书源")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ source: BookSource) -> some View {
        HStack(spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                Text(source.bookSourceName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(source.bookSourceUrl)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: DS.Spacing.xs) {
                    if !source.groups.isEmpty {
                        Text(source.groups.prefix(2).joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if source.sourceType != .text {
                        Text(typeLabel(source.sourceType)).chipStyle(color: .orange)
                    }
                    if !(source.exploreUrl ?? "").isEmpty {
                        Text("发现").chipStyle()
                    }
                    if let ok = validation[source.bookSourceUrl] {
                        Text(ok ? "可用" : "不可用")
                            .chipStyle(color: ok ? .green : .red)
                    }
                }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { source.isEnabled },
                set: { _ in repo.toggleEnabled(source) }
            ))
            .labelsHidden()
            .tint(DS.accent)
        }
        .padding(.vertical, DS.Spacing.xxs)
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                UIPasteboard.general.string = source.bookSourceName
            } label: {
                Label("复制书源名", systemImage: "doc.on.doc")
            }
            Button {
                UIPasteboard.general.string = source.bookSourceUrl
            } label: {
                Label("复制书源URL", systemImage: "link")
            }
            Button {
                debugSource = source
            } label: {
                Label("调试此书源", systemImage: "ladybug")
            }
            ShareLink(item: repo.exportJSON([source])) {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                repo.delete(source)
                toast = "已删除"
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func typeLabel(_ type: BookSourceType) -> String {
        switch type {
        case .text: return "文本"
        case .audio: return "有声"
        case .image: return "漫画"
        case .file: return "文件"
        }
    }

    // MARK: - 导入面板

    private var importSheet: some View {
        NavigationStack {
            Form {
                Picker("导入方式", selection: $importTab) {
                    Text("网络地址").tag(0)
                    Text("粘贴内容").tag(1)
                    Text("文件").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if importTab == 0 {
                    Section {
                        TextField("https://.../shuyuan", text: $importURL, axis: .vertical)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.callout)
                    } header: {
                        Text("书源订阅地址")
                    } footer: {
                        Text("支持返回 JSON 数组或单个书源对象的地址")
                    }

                    Section("常用书源仓库") {
                        ForEach(PresetSource.all) { preset in
                            Button {
                                importURL = preset.url
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name).font(.subheadline)
                                    Text(preset.note)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Section {
                        Button {
                            importBuiltin()
                        } label: {
                            HStack {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(DS.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("导入内置书源").font(.subheadline)
                                    Text("已通过真实联网验证，可直接搜索阅读")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    } footer: {
                        Text("网络书源仓库可能失效，内置书源可作为兜底")
                    }
                } else if importTab == 2 {
                    Section {
                        Button {
                            showImport = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showFileImporter = true }
                        } label: {
                            Label("选择书源文件（JSON）", systemImage: "folder")
                        }
                    } footer: {
                        Text("选择导出的书源 .json 文件即可导入，.txt 也可以")
                    }
                } else {
                    Section {
                        TextEditor(text: $importText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 220)
                    } header: {
                        Text("书源 JSON")
                    } footer: {
                        Text("直接粘贴从其他阅读 App 导出的书源 JSON")
                    }
                }
            }
            .navigationTitle("导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showImport = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("导入") { performImport() }
                            .disabled(importTab == 0 ? importURL.isEmpty : (importTab == 1 ? importText.isEmpty : true))
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - 书源验证

    /// 增量检测：只查未检测过的，验证一个落盘一个；
    /// 不可用立刻禁用（disableInvalid 时），随时可停止，
    /// 停止后已验证不可用的可一键删除，再次检测跳过已检测。
    private func validateSources(disableInvalid: Bool) {
        let targets = filtered.filter { validation[$0.bookSourceUrl] == nil }
        guard !isValidating else { return }
        guard !targets.isEmpty else {
            toast = "当前列表都已检测过，可重置检测标记后重查"
            return
        }
        isValidating = true
        validateDisableInvalid = disableInvalid
        validateDone = 0
        validateBad = 0
        validateTotal = targets.count
        validateTask = Task {
            await withTaskGroup(of: (String, Bool?).self) { group in
                var iterator = targets.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let source = iterator.next() else { return }
                    group.addTask {
                        (source.bookSourceUrl, await Self.checkSource(source))
                    }
                }
                for _ in 0..<min(24, targets.count) { addNext() }
                for await (url, ok) in group {
                    if let ok {
                        validation[url] = ok
                        SourceValidationStore.save(validation)
                        validateDone += 1
                        if !ok {
                            validateBad += 1
                            if disableInvalid, let source = repo.source(for: url) {
                                repo.setEnabled(false, for: source)
                            }
                        }
                    }
                    addNext()
                }
            }
            let stopped = Task.isCancelled
            isValidating = false
            validateTask = nil
            toast = stopped
                ? "已停止：检测 \(validateDone)/\(validateTotal)，不可用 \(validateBad)\(disableInvalid ? "（已禁用）" : "")，可删除已验证不可用"
                : "检测完成：可用 \(validateDone - validateBad)，不可用 \(validateBad)\(disableInvalid ? "（已禁用）" : "")"
        }
    }

    /// nil = 被停止取消，不标记，下次检测继续查
    private static func checkSource(_ source: BookSource) async -> Bool? {
        guard let searchUrl = source.searchUrl, !searchUrl.isEmpty else { return false }
        return await withTaskGroup(of: Bool?.self) { group in
            group.addTask {
                do {
                    let books = try await WebBook.search(source: source, key: "完美世界")
                    return !books.isEmpty
                } catch {
                    return Task.isCancelled ? nil : false
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 9_000_000_000)
                return Task.isCancelled ? nil : false
            }
            for await result in group {
                if Task.isCancelled {
                    group.cancelAll()
                    return nil
                }
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return Task.isCancelled ? nil : false
        }
    }

    // MARK: - 导入动作

    private func performImport() {
        if importTab == 1 {
            let result = repo.importFromText(importText)
            reportImport(result)
            return
        }
        isImporting = true
        Task {
            do {
                let result = try await repo.importFromURL(importURL)
                reportImport(result)
            } catch {
                toastIsError = true
                toast = "导入失败：\(error.localizedDescription)"
            }
            isImporting = false
        }
    }

    private func reportImport(_ result: ImportResult) {
        if result.total > 0 {
            toastIsError = false
            var text = "新增 \(result.added)，更新 \(result.updated)"
            if result.failed > 0 { text += "，失败 \(result.failed)" }
            toast = text
            showImport = false
            importURL = ""
            importText = ""
        } else {
            toastIsError = true
            toast = result.errors.first ?? "没有导入任何书源"
        }
    }

    private func exportFileURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("书源导出.json")
        try? repo.exportJSON().write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            // 安全作用域资源，必须成对开关
            let needsStop = url.startAccessingSecurityScopedResource()
            defer { if needsStop { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let text = Self.decodeText(data) else {
                toastIsError = true
                toast = "文件读取失败"
                return
            }
            reportImport(repo.importFromText(text))
        case let .failure(error):
            toastIsError = true
            toast = error.localizedDescription
        }
    }

    static func decodeText(_ data: Data) -> String? {
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        if let t = String(data: d, encoding: .utf8) { return t }
        if let t = String(data: d, encoding: .utf16) { return t }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: d, encoding: String.Encoding(rawValue: gb))
    }

    /// 导入随 App 打包的内置书源。
    /// 书源可用性取决于站点和规则的当前状态。
    private func importBuiltin() {
        guard let url = BanyePaths.bundle.url(forResource: "builtin_sources", withExtension: "json"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            toastIsError = true
            toast = "内置书源缺失"
            return
        }
        reportImport(repo.importFromText(text))
        showImport = false
    }
}

/// 预置书源仓库（公开可访问的社区维护地址）
struct PresetSource: Identifiable {
    let name: String
    let url: String
    let note: String
    var id: String { url }

    static let all: [PresetSource] = [
        .init(
            name: "XIU2 精品书源",
            url: "https://yuedu.xiu2.xyz/shuyuan",
            note: "社区维护的第三方书源集合"
        ),
        .init(
            name: "社区书源集合",
            url: "https://gitee.com/gekunfei/shuyuan/raw/master/shuyuan",
            note: "第三方维护，导入后可运行自检"
        )
    ]
}
