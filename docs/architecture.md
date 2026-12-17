# 架构说明

## Target 与工程边界

工程由 [project.yml](../ios/project.yml) 通过 XcodeGen 生成，最低支持 iOS 18.0（iPhone 设备族），使用 Swift 6 与完整严格并发检查（`SWIFT_STRICT_CONCURRENCY: complete`），包含 3 个 Target：

| Target | Bundle ID | 职责 |
| --- | --- | --- |
| `LiteLedger` | `com.liteledger.ios` | 主应用，内嵌 `LiteLedgerWidget` |
| `LiteLedgerWidget` | `com.liteledger.ios.widget` | 预算小组件扩展，复用 `Formatters.swift` 与 `WidgetSnapshotStore.swift` |
| `LiteLedgerTests` | `com.liteledger.ios.tests` | 单元测试（宿主为 `LiteLedger.app`） |

主应用与小组件共享 App Group：`group.com.liteledger.ios`。

## 目录与模块职责

- `ios/LiteLedger/App/`：应用入口（`LiteLedgerApp.swift`）、主标签导航（`RootTabView.swift`）及 `AppIntents/`（快捷指令与操作按钮入口）。
- `ios/LiteLedger/Core/`：通用基础设施，含金额/日期格式化（`Formatting/`）、Keychain 凭据存储（`Security/KeychainStore.swift`）和五套主题配色（`Theme/`）。
- `ios/LiteLedger/Domain/`：纯领域模型（`LedgerModels.swift`）与核心账本/预算/统计计算逻辑（`LedgerCalculator.swift`）。
- `ios/LiteLedger/Data/`：持久化与导入导出层，包括 SwiftData 模型（`SwiftDataModels.swift`）、账本主存储（`LedgerStore.swift`）、Schema v4 JSON 备份恢复（`BackupManager.swift`）、CSV 导出（`CsvExporter.swift`）、外部账单解析导入（`BillImport/`，含 `XlsxReader`）、票据图片存储、偏好设置与小组件快照（`WidgetSnapshotStore.swift`）。
- `ios/LiteLedger/Features/`：SwiftUI 页面与交互组件：
  - `Ledger/`：账单明细与月度概览
  - `Budget/`：预算与借还管理
  - `Analytics/`：分周期统计图表与排行
  - `Settings/`：设置与隐私/主题配置
  - `Sheets/`：记账录入、详情、识图、导入、AI 配置及自定义表单
  - `Components/`：金额输入、公共控件与扩展字段组件
- `ios/LiteLedger/Recognition/`：票据识别管线，含 Apple Vision 本地中文 OCR（`OCR/`）、规则解析/分类/去重/隐私脱敏/校验（`Parser/`）、OpenAI 兼容接口客户端与配置（`AI/`）及统一编排（`Orchestrator/`）。
- `ios/LiteLedger/Resources/`：`Assets.xcassets`、`Info.plist` 与 entitlements。
- `ios/LiteLedgerWidget/`：主屏与锁屏预算小组件实现（`BudgetWidget.swift`）。
- `ios/LiteLedgerTests/`：核心单元测试，覆盖账本统计计算（`LedgerCalculatorTests.swift`）、撤销恢复（`LedgerUndoTests.swift`）、票据解析（`BillParserTests.swift`）与外部账单导入（`ExternalBillImportTests.swift`）。

## 关键契约与不变量

- **备份兼容**：JSON 备份需维持与 Android 端 LiteLedger Schema v4 的兼容性。
- **跨进程共享**：主应用与小组件通过 `group.com.liteledger.ios` 与 `WidgetSnapshotStore.swift` 同步摘要，内存测试账本应避免污染小组件快照。
- **系统兼容**：在 iOS 26 SDK 下支持原生玻璃控件，同时保留 iOS 18 回退、主题及隐藏金额隐私模式。
- **凭据安全**：云端 AI API Key 仅存放在 Keychain（`KeychainStore.swift`），不写入明文配置、文档或日志。
