import Foundation
import Security
import SwiftUI
import UIKit

/// GitHub 私有仓库备份管理器。
///
/// - OAuth 设备码登录（复用现有 OAuth App），token 只存 Keychain，绝不打日志。
/// - 备份写入用户自己账号下的私有仓库 `yuedu-backup` 的 `backup.json`，
///   走 Git Data API（blob → tree → commit → ref），文件超过 1MB 也能传。
/// - 还原从同一仓库拉 `backup.json` 原始内容，交给 `BackupManager.restore`。
/// - 可选自动备份：`startAutoCheck` 后立即检查一次，之后每 60 秒检查一次，
///   到达设定间隔就自动备份。
@MainActor
final class GitHubBackupManager: ObservableObject {
    static let shared = GitHubBackupManager()

    /// 备份仓库名（私有，位于用户自己的 GitHub 账号下）。
    static let backupRepoName = "yuedu-backup"
    /// 自动备份间隔可选项（小时）。
    static let autoIntervalOptions = [1, 3, 6, 12, 24]

    // MARK: - 对外状态（供设置页绑定）

    /// 是否已登录 GitHub（Keychain 里有 token 即视为已登录，启动时会再向 /user 校验）。
    @Published private(set) var isLoggedIn = false
    /// 当前登录的 GitHub 用户名，未登录或尚未校验完成时为 nil。
    @Published private(set) var username: String?
    /// 设备码登录进行中时要用户在浏览器输入的验证码，其余时间为 nil。
    @Published private(set) var pendingUserCode: String?
    /// 设备码登录进行中时要用户打开的验证页面，其余时间为 nil。
    @Published private(set) var pendingVerificationURL: URL?
    /// 登录 / 备份 / 还原任一操作进行中。
    @Published private(set) var isBusy = false
    /// 最近一次操作的结果或错误（中文），供 UI 直接展示，不静默失败。
    @Published private(set) var statusMessage = ""
    /// 上次成功备份时间，从未备份为 nil。
    @Published private(set) var lastBackupAt: Date? {
        didSet {
            if let lastBackupAt {
                UserDefaults.standard.set(lastBackupAt, forKey: Keys.lastBackupAt)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.lastBackupAt)
            }
        }
    }
    /// 是否开启自动备份（默认关）。
    @Published var autoBackupEnabled: Bool {
        didSet { UserDefaults.standard.set(autoBackupEnabled, forKey: Keys.autoBackup) }
    }
    /// 自动备份间隔（小时），只能取 `autoIntervalOptions` 之一，默认 1。
    @Published var autoIntervalHours: Int {
        didSet {
            let valid = Self.autoIntervalOptions.contains(autoIntervalHours) ? autoIntervalHours : 1
            if valid != autoIntervalHours { autoIntervalHours = valid }
            UserDefaults.standard.set(valid, forKey: Keys.autoIntervalHours)
        }
    }

    // MARK: - 常量与内部状态

    private enum Keys {
        static let lastBackupAt = "githubBackup.lastAt"
        static let autoBackup = "githubBackup.auto"
        static let autoIntervalHours = "githubBackup.intervalHours"
        static let pendingDeviceCode = "githubBackup.pendingDeviceCode"
        static let pendingUserCode = "githubBackup.pendingUserCode"
        static let pendingVerificationURI = "githubBackup.pendingVerificationURI"
        static let pendingExpiresAt = "githubBackup.pendingExpiresAt"
    }

    private static let clientID = "Ov23liteqFnWK9kZfn4O"
    private static let oauthScope = "repo read:user"
    private static let keychainService = "com.dlyuanfen.yuedu.github"
    private static let keychainAccount = "token"

    /// 内存中的 token；持久化只走 Keychain，任何情况下不输出到日志。
    private var token: String?
    private var loginTask: Task<Void, Never>?
    /// 只有用户在确认弹窗里明确点「取消登录」/退出才算取消（1.6.7）。
    /// 证据：状态文案「已取消 GitHub 登录」只在 loginCancelledByUser 为真时
    /// 出现，而该标记此前只有 cancelLogin()/logout() 会置真；牛哥没点取消
    /// 却出现该文案，说明 Form 里的取消按钮被点授权页连带触发了。
    private var loginCancelledByUser = false
    /// 登录任务代次：旧任务收尾不能清掉新恢复任务的状态（1.6.7）。
    private var loginGeneration = 0
    private var foregroundObserver: NSObjectProtocol?
    private var restoreLoginTask: Task<Void, Never>?
    private var autoCheckTask: Task<Void, Never>?
    /// 上次自动备份尝试时间：失败时避免每分钟重复上传，至少间隔 15 分钟再试。
    private var lastAutoAttemptAt: Date?

    private init() {
        let defaults = UserDefaults.standard
        lastBackupAt = defaults.object(forKey: Keys.lastBackupAt) as? Date
        autoBackupEnabled = defaults.bool(forKey: Keys.autoBackup)
        let savedInterval = defaults.integer(forKey: Keys.autoIntervalHours)
        autoIntervalHours = Self.autoIntervalOptions.contains(savedInterval) ? savedInterval : 1

        // 轮询由单例持有、与设置页生命周期解耦；回前台自动恢复（1.6.7）
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumePendingLoginIfNeeded() }
        }
        // 上次登录切到浏览器后应用被回收：验证码未过期就自动恢复轮询（1.6.4）
        if token == nil { resumePendingLoginIfNeeded() }
        // 启动恢复登录态：Keychain 有 token 就先视为已登录，再异步向 /user 校验用户名。
        if let saved = Self.loadTokenFromKeychain() {
            token = saved
            isLoggedIn = true
            statusMessage = "已登录 GitHub，正在校验登录状态…"
            restoreLoginTask = Task { await self.validateSavedLogin() }
        }
    }

    // MARK: - 登录 / 退出

    /// 开始 OAuth 设备码登录：拿到验证码后通过 `pendingUserCode` /
    /// `pendingVerificationURL` 暴露给 UI，同时在后台轮询等待用户授权。
    func startLogin() {
        if Self.loadPendingLogin() != nil {
            resumePendingLoginIfNeeded()
            return
        }
        guard loginTask == nil else { return }
        guard !isBusy else {
            statusMessage = "正在处理其他操作，请稍候再登录"
            return
        }
        guard !isLoggedIn else {
            statusMessage = username.map { "已登录 GitHub：\($0)" } ?? "已登录 GitHub"
            return
        }
        loginCancelledByUser = false
        loginGeneration += 1
        let generation = loginGeneration
        loginTask = Task { await self.performLogin(generation: generation) }
    }

    /// 取消进行中的设备码登录轮询。只允许确认弹窗明确调用（1.6.7）。
    func cancelLogin() {
        loginCancelledByUser = true
        loginGeneration += 1
        Self.clearPendingLogin()
        loginTask?.cancel()
        loginTask = nil
        isBusy = false
        pendingUserCode = nil
        pendingVerificationURL = nil
        statusMessage = "已取消 GitHub 登录"
    }

    /// 恢复未完成的设备码登录轮询（切浏览器授权回来/应用被回收后）。
    /// 视图消失、切后台、系统取消任务都不清 pending，未过期就恢复（1.6.7）。
    func resumePendingLoginIfNeeded() {
        guard !isLoggedIn, Self.loadTokenFromKeychain() == nil else { return }
        if let loginTask, !loginTask.isCancelled { return }
        loginTask = nil
        guard let pending = Self.loadPendingLogin() else { return }
        guard pending.expiresAt > Date() else {
            Self.clearPendingLogin()
            pendingUserCode = nil
            pendingVerificationURL = nil
            statusMessage = "验证码已过期，请重新登录"
            return
        }
        loginCancelledByUser = false
        loginGeneration += 1
        let generation = loginGeneration
        pendingUserCode = pending.userCode
        pendingVerificationURL = URL(string: pending.uri)
        statusMessage = "等待授权中，返回后自动继续（验证码：\(pending.userCode)）"
        loginTask = Task {
            await self.pollForToken(deviceCode: pending.deviceCode, userCode: pending.userCode,
                                    verificationURI: pending.uri, deadline: pending.expiresAt,
                                    interval: 5, generation: generation)
        }
    }

    private static func loadPendingLogin()
        -> (deviceCode: String, userCode: String, uri: String, expiresAt: Date)? {
        let defaults = UserDefaults.standard
        guard let deviceCode = defaults.string(forKey: Keys.pendingDeviceCode),
              let userCode = defaults.string(forKey: Keys.pendingUserCode),
              let uri = defaults.string(forKey: Keys.pendingVerificationURI),
              let expiresAt = defaults.object(forKey: Keys.pendingExpiresAt) as? Date else {
            return nil
        }
        return (deviceCode, userCode, uri, expiresAt)
    }

    private static func clearPendingLogin() {
        let defaults = UserDefaults.standard
        for key in [Keys.pendingDeviceCode, Keys.pendingUserCode,
                    Keys.pendingVerificationURI, Keys.pendingExpiresAt] {
            defaults.removeObject(forKey: key)
        }
    }

    /// 退出登录：删除 Keychain 中的 token。备份时间与自动备份设置保留。
    func logout() {
        loginCancelledByUser = true
        loginGeneration += 1
        Self.clearPendingLogin()
        loginTask?.cancel()
        loginTask = nil
        token = nil
        Self.deleteTokenFromKeychain()
        isLoggedIn = false
        username = nil
        pendingUserCode = nil
        pendingVerificationURL = nil
        statusMessage = "已退出 GitHub 登录"
    }

    private func performLogin(generation: Int) async {
        isBusy = true
        defer {
            // 旧代次任务收尾不能清新任务状态（1.6.7）
            if generation == loginGeneration {
                isBusy = false
                if loginCancelledByUser || Self.loadPendingLogin() == nil {
                    pendingUserCode = nil
                    pendingVerificationURL = nil
                }
                loginTask = nil
            }
        }
        do {
            statusMessage = "正在向 GitHub 申请登录验证码…"
            let (data, status) = try await postForm(
                "https://github.com/login/device/code",
                params: ["client_id": Self.clientID, "scope": Self.oauthScope]
            )
            let device = try decode(DeviceCodeResponse.self,
                                    from: try requireSuccess((data, status), action: "申请登录验证码"),
                                    action: "申请登录验证码")
            let deadline = Date().addingTimeInterval(TimeInterval(max(device.expiresIn, 60)))
            // 保存待授权状态：切到浏览器后即使应用被回收，回来也能恢复轮询（1.6.4）
            let defaults = UserDefaults.standard
            defaults.set(device.deviceCode, forKey: Keys.pendingDeviceCode)
            defaults.set(device.userCode, forKey: Keys.pendingUserCode)
            defaults.set(device.verificationURI, forKey: Keys.pendingVerificationURI)
            defaults.set(deadline, forKey: Keys.pendingExpiresAt)
            defaults.synchronize() // 1.6.6：切浏览器后应用可能被回收，先落盘再走
            await pollForToken(deviceCode: device.deviceCode, userCode: device.userCode,
                               verificationURI: device.verificationURI,
                               deadline: deadline, interval: max(device.interval, 1),
                               alreadyBusy: true, generation: generation)
        } catch {
            if loginCancelledByUser {
                statusMessage = "已取消 GitHub 登录"
            } else if error is CancellationError {
                // 1.6.6：系统中断（切浏览器）不是用户取消，待授权状态还在就自动恢复轮询
                statusMessage = "等待授权中，返回后自动继续"
                scheduleResumePendingLogin()
            } else if Self.loadPendingLogin() != nil {
                // 申请后任何中断都保留 pending 并恢复，不误报失败/取消（1.6.7）
                statusMessage = "等待授权中，返回后自动继续"
                scheduleResumePendingLogin()
            } else {
                statusMessage = Self.chineseMessage(for: error, fallback: "GitHub 登录失败")
            }
        }
    }

    /// 当前登录任务收尾（loginTask 清空）后恢复未过期授权轮询。
    private func scheduleResumePendingLogin(attempt: Int = 0) {
        // 旧任务可能还没收尾（loginTask 未清），重试几次确保恢复（1.6.7）
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.loginCancelledByUser,
                  Self.loadPendingLogin() != nil else { return }
            self.resumePendingLoginIfNeeded()
            if self.loginTask == nil, attempt < 5 {
                self.scheduleResumePendingLogin(attempt: attempt + 1)
            }
        }
    }

    /// 轮询等待用户在浏览器授权。切后台时系统会取消网络请求/睡眠，
    /// 那不是用户取消，到期前持续重试；只有点「取消登录」才停（1.6.4）。
    private func pollForToken(deviceCode: String, userCode: String,
                              verificationURI: String, deadline: Date,
                              interval startInterval: Int, alreadyBusy: Bool = false,
                              generation: Int) async {
        if !alreadyBusy {
            isBusy = true
            defer {
                if generation == loginGeneration {
                    isBusy = false
                    if loginCancelledByUser || Self.loadPendingLogin() == nil {
                        pendingUserCode = nil
                        pendingVerificationURL = nil
                    }
                    loginTask = nil
                }
            }
        }
        pendingUserCode = userCode
        pendingVerificationURL = URL(string: verificationURI)
        statusMessage = "等待授权中，返回后自动继续（验证码：\(userCode)）"
        var interval = startInterval
        do {
            while Date() < deadline {
                if loginCancelledByUser { throw CancellationError() }
                // 睡眠被系统中断（进后台）不算取消，醒来继续
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                if loginCancelledByUser { throw CancellationError() }
                // 切到浏览器授权时应用进后台，网络请求可能失败/被中断；
                // 单次失败不终止登录，到期前继续轮询（1.6.2）
                let tokenData: Data
                let tokenStatus: Int
                do {
                    (tokenData, tokenStatus) = try await postForm(
                    "https://github.com/login/oauth/access_token",
                    params: [
                        "client_id": Self.clientID,
                        "device_code": deviceCode,
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    ]
                    )
                } catch {
                    if loginCancelledByUser { throw CancellationError() }
                    statusMessage = "等待授权中，返回后自动继续"
                    continue
                }
                guard (200..<300).contains(tokenStatus) else {
                    statusMessage = "等待授权中，返回后自动继续"
                    continue
                }
                guard let result = try? decode(TokenResponse.self, from: tokenData,
                                               action: "GitHub 登录") else {
                    statusMessage = "等待授权中，返回后自动继续"
                    continue
                }
                if let accessToken = result.accessToken, !accessToken.isEmpty {
                    Self.clearPendingLogin()
                    token = accessToken
                    isLoggedIn = true
                    var saveWarning = ""
                    do {
                        try Self.saveTokenToKeychain(accessToken)
                    } catch {
                        saveWarning = "（凭据保存失败，重启应用后需重新登录）"
                    }
                    do {
                        let name = try await fetchUsername()
                        username = name
                        statusMessage = "GitHub 登录成功：\(name)\(saveWarning)"
                    } catch {
                        statusMessage = "GitHub 登录成功，但获取用户名失败，备份时将自动重试\(saveWarning)"
                    }
                    return
                }
                switch result.error {
                case "authorization_pending":
                    continue
                case "slow_down":
                    interval = max(result.interval ?? (interval + 5), interval + 5)
                    continue
                case "expired_token":
                    Self.clearPendingLogin()
                    statusMessage = "验证码已过期，请重新登录"
                    return
                case "access_denied":
                    Self.clearPendingLogin()
                    statusMessage = "GitHub 已拒绝授权，登录未完成"
                    return
                default:
                    // 未知/临时错误不终止、不清 pending，到期前继续轮询（1.6.7）
                    statusMessage = "等待授权中，返回后自动继续"
                    continue
                }
            }
            Self.clearPendingLogin()
            statusMessage = "验证码已过期，请重新登录"
        } catch {
            if loginCancelledByUser {
                statusMessage = "已取消 GitHub 登录"
            } else if Date() < deadline, Self.loadPendingLogin() != nil {
                // 系统取消/网络中断不算用户取消，保留 pending 自动恢复（1.6.7）
                statusMessage = "等待授权中，返回后自动继续"
                scheduleResumePendingLogin()
            } else {
                statusMessage = Self.chineseMessage(for: error, fallback: "GitHub 登录失败")
            }
        }
    }

    /// 启动时用保存的 token 向 /user 校验：401 说明已失效，清掉登录态；
    /// 网络类错误则保留登录态，等备份/还原时再重试获取用户名。
    private func validateSavedLogin() async {
        guard token != nil else { return }
        do {
            let name = try await fetchUsername()
            username = name
            isLoggedIn = true
            statusMessage = "已登录 GitHub：\(name)"
        } catch let error as GitHubError where error.statusCode == 401 {
            token = nil
            Self.deleteTokenFromKeychain()
            isLoggedIn = false
            username = nil
            statusMessage = "GitHub 登录已失效，请重新登录"
        } catch {
            statusMessage = "暂时无法校验 GitHub 登录状态：\(Self.chineseMessage(for: error, fallback: "网络异常"))"
        }
    }

    // MARK: - 备份

    /// 立即备份到 GitHub 私有仓库 `yuedu-backup` 的 `backup.json`。
    /// 结果与错误都写进 `statusMessage`。
    func backupNow(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) async {
        guard !isBusy else {
            statusMessage = "正在处理中，请稍候"
            return
        }
        isBusy = true
        defer { isBusy = false }
        if let restoreLoginTask { await restoreLoginTask.value }
        guard token != nil else {
            statusMessage = "尚未登录 GitHub，请先登录再备份"
            return
        }
        guard let backupData = BackupManager.makeBackup(shelf: shelf, sourceRepo: sourceRepo) else {
            statusMessage = "生成备份数据失败，未上传"
            return
        }
        do {
            let user = try await ensureUsername()
            try await ensureBackupRepo(username: user)
            // 合并不是覆盖：先下载 GitHub 上旧备份，与本机新备份合并
            // （书源/书籍/目录/书签取并集），只补新增，避免旧东西被弄没（1.6.4）
            var uploadData = backupData
            statusMessage = "正在检查 GitHub 上已有备份并合并…"
            if let oldData = try await downloadExistingBackup(username: user),
               let merged = BackupManager.mergeBackup(newData: backupData, oldData: oldData) {
                uploadData = merged
            }
            statusMessage = "正在上传备份到 GitHub 私有仓库 \(Self.backupRepoName)…"
            try await uploadBackup(uploadData, username: user)
            let now = Date()
            lastBackupAt = now
            statusMessage = "备份成功：\(Self.timestampText(now))（私有仓库 \(Self.backupRepoName)）"
        } catch {
            statusMessage = Self.chineseMessage(for: error, fallback: "备份失败")
        }
    }

    /// 确保私有备份仓库存在：不存在则创建；若同名仓库是公开的，拒绝写入以防数据外泄。
    private func ensureBackupRepo(username: String) async throws {
        let path = "/repos/\(Self.pathComponent(username))/\(Self.backupRepoName)"
        let (data, status) = try await api(path)
        if status == 200 {
            let repo = try decode(RepoResponse.self, from: data, action: "检查备份仓库")
            guard repo.isPrivate == true else {
                throw GitHubError(message: "仓库 \(Self.backupRepoName) 是公开仓库，为保护隐私已停止备份，请先在 GitHub 将其改为私有（或删除后重试）")
            }
            return
        }
        guard status == 404 else {
            throw GitHubError.http(status: status, data: data, action: "检查备份仓库")
        }
        statusMessage = "正在创建 GitHub 私有备份仓库 \(Self.backupRepoName)…"
        let (createData, createStatus) = try await api("/user/repos", method: "POST", jsonBody: [
            "name": Self.backupRepoName,
            "private": true,
            "auto_init": true,
            "description": "阅读备份（私有）",
        ])
        if (200..<300).contains(createStatus) { return }
        // 422 多半是仓库刚被创建（并发/重试）：再查一次，存在且私有即可继续。
        if createStatus == 422 {
            let (retryData, retryStatus) = try await api(path)
            if retryStatus == 200 {
                let repo = try decode(RepoResponse.self, from: retryData, action: "检查备份仓库")
                if repo.isPrivate == true { return }
                throw GitHubError(message: "仓库 \(Self.backupRepoName) 是公开仓库，为保护隐私已停止备份，请先在 GitHub 将其改为私有（或删除后重试）")
            }
        }
        throw GitHubError.http(status: createStatus, data: createData, action: "创建备份仓库")
    }

    /// Git Data API 上传：blob → 当前 main 的 commit/tree → 新 tree → 新 commit → 更新 ref。
    /// 仓库为空（无 main 分支）时改为无父提交并新建 ref。
    private func uploadBackup(_ backupData: Data, username: String) async throws {
        let base = "/repos/\(Self.pathComponent(username))/\(Self.backupRepoName)/git"

        let blobResult = try await api("\(base)/blobs", method: "POST", jsonBody: [
            "content": backupData.base64EncodedString(),
            "encoding": "base64",
        ])
        let blob = try decode(BlobResponse.self,
                              from: try requireSuccess(blobResult, action: "上传备份文件"),
                              action: "上传备份文件")

        var headSha: String?
        var baseTreeSha: String?
        let refResult = try await api("\(base)/ref/heads/main")
        if refResult.status == 200 {
            let ref = try decode(RefResponse.self, from: refResult.data, action: "读取备份仓库分支")
            headSha = ref.object.sha
            let commitResult = try await api("\(base)/commits/\(ref.object.sha)")
            let headCommit = try decode(CommitResponse.self,
                                        from: try requireSuccess(commitResult, action: "读取备份仓库提交"),
                                        action: "读取备份仓库提交")
            baseTreeSha = headCommit.tree?.sha
        } else if refResult.status != 404 {
            throw GitHubError.http(status: refResult.status, data: refResult.data, action: "读取备份仓库分支")
        }

        var treeBody: [String: Any] = [
            "tree": [[
                "path": "backup.json",
                "mode": "100644",
                "type": "blob",
                "sha": blob.sha,
            ]],
        ]
        if let baseTreeSha { treeBody["base_tree"] = baseTreeSha }
        let treeResult = try await api("\(base)/trees", method: "POST", jsonBody: treeBody)
        let tree = try decode(TreeResponse.self,
                              from: try requireSuccess(treeResult, action: "写入备份文件"),
                              action: "写入备份文件")

        let commitResult = try await api("\(base)/commits", method: "POST", jsonBody: [
            "message": "阅读备份 \(Self.timestampText(Date()))",
            "tree": tree.sha,
            "parents": headSha.map { [$0] } ?? [],
        ])
        let commit = try decode(CommitResponse.self,
                                from: try requireSuccess(commitResult, action: "提交备份"),
                                action: "提交备份")

        if headSha != nil {
            let updateResult = try await api("\(base)/refs/heads/main", method: "PATCH", jsonBody: [
                "sha": commit.sha,
            ])
            _ = try requireSuccess(updateResult, action: "更新备份分支")
        } else {
            let createResult = try await api("\(base)/refs", method: "POST", jsonBody: [
                "ref": "refs/heads/main",
                "sha": commit.sha,
            ])
            _ = try requireSuccess(createResult, action: "创建备份分支")
        }
    }

    /// 下载已有 backup.json（没有返回 nil），供合并备份用。
    private func downloadExistingBackup(username: String) async throws -> Data? {
        let path = "/repos/\(Self.pathComponent(username))/\(Self.backupRepoName)/contents/backup.json"
        let (data, status) = try await api(path, accept: "application/vnd.github.raw+json")
        if status == 404 { return nil }
        _ = try requireSuccess((data, status), action: "下载已有备份")
        return data.isEmpty ? nil : data
    }

    // MARK: - 还原

    /// 从 GitHub 私有仓库拉取 `backup.json` 并还原。
    /// 成功返回 `BackupManager.restore` 的摘要；失败返回 nil，原因在 `statusMessage`。
    func restoreNow(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) async -> String? {
        guard !isBusy else {
            statusMessage = "正在处理中，请稍候"
            return nil
        }
        isBusy = true
        defer { isBusy = false }
        if let restoreLoginTask { await restoreLoginTask.value }
        guard token != nil else {
            statusMessage = "尚未登录 GitHub，请先登录再还原"
            return nil
        }
        do {
            let user = try await ensureUsername()
            statusMessage = "正在从 GitHub 私有仓库下载备份…"
            let path = "/repos/\(Self.pathComponent(user))/\(Self.backupRepoName)/contents/backup.json"
            let (data, status) = try await api(path, accept: "application/vnd.github.raw+json")
            if status == 404 {
                statusMessage = "GitHub 私有仓库中还没有备份，请先备份一次"
                return nil
            }
            _ = try requireSuccess((data, status), action: "下载备份")
            guard !data.isEmpty else {
                statusMessage = "下载到的备份文件为空，无法还原"
                return nil
            }
            guard let summary = BackupManager.restore(data, shelf: shelf, sourceRepo: sourceRepo) else {
                statusMessage = "还原失败：备份文件格式不正确或已损坏"
                return nil
            }
            statusMessage = "还原成功：\(summary)"
            return summary
        } catch {
            statusMessage = Self.chineseMessage(for: error, fallback: "还原失败")
            return nil
        }
    }

    // MARK: - 自动备份

    /// 启动自动备份检查：立即检查一次，之后每 60 秒检查一次。
    /// 已登录且开启自动备份、且距上次成功备份已达设定间隔（或从未备份）时自动备份。
    /// 重复调用不会重复起任务。
    func startAutoCheck(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) {
        guard autoCheckTask == nil else { return }
        autoCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkAutoBackup(shelf: shelf, sourceRepo: sourceRepo)
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    /// 停止自动备份检查。
    func stopAutoCheck() {
        autoCheckTask?.cancel()
        autoCheckTask = nil
    }

    private func checkAutoBackup(shelf: BookshelfRepository, sourceRepo: BookSourceRepository) async {
        if let restoreLoginTask { await restoreLoginTask.value }
        guard isLoggedIn, autoBackupEnabled, !isBusy else { return }
        let now = Date()
        if let lastBackupAt,
           now.timeIntervalSince(lastBackupAt) < TimeInterval(autoIntervalHours) * 3600 {
            return
        }
        // 失败重试节流：上次尝试（含失败）后 15 分钟内不重复上传。
        if let lastAutoAttemptAt, now.timeIntervalSince(lastAutoAttemptAt) < 15 * 60 {
            return
        }
        lastAutoAttemptAt = now
        await backupNow(shelf: shelf, sourceRepo: sourceRepo)
    }

    // MARK: - GitHub API 基础层

    /// 拿到当前用户名：已有缓存直接用，否则向 /user 查询并缓存。
    private func ensureUsername() async throws -> String {
        if let username, !username.isEmpty { return username }
        let name = try await fetchUsername()
        username = name
        isLoggedIn = true
        return name
    }

    private func fetchUsername() async throws -> String {
        let result = try await api("/user")
        let user = try decode(UserResponse.self,
                              from: try requireSuccess(result, action: "获取 GitHub 用户信息"),
                              action: "获取 GitHub 用户信息")
        return user.login
    }

    /// 调用 api.github.com，统一带鉴权与版本头。只对网络层错误抛错，
    /// HTTP 状态码原样返回，交给调用方按语义处理（如 404 建仓库）。
    private func api(_ path: String,
                     method: String = "GET",
                     jsonBody: [String: Any]? = nil,
                     accept: String = "application/vnd.github+json") async throws -> (data: Data, status: Int) {
        guard let token, !token.isEmpty else {
            throw GitHubError(message: "尚未登录 GitHub，请先登录")
        }
        guard let url = URL(string: "https://api.github.com\(path)") else {
            throw GitHubError(message: "GitHub 请求地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("yuedu-backup", forHTTPHeaderField: "User-Agent")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }
        return try await perform(request)
    }

    /// OAuth 设备码端点是表单编码，不是 JSON。
    private func postForm(_ urlString: String, params: [String: String]) async throws -> (data: Data, status: Int) {
        guard let url = URL(string: urlString) else {
            throw GitHubError(message: "GitHub 登录地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("yuedu-backup", forHTTPHeaderField: "User-Agent")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = params
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
            .data(using: .utf8)
        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (data, status)
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            throw GitHubError(message: Self.chineseMessage(for: error))
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            throw GitHubError(message: "网络请求失败：\(error.localizedDescription)")
        }
    }

    /// 非 2xx 转成中文错误（附带 GitHub 返回的 message 便于排查）。
    private func requireSuccess(_ result: (data: Data, status: Int), action: String) throws -> Data {
        guard (200..<300).contains(result.status) else {
            throw GitHubError.http(status: result.status, data: result.data, action: action)
        }
        return result.data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, action: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError(message: "\(action)失败：GitHub 返回数据解析失败")
        }
    }

    // MARK: - Keychain（只存 token）

    private static func saveTokenToKeychain(_ token: String) throws {
        deleteTokenFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(token.utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw GitHubError(message: "保存 GitHub 登录凭据失败（Keychain 错误 \(status)）")
        }
    }

    private static func loadTokenFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    private static func deleteTokenFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - 小工具

    private static func pathComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func timestampText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }

    private static func chineseMessage(for error: Error, fallback: String) -> String {
        if let githubError = error as? GitHubError { return githubError.message }
        if let urlError = error as? URLError { return chineseMessage(for: urlError) }
        return "\(fallback)：\(error.localizedDescription)"
    }

    private static func chineseMessage(for error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet:
            return "网络请求失败：当前无网络连接"
        case .timedOut:
            return "网络请求失败：请求超时，请稍后重试"
        case .networkConnectionLost:
            return "网络请求失败：网络连接已中断"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "网络请求失败：无法连接 GitHub，请检查网络或代理"
        case .secureConnectionFailed:
            return "网络请求失败：与 GitHub 的安全连接失败"
        default:
            return "网络请求失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 错误与响应模型

private struct GitHubError: Error {
    let message: String
    var statusCode: Int?

    init(message: String, statusCode: Int? = nil) {
        self.message = message
        self.statusCode = statusCode
    }

    /// 把 HTTP 状态码转成中文说明，附带 GitHub 返回的 message（如有）。
    static func http(status: Int, data: Data, action: String) -> GitHubError {
        let serverMessage = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
        let suffix = serverMessage.map { "（GitHub：\($0)）" } ?? ""
        switch status {
        case 401:
            return GitHubError(message: "GitHub 登录已失效，请重新登录", statusCode: status)
        case 403:
            return GitHubError(message: "\(action)失败：GitHub 拒绝了请求（权限不足或触发限流），请稍后再试\(suffix)", statusCode: status)
        case 404:
            return GitHubError(message: "\(action)失败：未找到相关内容（404）\(suffix)", statusCode: status)
        case 422:
            return GitHubError(message: "\(action)失败：GitHub 拒绝了提交的数据（422）\(suffix)", statusCode: status)
        default:
            return GitHubError(message: "\(action)失败（HTTP \(status)）\(suffix)", statusCode: status)
        }
    }
}

private struct DeviceCodeResponse: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct TokenResponse: Decodable {
    let accessToken: String?
    let error: String?
    let errorDescription: String?
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case error
        case errorDescription = "error_description"
        case interval
    }
}

private struct UserResponse: Decodable {
    let login: String
}

private struct RepoResponse: Decodable {
    let isPrivate: Bool?

    enum CodingKeys: String, CodingKey {
        case isPrivate = "private"
    }
}

private struct BlobResponse: Decodable {
    let sha: String
}

private struct TreeResponse: Decodable {
    let sha: String
}

private struct RefResponse: Decodable {
    struct ObjectRef: Decodable {
        let sha: String
    }
    let object: ObjectRef
}

private struct CommitResponse: Decodable {
    struct TreeRef: Decodable {
        let sha: String
    }
    let sha: String
    let tree: TreeRef?
}
