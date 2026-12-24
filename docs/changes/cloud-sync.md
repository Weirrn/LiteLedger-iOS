# WebDAV 云同步与云备份

状态：iOS 端 Phase 0–5 全部源码与单元测试已通过 GitHub Actions（iOS 26 SDK / Swift 6）全量编译与 67/67 单测并产出无签名 IPA，待真机安装与坚果云实测验收

基线：`b7c7333`（2026-12-24）。本变更涉及 SwiftData 数据模型扩展、软删除机制、`LedgerStore` 写入收口、Keychain 凭证管理、WebDAV 同步引擎、独立云备份及设置页新增入口，按项目规范全程留痕。

## 目标与范围

- **核心目标**：为 LiteLedger 提供 Local-first、无自建后端、基于坚果云及通用标准 WebDAV 的多设备无感双向同步，以及独立于日常同步的云端历史备份与恢复能力。
- **架构路线**：采用 **状态型增量批次（Outbox）+ 不可变周期快照 + 代际（Epoch）整本恢复** 方案，全部云端同步文件写一次即不可变，彻底规避坚果云无 `LOCK` 与弱条件写并发覆盖风险，同时严控每 30 分钟 600 次请求频限、单目录 750 文件上限与免费版 1 GB/月上传流量。
- **详细协议规范**：见 [跨平台云同步与云备份协议规范 v1](../specs/cloud-sync-protocol-v1.md)。

## 已确认规则与决策（2026-12-24）

1. **加密策略**：默认先不加密，依靠 HTTPS 传输 + `LLSY` 二进制信封（Gzip + SHA-256 完整性校验）；协议头与 `space.json` 预留 `encryptionMode` / `Flags` / `KeyVer` 扩展位，未来可零破坏平滑升级端到端 AES-256-GCM 加密。
2. **服务端范围**：默认预设坚果云（`https://dav.jianguoyun.com/dav/`），同时在高级选项中开放自定义标准 WebDAV 服务器地址（如 Nextcloud、Alist、群晖 NAS 等）。
3. **票据照片同步**：默认关闭，安排在 Phase 5 作为可选开关交付（默认仅 Wi-Fi、同步压缩、详情页按需拉取）。
4. **冲突解决策略**：采用 HLC 混合逻辑时钟 + 分层确定性合并（借还 `remainingCents`/`status` 始终合并后重算；周期账单自动去重）；对于核心财务字段（金额/分类/类型）同改、删改并发冲突、重复导入外部账单与借还超额核销，保留双方完整快照进入待处理冲突队列，**由用户确认后广播收敛**。
5. **双端节奏**：优先完整做好 iOS 端同步闭环，协议保持严格平台无关 JSON 规范，便于后续 Android 端直接对接。
6. **兼容边界**：保留现有 Android/iOS 本地 Schema v4 JSON 备份导入导出 100% 兼容；不将任何 WebDAV 密码、AI API Key 或敏感凭据写入 `UserDefaults`、日志或备份文件；不依赖 iOS `BGTaskScheduler` 保障数据安全（兼容 LiveContainer 容器运行环境）。
7. **自动同步低频与省流策略（2026-12-24 修订）**：
   - 取消激进的「切回前台 30 秒拉取」与「记账后 8 秒立即同步」，改为**智能低频拉取 + 记账合包上传**：
     - 启动 / 切回前台冷却拉长至 **10 分钟（600 秒）**；仅距上次同步 ≥ 10 分钟（或存在未上传改动且距上次同步 ≥ 2 分钟）时才静默拉取。短时间切去微信/支付宝查账再回来零网络请求。
     - 记账/编辑/删除改动写入本地 Outbox 后不再立即发网，而是等待**安静满 2 分钟（120 秒，最长 5 分钟）**或在**切回后台时**将本次会话全部改动合并为 **1 个 `.llbin` 批次**一次性上传。
     - 断网恢复仅在存在待传改动或距上次同步 ≥ 10 分钟时补同步。
   - **流量与请求瘦身**：`SyncEngine` 设备心跳间隔从 10 分钟拉长至 **60 分钟**且日常推批次不再强制覆写心跳；按龄周期快照压缩门槛提升至 `ops >= 40`（且满 30 天），单次常规同步约 5–20 KB，月均流量控制在数 MB 内；设置页保持精简，不额外增加「仅 Wi-Fi 自动同步」开关。

