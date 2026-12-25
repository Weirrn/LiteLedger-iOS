# 账单回收站与周期订阅管理升级

状态：全部源码与 8 项单元测试已完成并通过本地静态检查，待 macOS / GitHub Actions 编译单测与真机验收

基线：`1671e5c`（2026-12-25）。本变更涉及 `SwiftDataModels.swift`（新增字段与 `PendingRecurringRecord` 表）、Schema 升级热备保护（v2→v3）、Android Schema v4 JSON 备份扩展字段兼容、云同步协议 `SyncRecurringRulePayload` 向后兼容扩展、本地通知提醒调度（`UserNotifications`）以及回收站/周期订阅全新界面，按项目规范全程留痕。

## 目标与范围

1. **账单回收站（最近删除）**：
   - 利用现有软删除底座提供 30 天回收站暂存与到期自动清理。
   - 支持单笔/批量恢复（含退款关联原支出与借还余额安全恢复）与彻底删除/清空；开启云同步时彻底删除采用 `isPurgedFromTrash` 墓碑隔离，防止多设备同步复活已清空账单。
   - 入口置于「设置 → 账本管理」，且回收站非空时在首页明细右上角「···」菜单提供快捷入口。
2. **周期性账单与订阅管理升级**：
   - 扩展周期规则支持 **每周 / 每月 / 每季 / 每年**、支付渠道/资金来源、备注、暂停/恢复与规则编辑。
   - **自动生成待确认记录**：到期默认生成持久化 `PendingRecurringRecord`（按 `(ruleUid, periodKey)` 幂等防重，未确认不计入明细/预算/统计），支持一键确认、调额入账、跳过本期与批量全部确认；单条规则可单独切换为「到期自动入账」（替换原设置页全局开关）。
   - **首页轻提示横幅**：仅存在待确认周期账单时在首页明细月度总览卡下方展示轻量提示条，0 条时完全隐藏。
   - **扣费前提醒**：支持不提醒 / 当天 / 提前 1 天 / 提前 3 天 / 提前 7 天及自定义提醒时刻，采用 `UNUserNotificationCenter` 本地通知（按需请求权限，点击直达周期订阅页）+ App 内「近 7 天即将扣费」高亮双重兜底（兼容 LiveContainer 环境）。
   - **订阅成本与时间视图**：全新推入式二级页 `RecurringSubscriptionsView`，采用与首页明细卡、预算总览卡同源的 `SummaryBackground()` 三层视觉家族（折算月固定成本、全年预计成本、本月剩余待扣、分类占比分段条），提供「扣费时间轴」与「全部订阅」双视图切换。

## 已确认规则与决策（2026-12-25）

1. **到期入账方式（A1）**：默认生成「待确认记录」，单条规则可单独切换为「到期自动入账」，替代原设置页全局 `周期账单自动入账` 开关。
2. **首页待确认提示（A2）**：在首页明细月度卡下方展示轻提示横幅（仅存在待确认项时出现，0 条完全隐藏不占位）。
3. **回收站策略与入口（A3）**：默认保留 30 天后自动彻底清除；主入口位于「设置 → 账本管理」，有待清理记录时同步在首页「···」菜单展示快捷入口。
4. **向下兼容契约**：
   - SwiftData 全部新增属性带默认值，新增 `PendingRecurringRecord` 表，`SwiftDataMigrationGuard` 升级目标版本至 `3` 自动热备旧库。
   - Android Schema v4 JSON 备份保留全部既有字段，新增周期字段均为可选扩展键，旧备份导入自动回落为 `MONTHLY` + `CONFIRM`。
   - 云同步协议 `SyncRecurringRulePayload` 新增可选字段，旧版客户端安全忽略、新版客户端兼容解码旧批次。

## 实施清单

