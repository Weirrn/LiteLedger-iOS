# 快捷指令截屏与文件夹自动记账（Auto Accounting）

状态：源码、UI 闭环与 14 项单元测试已完成并通过 Windows 静态检查，待 macOS / GitHub Actions `xcodegen generate`、编译单测及 iPhone 真机 / LiveContainer 实机验收

基线：`main`（2026-12-25）。本功能在完整保留既有「即时快捷记账（`QuickCaptureConfirmSheet`）」的前提下，新增「轻点背面截屏存文件夹 → 打开轻记自动扫描 → 后台低并发智能识别 → 统一批量确认入账 → 原始截图关联与到期自动清理」闭环，同时兼容 **LiveContainer 容器运行** 与 **常规独立安装**。

---

## 一、目标与范围

- **无打断采集**：用户在微信、支付宝、银行等应用付款成功后轻点 iPhone 背面两下，系统快捷指令自动截屏并按时间+唯一标识命名保存至「文件」App 指定文件夹，轻震动反馈；**全程不打开轻记、不切换应用、不污染系统照片图库、不依赖剪贴板或 URL Scheme**。
- **后台扫描与低并发识别**：下次冷启动、回到前台、首次授权目录、点击「立即扫描」或在待处理面板刷新时自动扫描新增截图；在后台线程以最多 2 并发执行 ImageIO 低内存解码 + Apple Vision 中文 OCR + 布局感知解析 + 智能分类 + 两层去重，绝不阻塞主界面。
- **人工确认与零静默入账**：所有待确认数据保存在设备本地独立持久化队列中，确认前绝不写入正式 `TransactionRecord`，不影响首页统计、预算、Widget 或云同步；识别完成后统一弹出原生 SwiftUI Sheet（不抢占其他弹窗），支持多笔统一确认、单笔编辑、查看/放大原图、忽略、重新识别与「稍后处理」。
- **原始截图凭证与保留策略**：确认入账后安全复制截图至应用托管存储（复用 `ReceiptPhotoStore`，采用 `auto_voucher_` 前缀隔离本机，不上传 WebDAV）；在账单详情支持缩略图、双指缩放原图、单笔设为永久保留、主动移除凭证及清理状态提示；支持配置保留时间（入账后立即清理 / 7 天默认 / 30 天 / 90 天 / 永久保留），到期仅删除截图不影响正式账单。

---

## 二、Phase 1：文件夹访问方案技术可行性验证

### 2.1 iOS 沙盒与安全作用域书签方案

| 评估维度 | 最终实现方案 | 验证与状态 |
| --- | --- | --- |
| 目录选择 | SwiftUI `.fileImporter(isPresented:allowedContentTypes: [.folder], allowsMultipleSelection: false)`（底层 `UIDocumentPickerViewController`） | 代码已完成；支持「我的 iPhone」与「iCloud 云盘」任意自定义目录，无需新增 `Info.plist` 权限（待真机实测） |
| 安全作用域书签 | 在 `startAccessingSecurityScopedResource()` 激活期间使用 iOS SDK 支持的 `url.bookmarkData(options: .minimalBookmark, ...)` 持久化至 `Application Support/LiteLedgerAutoAccounting/folder.bookmark` 与 `UserDefaults`；恢复使用 `URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)` | 已规避 macOS 专属的 `.withSecurityScope` / `.withoutUI` 编译错误；每次访问严格成对 `start/stopAccessingSecurityScopedResource()`（待真机实测） |
| 书签陈旧与失效恢复 | `isStale == true` 自动刷新书签；目录移动、删除、权限拒绝或书签失效时切换为 `.folderMissing` / `.accessDenied` / `.authorizationExpired`，不崩溃、不丢失已暂存的待处理任务，并提示重新授权 | 已通过 Mock 单测覆盖；真机实测待验证 |
| 外部文件读写/移动/删除 | 全部外部列举、读取、移动到 `<授权目录>/已处理/`、清理删除均通过 `NSFileCoordinator` 协调，且在移动/删除前强制核验当前文件 SHA-256 与任务记录一致 | 已实现并单测覆盖；iCloud Drive 与本地目录真实写权限待真机实测 |
| iCloud 未下载文件 | 检测 `.ubiquitousItemDownloadingStatusKey == .notDownloaded` 或 `.icloud` 占位文件时触发 `startDownloadingUbiquitousItem(at:)` 并延后处理，不阻塞主线程 | 代码已完成（待真机 iCloud Drive 实测） |