## 分阶段实施清单

### Phase 0：协议定稿与坚果云实测准备
- [x] 完成现有 iOS 源码审计与 4 种同步技术方案量化对比
- [x] 定稿跨平台同步协议 v1（`docs/specs/cloud-sync-protocol-v1.md`）
- [x] 编写坚果云 / 通用 WebDAV 6 项能力验证探针脚本（`.work/webdav-probe.py`，未纳入版本控制）
- [ ] 可选：使用用户测试目录运行 `.work/webdav-probe.py` 记录真实服务端 HTTP 响应特征

### Phase 1：本地数据底座与 WebDAV / 信封基础层
- [x] `SwiftDataModels.swift` 新增带默认值的同步元字段与 `isSoftDeleted`、`receiptSha256`
- [x] 新增 `Sync/Models/SyncSchemaModels.swift`（`LedgerSchema`、`SyncStateRecord`、`SyncPendingChangeRecord`、`SyncRemoteFileCursorRecord`、`SyncConflictRecord`、`SwiftDataMigrationGuard`）
- [x] 新增 `Sync/Protocol/SyncProtocolModels.swift`（`HybridLogicalClock`、11 类实体协议模型与前向兼容解码、`SyncFileNaming`）
- [x] 新增 `Sync/Codec/SyncEnvelopeCodec.swift`（`LLSY` 二进制信封、RFC 1952 Gzip + SHA-256 校验与 `.llbak` 备份摘要头）
- [x] `LedgerStore.swift` 收口全部业务写入（含 `BackupManager` 写入收口）、消除 `try? modelContext.save()` 静默吞错、改造软删除与主键复活、原子追踪 Outbox、提供 `performRemoteSyncMutation` 防循环通道，并兼容旧 4 表内存单测 Schema
- [x] `PreferencesStore.swift` 增加 `onSyncableChange` 与 `performWithoutSyncNotification`；`ReceiptPhotoStore.swift` 增加 SHA-256 与同步压缩导出
- [x] `LiteLedgerApp.swift` 接入 `LedgerSchema.makeSchema(includeSync: true)` 与迁移前 SQLite 自动热备
- [x] `KeychainStore.swift` 扩展独立 `com.liteledger.ios.sync.keys` 服务与 `Data` 存取，隔离 WebDAV 凭据
- [x] 新增 `Sync/Storage/CloudStorageProvider.swift` 与 `WebDAVStorageProvider.swift`（串行 `actor` 限流守卫、坚果云预设与通用 WebDAV 支持、XML `multistatus` 解析）
- [x] 新增 `ios/LiteLedgerTests/CloudSyncFoundationTests.swift`（11 项单测覆盖 HLC/信封 Golden Vectors、Gzip 互操作、软删除/复活/Outbox 去重、防循环同步、BackupManager 收口、WebDAV XML 解析与 URL 安全）
- [x] `ios/project.yml` 已按目录通配引入 `LiteLedger` 与 `LiteLedgerTests`，确认无需修改配置（macOS 构建时需重新执行 `xcodegen generate` 以纳入新增 Swift 文件）

### Phase 2：最小安全同步闭环（手动触发）
- [x] 实现 `Sync/Engine/ConflictResolver.swift`（纯 `Sendable` 冲突引擎，覆盖 9 类冲突、借还衍生重算、周期自动去重与外部导入重复检测）
- [x] 实现 `Sync/Engine/SyncRepository.swift`（`@MainActor` 事务桥、历史 HLC 回填、Outbox 精确去重上传确认、Preferences 配置追踪、远端静默应用、冲突确认与本地安全备份）
- [x] 实现 `Sync/Engine/SyncEngine.swift`（`actor` 互斥锁、首次连接探测与三策略初始化、拉取 Epoch/Snapshot/Ops、分片串行推送与损坏文件防御）
- [x] 实现 `Features/Settings/CloudSyncSettingsView.swift`（`CloudSyncSetupSheet` 2 步连接向导，支持坚果云预设与自定义 WebDAV + 首次双边数据预览合并）并接入 `SettingsScreen.swift`
- [x] 新增 `ios/LiteLedgerTests/CloudSyncEngineTests.swift`（Mock WebDAV 双端离线并发、Golden Vector V3 借还重算、Golden Vector V4 金额冲突广播收敛、删改防误删、损坏批次防御与 Epoch 拦截测试）

