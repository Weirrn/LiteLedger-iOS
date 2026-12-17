# LiteLedger-iOS（轻记）协作规则

使用简体中文。本项目是面向 iPhone（iOS 18.0+，Xcode 26 / iOS 26 SDK 编译）的原生记账应用，采用 Swift 6（严格并发检查）+ SwiftUI + SwiftData + Vision OCR + Swift Charts + WidgetKit + App Intents，通过 XcodeGen 管理工程，使用 Git 进行版本控制。

## 阅读与边界

- 先读 [知识地图](docs/INDEX.md)，按任务查阅 [架构说明](docs/architecture.md)、[开发与验证](docs/development.md) 及相关变更记录。
- 涉及工程配置或增删源文件时同步维护 `ios/project.yml` 并重新执行 `xcodegen generate`；Windows 环境仅能做静态检查，编译与 `LiteLedgerTests` 单元测试需在 macOS 或 `.github/workflows/ios-build.yml` 中验证。
- 数据模型（`SwiftDataModels.swift`）、Android 端 Schema v4 JSON 备份格式（`BackupManager.swift`）、App Group（`group.com.liteledger.ios`）共享快照、权限声明（`Info.plist` / `*.entitlements`）及 Keychain 存储属于重要变更，改动无论大小都需在 `docs/changes/<主题>.md` 中留痕，并避免破坏现有兼容契约。
- 保留现有改动，不直接编辑 `.git` 元数据，不自动提交、推送、部署或执行迁移脚本。不要记录或输出 API Key、证书密码等敏感值。

## 开发与恢复

- 明确的小改直接验证。数据模型、备份契约、共享快照、权限与 CI 流程等重要改动无论大小都按项目要求留痕。
- 功能开发先查已有规范。需求未明时先澄清关键决策，需求清楚时先形成方案。实施前在 `docs/changes/<主题>.md` 写一份 Spec，含状态、目标与范围、规则与决策、实施清单、验收场景及实测、当前交接。遵守用户的讨论、审阅或实施授权。
- 每完成一阶段、决策变化、验证失败、受阻或准备换窗时更新同一份文档。覆盖当前交接，写明基线、相关文件、已验证结果、未完成项和下一步。
- 继续时排除已完成任务，按主题定位，多项不明时询问。核对实际工作区、版本差异和未跟踪文件，先核实差异再继续。
- 按预期行为验收，未验证不可标为通过。验收后把生效规则与重要决策合并到已有文档，必要时新增 `docs/specs/<功能>.md`，更新 [知识地图](docs/INDEX.md) 并标记任务已完成。无需另建计划、交接、归档或总结。

## 文件管理

正式测试（`ios/LiteLedgerTests/`）、文档（`docs/`）和工程文件沿用已有目录。临时文件放 `.work/`（已加入 `.gitignore`），活动需求和审计记录单独保留。按需建目录，删除前先说明并取得确认。结束时汇报正式变更、保留的临时文件和建议清理项。