### 2.2 推荐目录结构与自定义能力

- 允许用户自由选择「我的 iPhone」或「iCloud 云盘」中的任意文件夹，不硬编码容器绝对路径。
- 推荐结构：`我的 iPhone/轻记/待识别/` 或 `iCloud 云盘/轻记/待识别/`。
- 当用户选择「移至『已处理』子目录」策略时，应用在同一授权目录内自动维护 `<授权目录>/已处理/`（免二次授权），扫描器自动跳过子目录。

### 2.3 LiveContainer 兼容性与降级方案

- **已知潜在限制（待真机实测确认）**：
  1. 在 LiveContainer 中，安全作用域书签绑定宿主进程身份；切换 LiveContainer 实例（如 LiveContainer / LiveContainer2）、重签变更 Team ID 或部分容器重启后，已保存的本地目录书签可能失效。
  2. 宿主容器的 `Info.plist` 独立于客体 IPA，故不依赖 `UIFileSharingEnabled` 暴露应用内部 `Documents`。
- **以文件夹为基础的降级替代方案（绝不擅自改相册）**：
  1. 检测到书签失效后，在首页横幅与设置页提供一键「重新授权文件夹」，授权后立即续扫，已暂存任务不丢失。
  2. 支持直接授权「iCloud 云盘」文件夹。
  3. 设置页提供 **「手动选择目录一次性扫描」** 入口：无需依赖跨重启书签持久化，点选文件夹即可完成当次扫描入队与后台识别。

---

## 三、关键规则与架构决策

1. **零数据库迁移与协议零破坏**：
   - 识别队列、内容指纹索引、配置项与凭证生命周期记录存储于本机 `Application Support/LiteLedgerAutoAccounting/auto_accounting_state.json`（原子写入）与 `StagingImages/`。
   - **未修改 `SwiftDataModels.swift`、`BackupManager.swift`（Android Schema v4 JSON）、`SyncProtocolModels.swift`（WebDAV v1 协议）及 `WidgetSnapshotStore.swift`**。
2. **原始截图隐私与 WebDAV 隔离**：
   - 自动记账交易凭证复用 `ReceiptPhotoStore` 存于 `Documents/Receipts/`，使用独立前缀 `auto_voucher_<uuid>.jpg`。
   - `LedgerStore` 与 `SyncRepository` 识别 `auto_voucher_` 后不生成 `receiptSha256` 且跳过 WebDAV 附件上传，保障原始支付截图默认仅保存本机。
   - 默认纯本地 Apple Vision OCR + 本地规则，未开启 AI 时零联网；开启 AI 时沿用 `RecognitionOrchestrator` 脱敏文本优先管线（`allowVisionUpload: false`）。
3. **布局感知金额识别与时间回退**：
   - `BillParser` 新增同行左右键值合并与基于 Vision `OcrBoundingBox`（字框高度比、居中/上半屏位置、支付成功锚点距离、排除同行及邻近的优惠/原价/余额/积分/红包/卡尾号/单号）的主金额显著度评分。
   - 交易时间严格按 **截图明确时间 → 文件名采集时间 → 可信文件创建时间** 回退，绝不将应用打开时间直接当作历史截图默认时间；回退时间标注 `TransactionTimeSource` 并在确认页提示核对。
4. **两层去重**：
   - 图片层：流式 64 KB 分块计算 SHA-256（独立于文件名，支持重命名/复制去重）。
   - 交易层：`BatchDuplicateDetector` 同时比对正式账本（兼容导入微信/支付宝账单的 `txid:` 与商家别名）、当前识别批次内其他截图、待确认队列；同金额但单号不同的连续真实消费不被误判；疑似重复默认不选中，支持查看已有账单。
