# 预算页卡片重构与视觉打磨

状态：源码已完成并通过本地静态检查，待 macOS / GitHub Actions 编译单测与真机验收

基线：`b7c7333`（2026-12-24）。本变更仅优化预算页卡片的视觉层次、信息可读性与借还入口展示，不改动 SwiftData 数据模型、计算口径、备份契约、App Group 快照及 `ios/project.yml`。

## 目标与范围

1. **月度总预算主卡（`BudgetAndLoansScreen.swift`）**：
   - 接入与首页明细卡同源的 `SummaryBackground()` 主题微光底与清晰三层结构，解决原卡片扁平、顶部按钮间距偏松、数据对照无底槽、预测信息被折叠遮挡的问题。
   - **第一层**：语义状态圆点 + 明确月份主标题（当月「本月剩余预算 / 本月已超支 / 本月预算已用完」，历史月「N月剩余预算 / N月已超支」）+ 右上角紧凑轻胶囊「调整」按钮；36pt `HeroAmountText` 大金额；金额下方展示轻胶囊节奏徽标（如 `日均可用 ¥xxx · 剩 X 天` 或超支占比预警）。
   - **第二层**：7.5pt 圆润进度条 + 时间进度刻度线，配套清晰的左右指标（语义色 `已用 X%` + 带竖杠图例的 `时间进度 Y%`）；下方采用与明细卡同款的极浅圆角底槽（`Color.primary.opacity(0.035)` + 细竖线）呈现 `本月净支出`（含退款时轻注）与 `月度总预算`。
   - **第三层**：仅当月未隐藏金额时呈现直出结论的月底预测折叠条（默认单行直出预计月底支出或预计超支额，展开查看日均推算与上月同期对比）。
   - **未设总预算态**：统一使用 `SummaryBackground()`，主指标展示净支出与一句轻引导文案，配合 `设置总预算` / `沿用上月` 双按钮。
2. **分类预算卡片**：
   - 分区头右侧展示已设项数与合计限额概览。
   - 每行右侧展示剩余/超出金额与紧随的紧凑百分比微胶囊（如 `72%` / `108%`），健康态克制用色、预警/超支态重点突出，进度条与底部 `已花 / 限额` 对齐更清爽。
3. **添加分类预算区**：
   - 保留高消费未设限优先推荐，行尾优化为 `已花 ¥xxx` + 轻量 `设预算` 淡色胶囊提示。
4. **底部「借还往来」入口卡**：
   - 增加语义圆形图标徽章与实时待收/待还汇总副标题（遵守 `privacyBlurEnabled` 隐私模糊），无待结清往来时展示清晰轻量文案。

## 规则与决策

- **计算口径与语义色不变**：严格沿用 `LedgerCalculator.computeMonthSummary`、`computeBudgetProgressForMonth`、`computeOfflineBudgetInsights` 与 `computeLoanSummary` 以及 `financeColors` 预算健康/预警/超支语义色。
- **隐私与无障碍**：全面遵循 `privacyBlurEnabled` 与 `dynamicTypeSize.isAccessibilitySize`（大字号时对照底槽自动降级竖排，金额等宽数字 `monospacedDigit()`）。
- **设计家族一致性**：与 [首页明细卡精修](ledger-detail-ui-polish.md) 共用 `SummaryBackground()`、36pt `HeroAmountText`、12pt 圆角极浅底槽与轻量微胶囊视觉语言。

## 实施清单

- [x] 重构 `BudgetAndLoansScreen.swift` 中的 `totalBudgetHeroCard`（已设/未设双态、三层结构、`SummaryBackground()`、直出结论的月底预测折叠条）
- [x] 打磨 `configuredCategoryRow` 与分类预算分区头汇总（百分比微胶囊、配色克制、退款标记、无障碍大字号降级）
- [x] 优化 `unconfiguredCategoryRow` 与底部「借还往来」实时摘要入口卡
- [x] Tree-sitter 静态语法校验（全仓库 79 个 Swift 文件 `ERRORS=0`）与 `git diff --check` 通过
- [ ] macOS / GitHub Actions 编译单测与真机验收

## 验收场景及实测

### 已完成（Windows 本地静态校验）
- Tree-sitter Swift 解析：`ios/` 下全部 79 个 Swift 文件 `has_error=False`（`TOTAL=79 ERRORS=0`）。
- `git diff --check -- ios/ docs/` 零空白与合并冲突错误。
- 说明：Windows 无 Xcode，需在 macOS / GitHub Actions 编译并运行 `LiteLedgerTests` 单元测试，装机后核验真机效果。

### 待实测（macOS 构建 + 真机）
- 月度总预算主卡：已设预算（健康 / 预警 / 超支 / 刚好用完）、未设预算（有上月配置 / 无上月配置）、含退款、当月 vs 历史月、隐私隐藏、5 套主题与浅/深色模式、无障碍大字号。
- 分类预算与借还入口卡：百分比微胶囊对齐、分区头合计限额、未设限「设预算」胶囊、借还待收/待还实时摘要与隐私隐藏。

## 当前交接

- 2026-12-24，基线 `b7c7333`（未提交，与云同步低频合包优化同在工作区）。
- 正式改动文件：`ios/LiteLedger/Features/Budget/BudgetAndLoansScreen.swift`、`docs/changes/budget-cards-ui-polish.md`、`docs/INDEX.md`。
- 已验证：全仓库 Tree-sitter Swift 解析 79/79 通过、`git diff --check` 通过。
- 下一步：由用户确认是否提交推送并触发 GitHub Actions 出包推机验收。
