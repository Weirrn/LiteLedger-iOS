# 快捷自动记账实施任务清单（Tasks）

## 第一阶段：架构调研与 LiveContainer 可行性验证

- [x] 阅读现有文档（`docs/INDEX.md`、`architecture.md`、`development.md`、`changes/ios-native-ui.md`）与工程配置（`ios/project.yml`）
- [x] 盘点现有识别管线、数据模型、备份契约、记账表单与设置页代码
- [x] 核查 `LiveContainer/LiveContainer` 官方仓库最新源码，验证 `livecontainer-launch`、`open-url`、Base64 解码陷阱与 App Intents 限制
- [x] 产出实现计划并获得用户实施确认

## 第二阶段：Spec 文档建立

- [x] 建立 `docs/features/quick-capture/requirements.md`
- [x] 建立 `docs/features/quick-capture/design.md`
- [x] 建立 `docs/features/quick-capture/tasks.md`
- [x] 建立 `docs/features/quick-capture/test-cases.md`
- [x] 建立 `docs/features/quick-capture/shortcuts-setup.md`
- [x] 建立 `docs/changes/quick-capture.md` 并更新 `docs/INDEX.md`

## 第三阶段：核心模块实现

- [x] 新增 `CaptureModels.swift`、`CaptureRouter.swift`、`CaptureCoordinator.swift`
- [x] 新增 `TextNormalizer.swift` 与 `MerchantCategoryMatcher.swift`
- [x] 升级 `RecognitionModels.swift`、`BillParser.swift`、`DuplicateBillDetector.swift`、`RecognitionOrchestrator.swift`、`OpenAICompatibleClient.swift`
- [x] 扩展 `PreferencesStore.swift`（商户分类规则持久化与 Launch URL 助手配置）
- [x] 新增 `QuickCaptureConfirmSheet.swift`，扩展 `RecordEntrySheet.swift` 与 `ReceiptScanSheet.swift`
- [x] 接入 `RootTabView.swift`、`LiteLedgerAppIntents.swift`
- [x] 新增 `QuickCaptureSettingsView.swift` 并更新 `SettingsScreen.swift`

## 第四阶段：单元测试与静态验证

- [x] 新增 `ios/LiteLedgerTests/QuickCaptureTests.swift` 覆盖全部核心解析、分类、去重、URL 安全、防重与并发场景
- [x] Windows 本地 Tree-sitter Swift 全量语法检查（62 个 Swift 文件，0 语法错误）、`git diff --check`、Swift 6 并发与敏感日志审计
- [x] 更新任务状态与 `docs/changes/quick-capture.md` 当前交接（明确区分已完成与待 macOS/真机验证项）
- [x] macOS / GitHub Actions：`xcodegen generate` + `LiteLedgerTests` 全部 29 项通过（0 失败）+ 无签名 Release IPA 打包与 USB 传机（Run `50258874774` / `50bb75c`）
- [ ] iPhone 真机与 LiveContainer 实测验收（待设备环境执行）