5. **安全清理与撤销闭环**：
   - 保留期限选项：入账后立即清理 / 7 天（默认） / 30 天 / 90 天 / 永久保留；单笔账单详情支持「永久保留此凭证」与「移除交易凭证」。
   - 外部文件处理由用户显式授权选择（保留外部原图 [默认] / 移至「已处理」子目录 / 复制到轻记后清理外部原图），所有移动/删除前强制核验当前文件 SHA-256，绝不删除未确认/识别失败/保存失败或目录内无关文件。
   - 批量确认复用 `LedgerStore` Toast 撤销机制（扩展 `.removeBatch`），撤销后自动把凭证还原回暂存区并将任务恢复至待确认状态。

---

## 四、实施清单

- [x] Phase 0：检查 Git 工作区、阅读知识地图与既有模块、创建本 Spec
- [x] Phase 1：升级 `VisionOcrEngine`（ImageIO 低内存解码）、`BillParser`（边界框布局金额识别、同行键值合并、银行关键词与时间回退链）、`RecognitionOrchestrator`（自动记账脱敏入口）、`ReceiptPhotoStore`（`auto_voucher_` 本机隔离）、`LedgerStore`（批量撤销与静默解绑本地凭证）、`SyncRepository`（屏蔽自动截屏上传 WebDAV）、`TransactionExtraFields`（`FullScreenReceiptViewer` 双指缩放与双击放大）
- [x] Phase 2：实现 `AutoAccountingModels.swift`、`FolderBookmarkManager.swift`、`ScreenshotFileScanner.swift`
- [x] Phase 3：实现 `AutoAccountingTaskStore.swift`、`BatchDuplicateDetector.swift`、`VoucherLifecycleManager.swift`、`AutoAccountingCoordinator.swift`
- [x] Phase 4：实现 `AutoAccountingProgressBanner.swift`、`AutoAccountingBatchConfirmSheet.swift`、`AutoAccountingTaskEditSheet.swift`、`AutoAccountingSettingsView.swift`（含快捷指令教程、识别历史与常见问题）
- [x] Phase 5：接入 `LiteLedgerApp.swift`、`RootTabView.swift`、`LedgerScreen.swift`、`SettingsScreen.swift`、`TransactionDetailSheet.swift`
- [x] Phase 6：编写 `ios/LiteLedgerTests/AutoAccountingTests.swift`（14 个测试方法覆盖 18 项场景）并完成 Windows 全量静态词法、并发安全、符号跨文件引用与 `git diff --check` 核查
- [x] Phase 7：确认 `ios/project.yml` 目录通配已自动纳入全部新增文件，并同步更新 `docs/INDEX.md` 与 `docs/architecture.md`
- [ ] macOS / GitHub Actions：`xcodegen generate`、Swift 6 严格并发编译、`LiteLedgerTests` 全量单元测试与无签名 Release IPA 打包
- [ ] iPhone 真机与 LiveContainer 10 项核心场景实机验收

---

## 五、验收场景及实测状态

### 已完成的本地静态检查（Windows，2026-12-25）

- 编写 `.work/static_audit.py` 对全部 26 个新增与改动 Swift 文件完成词法/括号/字符串/多行注释完整性检查、禁止 API 检查（确认未使用 macOS 专属 `.withSecurityScope` / `.withoutUI`）与敏感日志检查：`26/26 OK, failures=0`。
- 全仓库 99 个 Swift 文件跨文件引用与枚举完备性检查（`CaptureEntrySource`、`ToastUndoMessage.Undo`、`RecognizedTransactionDraft`、`TransactionDetailSheet`、`SettingsScreen`、`RootTabView`）：0 缺失分支或签名不匹配。
- `git diff --check -- ios/ docs/` 通过（无尾随空白或冲突标记，仅 Windows CRLF 换行提示）。
- 核对 `ios/project.yml`：`LiteLedger` 与 `LiteLedgerTests` 均采用目录通配引入，无需改动 `project.yml`，在 macOS / CI 重新执行 `xcodegen generate` 即可自动纳入全部 12 个新增 Swift 文件。