### Phase 3：无感自动同步、快照压缩与冲突 UI
- [x] 实现 `Sync/Engine/SyncScheduler.swift`（启动延迟同步、前后台切换 30s 节流、8s 防抖与 30s 最长等待、`NWPathMonitor` 网络恢复监听、退后台短暂保活、指数退避与坚果云 30 分钟限流冷却）并接入 `LiteLedgerApp.swift` / `RootTabView.swift`
- [x] 在 `SyncEngine.swift` 实现周期不可变快照生成（`ops >= 120` 或超 30 天）、保留最近 2 份快照与安全延迟清理旧 `ops` 文件
- [x] 在 `CloudSyncSettingsView.swift` 实现 `SyncConflictResolutionView`（双版本对比与用户确认）及「已连接设备」列表展示

### Phase 4：独立云备份与 Epoch 安全恢复
- [x] 实现 `Sync/Backup/CloudBackupManager.swift`（`.llbak` 摘要头 + Schema v4 载荷、自动保留最近 7 份 + 近 6 个月月度快照清理、浏览备份明细、单笔恢复、合并恢复、整本恢复前本地安全备份与失败自动回滚）
- [x] 补齐 `SyncEngine.swift` / `SyncRepository.swift` / `SyncScheduler.swift` 的新代际发布（`publishNewEpochAfterFullRestore`）、他端 Epoch 拦截与安全切换（`adoptRemoteEpoch`，支持保留本机未同步新账）以及 Wi-Fi 自动每周云备份
- [x] 实现 `Features/Settings/CloudBackupListView.swift`（历史云备份列表、三模式恢复确认、单笔勾选搜索恢复 Sheet）并在 `CloudSyncSettingsView.swift` 接入他端 Epoch 切换横幅与云备份管理入口

### Phase 5：可选票据照片按需同步与端到端验收
- [x] 扩展 `LedgerModels.swift`（`TransactionSnapshot.receiptSha256`）与 `SyncRepository.swift` 票据元数据更新通道
- [x] 实现 `Sync/Attachment/SyncAttachmentService.swift`（内容寻址 `attachments/<prefix>/<sha256>.llbin`、`LLSY` SHA-256 校验、默认关闭、仅 Wi-Fi 限量上传与详情页按需拉取缓存）
- [x] 在 `CloudSyncSettingsView.swift` 开放「仅 Wi-Fi 同步票据照片」可选开关（默认关闭），并在 `TransactionDetailSheet.swift` / `RootTabView.swift` 实现远端票据照片按需下载卡片
- [x] 新增 `ios/LiteLedgerTests/CloudBackupAndAttachmentTests.swift`（覆盖单笔恢复与同步不复活未选项、整本恢复 Epoch 广播 + 他端切换保留未同步离线新账、票据照片开关默认关闭/上传幂等/按需下载与篡改拦截）
- [x] GitHub Actions（Run `51536560610`，`macos-15-intel` / iOS 26 SDK）`xcodegen generate`、Swift 6 严格并发编译、`LiteLedgerTests` 全量 67/67 单元测试与 Release 未签名 IPA 打包全部通过
- [ ] 独立坚果云沙盒目录真机验收（含 LiveContainer 与标准安装）

## 验收场景及实测

