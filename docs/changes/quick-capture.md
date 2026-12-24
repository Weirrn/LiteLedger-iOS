# 快捷自动记账（Quick Capture）

状态：云端构建与 29 项单测通过，IPA 已传至手机，待真机与 LiveContainer 实机验收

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
- [x] macOS / GitHub Actions：`xcodegen generate`、`LiteLedgerTests` 全量单测（29 项全部通过，0 失败）与无签名 Release IPA 构建（[Actions 50258874774](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50258874774)）
- [ ] iPhone 真机与 LiveContainer 实机验收

## 当前交接

- 2026-12-18，基线 `ff062a1`，发布提交 `50bb75c`（经 `173f46f`、`5d4a070`、`80e6dab`、`50bb75c` 已推送至 `origin/main`）。
- **云端构建与单测实测**：在 `macos-15`（Xcode 26.3 + iOS 26 SDK）运行 [Actions 50258874774](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50258874774)，`xcodegen generate`、`LiteLedgerTests` 全部 29 项单元测试通过（含新增 `QuickCaptureTests` 12 项，0 失败），真机 Release 构建与无签名 IPA 打包成功。
- **IPA 产物与手机传输**：本地保存于 `ios/build/LiteLedger-50bb75c-unsigned.ipa`（4,768,530 字节，SHA-256 `6bfb36999b93475663b8129d6cd1317f332bc13e57cd968d8535859261261db9`，未纳入版本控制，已核验含主程序与 `LiteLedgerWidget.appex`）；已通过 USB 传入「“CK”的 iPhone」的 `LiveContainer`（`com.kdt.livecontainer.WJUADXLN7F`）与 `AltLoad`（`com.mirazbakis.altload.WJUADXLN7F`）`/Documents/LiteLedger-50bb75c-unsigned.ipa`，读回比对 SHA-256 完全一致。
- **下一步**：在手机打开 LiveContainer（或 AltLoad）导入安装 `LiteLedger-50bb75c-unsigned.ipa`，按 [test-cases.md](../features/quick-capture/test-cases.md) 与 [shortcuts-setup.md](../features/quick-capture/shortcuts-setup.md) 完成真机快捷指令、轻点背面、冷/热启动、主题与小屏验收。