### 尚未执行的编译、单测与真机验收

- **编译与单元测试（待执行）**：Windows 环境无 Xcode / iOS SDK，尚未执行 `xcodegen generate`、Swift 6 编译及 `LiteLedgerTests`（含新增 `AutoAccountingTests` 14 项用例）。
- **真机验收清单（10 项核心场景，均待真机实测）**：
  1. 微信付款后轻点背面两下截屏保存且不跳转轻记，打开轻记自动识别并弹出确认面板，确认后账单与截图正确关联。
  2. 连续积累 10 张支付截图后打开轻记，首页流畅可操作、后台进度条识别完成并统一弹出批量确认面板，支持编辑与一次性确认。
  3. 同一笔支付保存两张截图（相同内容或二次截屏），不得未经提示重复入账；疑似重复默认不选并可查看已有账单。
  4. 点击「稍后处理」后强杀重启应用，首页保留「N 笔待入账」入口，重开面板无需重新 OCR。
  5. 含实付金额、原价、优惠金额与账户余额的截图优先识别真实实付金额。
  6. 截图保留期到期或手动清理后仅删除图片，正式账单与统计/预算/Widget 不受影响，详情页展示已清理状态。
  7. 识别目录被移动/删除或书签失效后应用正常启动、提示重新授权且不丢失已有待处理记录。
  8. 关闭 AI、断开网络（飞行模式）下完成纯本地 OCR 识别与确认入账。
  9. 分别验证 LiveContainer 与常规独立安装下的冷启动、热启动、前后台切换、快捷指令写入与一次性导入兜底。
  10. 验证既有即时快捷记账、手动记账、账单导入、JSON 备份恢复、WebDAV 云同步（确认自动截屏不上传）及 Widget 无回归。

---

## 六、当前交接

- 2026-12-25，基线 `main`（工作区全部为未提交改动，按协作规范未自动 commit/push）：
  - **新增正式源码（12 个文件）**：
    - `ios/LiteLedger/AutoAccounting/`：`AutoAccountingModels.swift`、`FolderBookmarkManager.swift`、`ScreenshotFileScanner.swift`、`AutoAccountingTaskStore.swift`、`BatchDuplicateDetector.swift`、`VoucherLifecycleManager.swift`、`AutoAccountingCoordinator.swift`
    - `ios/LiteLedger/Features/AutoAccounting/`：`AutoAccountingProgressBanner.swift`、`AutoAccountingBatchConfirmSheet.swift`、`AutoAccountingTaskEditSheet.swift`、`AutoAccountingSettingsView.swift`
    - `ios/LiteLedgerTests/AutoAccountingTests.swift`
  - **修改正式源码（14 个文件）**：`LiteLedgerApp.swift`、`RootTabView.swift`、`LedgerScreen.swift`、`SettingsScreen.swift`、`TransactionDetailSheet.swift`、`TransactionExtraFields.swift`、`ReceiptPhotoStore.swift`、`LedgerStore.swift`、`SyncRepository.swift`、`CaptureModels.swift`、`RecognitionModels.swift`、`VisionOcrEngine.swift`、`BillParser.swift`、`RecognitionOrchestrator.swift`
  - **更新文档（3 个文件）**：`docs/changes/auto-accounting.md`、`docs/INDEX.md`、`docs/architecture.md`
  - **临时文件**：`.work/static_audit.py`（已加入 `.gitignore`，审阅后可删除）
- **下一步**：在 macOS 或推送至 GitHub Actions（`.github/workflows/ios-build.yml`）执行 `xcodegen generate`、Swift 6 编译、`LiteLedgerTests` 全量单元测试并打包 IPA，随后在 iPhone 真机及 LiveContainer 环境下逐项完成 10 项核心验收场景。