- **Phase 0–5 Windows 全量本地静态检查（已通过）**：
  - 全仓库 78 个 Swift 文件（主应用 + 单元测试）Tree-sitter 解析全部 `has_error=False`（`TOTAL=78 ERRORS=0`）。
  - `git diff --check -- ios/ docs/` 零空白或合并冲突错误。
  - Swift 6 严格并发人工审计：全库写入收口在 `LedgerStore`，`actor`（`WebDAVStorageProvider`/`SyncEngine`/`CloudBackupManager`/`SyncAttachmentService`）与 `@MainActor`（`SyncRepository`/`SyncScheduler`）之间仅传递 `Sendable` 值类型；后台保活与 `NWPathMonitor` 均严格主线程隔离。
  - 累计新增 21 项云同步与云备份单元测试（`CloudSyncFoundationTests` 11 项 + `CloudSyncEngineTests` 7 项 + `CloudBackupAndAttachmentTests` 3 项）。
  - 深度代码打磨：修复 `PreferencesStore` 配置实体缺失持久化 HLC 导致跨端被本地默认覆盖的问题；`CloudBackupManager.listBackups` 升级为 `Range: bytes=0-65551` 摘要头极速预览；`WebDAVStorageProvider.ensureDirectory` 增加 `PROPFIND Depth:0` 快速探测；`CloudSyncSetupSheet` 补齐键盘工具栏与同空间重连识别；移除垫付拆分重复提交。
- **GitHub Actions CI 构建与全量单测（已通过，Run `51536560610`，提交 `b7c7333`）**：
  - 环境：`macos-15-intel` + iOS 26 SDK + XcodeGen，耗时 20m1s。
  - 单元测试：`LiteLedgerTests.xctest` **67/67 全部通过，0 失败**（含 `CloudSyncFoundationTests` 14 项、`CloudSyncEngineTests` 7 项、`CloudBackupAndAttachmentTests` 3 项，以及既有 6 个测试集 43 项）。
  - 编译与出包：`Build Unsigned Release App (iphoneos)` 通过；未签名 IPA 已下载校验并存放于本地 `ios/build/LiteLedger-b7c7333-unsigned.ipa`（5,950,957 bytes，SHA-256 `7eb8585ac5eef5b3959a67289cc9986521bf1d274431f899f824af8dc8c600a0`，包含主程序 `LiteLedger` 与小组件 `LiteLedgerWidget.appex`）。
  - CI 暴露并修复的问题（提交 `0188246` / `109d099` / `b7c7333`）：修复 SwiftData `@Model` 自定义属性 `isDeleted` 与 `PersistentModel.isDeleted` 保留属性冲突（更名为 `isSoftDeleted` / `isTombstone`）、`SyncRepository` 本地 Outbox 清理边界、空新设备合并策略跳过空偏好广播及单测内存 `ModelContainer` 生命周期持有。
- **待验证（真机）**：连接真机推送 IPA 至 LiveContainer 后，在独立坚果云测试目录完成真实网络环境下的首次连接、双端并发同步、冲突确认、云备份与 Epoch 恢复、票据按需下载验收。

## 当前交接

- 2026-12-24，基线 `b7c7333`，已完成自动同步智能低频重构与流量瘦身（尚未提交）：
  - `SyncScheduler.swift`：新增 `SyncAutoCadencePolicy`（冷启动/切回前台 10 分钟冷却、有待传改动 2 分钟冷却、记账安静 2 分钟/最长 5 分钟合包、退后台立即打包单批次上传、冷启动防双触发、手动同步自动取消待发队列）。
  - `SyncEngine.swift`：心跳间隔拉长至 60 分钟且日常推批次不强制覆写心跳；按龄压缩门槛提升至 `ops >= 40`。
  - `CloudSyncSettingsView.swift`：更新自动同步文案并支持列表下拉刷新手动同步。
  - `CloudSyncEngineTests.swift`：新增 `testLowFrequencyCadencePolicyAndHeartbeatThrottle` 单元测试。
- 已验证：全仓库 79 个 Swift 文件 Tree-sitter 静态解析 `ERRORS=0`，`git diff --check` 通过；前序基线 `b7c7333` 在 GitHub Actions Run `51536560610` 67/67 单测通过。
- 未完成：本轮低频调度改动与预算页重构尚待提交后经 GitHub Actions 编译、跑满 68 项单测并出包真机验收。
- 下一步：等待用户确认是否提交推送并重新出包推至手机。