- [x] 扩展 `LedgerModels.swift`、`SwiftDataModels.swift`、`SyncSchemaModels.swift`（v3 热备）、`SyncProtocolModels.swift`、`BackupManager.swift`、`SyncRepository.swift`、`PreferencesStore.swift`
- [x] 新增 `Domain/RecurringScheduleEngine.swift`（周期日历推算、折算月/年成本、分类占比、时间轴分组）
- [x] 新增 `Data/RecurringReminderScheduler.swift`（`UserNotifications` 扣费前提醒调度与权限管理）
- [x] 扩展 `Data/LedgerStore.swift`（30 天回收站查询/恢复/彻底删除/到期自动清理、待确认周期记录生成/确认/调额/跳过/批量确认）
- [x] 新增 `Features/Settings/BillTrashView.swift`（回收站总览卡、倒计时胶囊、滑动与批量操作、详情预览）
- [x] 新增 `Features/Recurring/RecurringSubscriptionsView.swift`（固定支出总览卡、待确认操作区、扣费时间轴/全部订阅双视图、新建/编辑规则 Sheet）
- [x] 接入 `LedgerScreen.swift`、`CommonLedgerViews.swift`、`SettingsScreen.swift`、`RootTabView.swift`、`LiteLedgerApp.swift`、`LiteLedgerAppIntents.swift`、`CustomizationSheets.swift`、`SeedData.swift`
- [x] 新增 `ios/LiteLedgerTests/TrashAndRecurringTests.swift`（8 项单元测试）并完成 Tree-sitter 静态语法校验（84/84 `ERRORS=0`）与 `git diff --check`
- [ ] macOS / GitHub Actions 编译单测与真机验收

## 验收场景及实测

### 已完成（Windows 本地静态校验）
- Tree-sitter Swift 解析：`ios/` 下全部 84 个 Swift 文件（主应用 + 单元测试）`has_error=False`（`TOTAL=84 ERRORS=0`）。
- `git diff --check -- ios/ docs/` 零空白或合并冲突错误。
- Swift 6 与既有测试兼容审计：所有新增 `SwiftData` 属性带默认值、`PendingRecurringRecord` 通过 `supportsPendingRecurringTable` 兼容旧 4 表内存单测、`SyncRecurringRulePayload` 与 Schema v4 `RecurringRuleDTO` 全部新增字段可选向下兼容。
- 说明：Windows 环境无 Xcode，本轮新增 8 项单测与全量 Swift 6 严格并发编译尚待 macOS / GitHub Actions 验证。

### 待实测（macOS 构建 + 真机）
- 账单回收站：删除进回收站与撤销、30 天倒计时胶囊、右滑恢复/左滑彻底删除、批量多选恢复/清空、退款连带恢复原支出、借还归还恢复重算余额、云同步模式下彻底删除防多端复活、首页「···」菜单动态入口。
- 周期与订阅：每周/月/季/年规则创建与编辑、月末 31 日短月钳制、到期自动生成待确认记录、首页轻提示横幅出现与确认后自动消失、调额入账与跳过本期、扣费时间轴与月/年固定成本折算及分类分段条、本地通知按需授权与点击直达。

## 当前交接

- 2026-12-25，基线 `1671e5c`（未提交），全部源码、文档与单测已在本地工作区就绪。
- 新增文件：`Domain/RecurringScheduleEngine.swift`、`Data/RecurringReminderScheduler.swift`、`Features/Settings/BillTrashView.swift`、`Features/Recurring/RecurringSubscriptionsView.swift`、`ios/LiteLedgerTests/TrashAndRecurringTests.swift`、`docs/changes/trash-and-recurring-upgrade.md`。
- 修改文件：`LedgerModels.swift`、`SwiftDataModels.swift`、`SyncSchemaModels.swift`、`SyncProtocolModels.swift`、`SyncRepository.swift`、`BackupManager.swift`、`PreferencesStore.swift`、`LedgerStore.swift`、`SeedData.swift`、`CommonLedgerViews.swift`、`LedgerScreen.swift`、`SettingsScreen.swift`、`RootTabView.swift`、`LiteLedgerApp.swift`、`LiteLedgerAppIntents.swift`、`CustomizationSheets.swift`、`docs/INDEX.md`。
- 下一步：待用户确认后提交推送，在 GitHub Actions 跑通单测（含新增 8 项，共 76 项）或快速出包推至手机验收。
