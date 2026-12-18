# 快捷自动记账（Quick Capture）

状态：源码与单元测试已完成并通过本地静态检查，待 macOS / GitHub Actions 构建单测与真机验收

## 目标与范围

实现支付后「轻点背面 / 快捷指令截屏 → 本地 OCR → 深链接/剪贴板/App Intent 拉起轻记 → 紧凑型 Bottom Sheet 确认面板 → 人工确认入账」完整闭环，同时兼容 **LiveContainer 容器运行** 与 **常规独立安装**。

详细专题规范与配置手册见：
- [需求规格](../features/quick-capture/requirements.md)
- [技术设计](../features/quick-capture/design.md)
- [实施任务](../features/quick-capture/tasks.md)
- [测试用例矩阵](../features/quick-capture/test-cases.md)
- [快捷指令配置手册](../features/quick-capture/shortcuts-setup.md)

## 规则与重要决策

- **零静默入账**：所有外部入口仅生成内存候选草稿并拉起 `QuickCaptureConfirmSheet`，确认前绝不写入 SwiftData，不影响明细/预算/统计与 Widget 快照。
- **LiveContainer 协议基于官方源码核查**：主路径采用 `livecontainer://livecontainer-launch?bundle-name=...&open-url=<URL_ENCODED_BASE64(liteledger://capture?...)>`（兼容冷/热/前台与切应用，要求 Base64 无换行）；备用路径采用剪贴板 + iOS 16+ 原生 `PasteButton`（零静默读剪贴板）；独立安装版提供参数化 `CapturePaymentTextIntent`。
- **零数据库迁移与备份兼容**：不修改 `SwiftDataModels.swift` 的 4 张表；商户分类规则（`MerchantCategoryRule`）以 Codable JSON 存在 `PreferencesStore`；正式入账沿用 `TransactionSource.ocr`，维持 Android Schema v4 JSON 备份 100% 兼容。
- **交易单号隐私与去重**：解析后立即转为带支付平台前缀的 SHA-256 截断指纹（`txh:`）写入 `externalDedupKey`，不落库明文单号，不向日志打印 OCR 原文/单号/卡号/API Key。
- **不破坏已有布局**：保持既有 `FloatingLedgerBottomBar` 与设置页整体分组，不新增第二套完整记账表单（「编辑更多信息」复用 `RecordEntrySheet`）。

## 实施清单

- [x] 建立专题文档五件套与本变更留痕，并登记至 `docs/INDEX.md`
- [x] 实现 `CaptureModels`、`CaptureRouter`、`CaptureCoordinator`
- [x] 实现 `TextNormalizer`、`MerchantCategoryMatcher` 并升级 `BillParser`、`DuplicateBillDetector`、`RecognitionOrchestrator`、`OpenAICompatibleClient`、`PreferencesStore`
- [x] 实现 `QuickCaptureConfirmSheet` 并接入 `RootTabView`、`RecordEntrySheet`、`ReceiptScanSheet`、`LiteLedgerAppIntents`
- [x] 实现 `QuickCaptureSettingsView` 并更新 `SettingsScreen`
- [x] 编写 `QuickCaptureTests.swift` 并完成 Windows 静态语法（62 个 Swift 文件，0 错误）与敏感日志/并发审计
- [ ] macOS / GitHub Actions：`xcodegen generate`、`LiteLedgerTests` 全量单测与无签名 Release IPA 构建
- [ ] iPhone 真机与 LiveContainer 实机验收

## 当前交接

- 2026-12-18，Git 基线 `ff062a1`（所有改动保留在本地工作区，未自动提交或推送）。
- **相关文件**：
  - 新增源码：`Recognition/Capture/{CaptureModels,CaptureRouter,CaptureCoordinator}.swift`、`Recognition/Parser/{TextNormalizer,MerchantCategoryMatcher}.swift`、`Features/Sheets/QuickCaptureConfirmSheet.swift`、`Features/Settings/QuickCaptureSettingsView.swift`、`LiteLedgerTests/QuickCaptureTests.swift`
  - 修改源码：`App/RootTabView.swift`、`App/AppIntents/LiteLedgerAppIntents.swift`、`Data/PreferencesStore.swift`、`Features/Settings/SettingsScreen.swift`、`Features/Sheets/{RecordEntrySheet,ReceiptScanSheet}.swift`、`Recognition/Models/RecognitionModels.swift`、`Recognition/Orchestrator/RecognitionOrchestrator.swift`、`Recognition/Parser/{BillParser,DuplicateBillDetector}.swift`、`Recognition/AI/OpenAICompatibleClient.swift`
  - 新增/更新文档：`docs/features/quick-capture/*.md`、`docs/changes/quick-capture.md`、`docs/INDEX.md`
- **已验证结果**：Windows 本地 Tree-sitter Swift 全量解析 62 个 `.swift` 文件 0 语法错误；`git diff --check` 通过；人工复查 Swift 6 严格并发隔离与敏感日志（无 OCR 原文/单号/卡号/API Key 日志输出）；SwiftData 4 张表与 Android Schema v4 备份格式零改动。
- **未完成项**：Windows 环境无 Xcode / `xcodegen` / iOS 真机，尚未执行 Swift 6 实际编译、`LiteLedgerTests` 模拟器单测执行、以及 LiveContainer / 真机轻点背面验收。
- **下一步**：提交或推送到 GitHub 触发 `.github/workflows/ios-build.yml`（或在 macOS 本地执行 `cd ios && xcodegen generate` 并运行 `xcodebuild test`），拿到无签名 Release IPA 后在真机与 LiveContainer 中按 `docs/features/quick-capture/test-cases.md` 完成实机验收。
