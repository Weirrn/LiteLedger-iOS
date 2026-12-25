# 借还往来位置重构与卡片体验打磨

状态：源码与 3 项单元测试已完成并通过本地静态检查，待 macOS / GitHub Actions 编译单测与真机验收

基线：`1671e5c`（2026-12-25，工作区含待提交的账单回收站与周期订阅升级）。本变更不修改 SwiftData 模型结构、Schema v4 JSON 备份契约与云同步协议，仅扩展领域计算器、`LedgerStore` 往来编辑/结清/安全删除方法及预算 Tab 的借还界面体验。

## 目标与范围

1. **信息架构落位（已确认决策 A1 — 方案 A）**：
   - 将 `预算` Tab 升级为顶部双分段「预算 | 借还」（有未结清借还时在分段标签轻标笔数如 `借还 · 2`）。
   - 切至「预算」时移除底部重复的「借还往来」入口行，页面纯粹聚焦月度预算；切至「借还」时顶栏自动隐藏月份切换器，改为「借还往来」标题（滚动收缩时显示净往来摘要）+ `+ 记借还` 与隐私眼睛按钮，消除跨月台账与月度筛选的心智冲突。
   - 保留「设置 → 账本管理 → 借还往来」、「记一笔 → 借还 / 垫付拆分」与 `liteledger://loans` 全部既有入口。
2. **借还页面视觉与交互全面打磨（已确认决策 A2）**：
   - **三层 Hero 总览卡（`SummaryBackground()`）**：主角大号展示净往来余额（`净待收` / `净待还` / `往来已结清`）+ 逾期/3 天内到期预警微胶囊 + 右上角 `+ 记借还` 轻胶囊 + 极浅圆角双列底槽（`待收总额 · N 笔` | `待还总额 · M 笔`）。
   - **状态筛选与「按人汇总」双视角**：提供 `待结清`（默认）/ `待收回` / `待归还` / `已结清` 轻胶囊筛选，支持一键切换「按笔 / 按人」视图（按往来对象自动轧差净额并可展开逐笔核销）。
   - **精致借还卡片**：对象首字语义圆徽章、修复旧版已结清与待收回标签冲突缺陷、补全 `dueAt` 约定还款日与逾期/倒计时微胶囊、5.5pt 柔和还款进度条、`垫付` 来源微标、轻量化「记一笔还款」与「一键结清」操作条、折叠式分笔核销明细（保留左滑撤销单笔还款）。
   - **编辑与安全删除闭环**：支持编辑对方称呼、约定还款日与备注（同步更新关联初始流水称呼并触发云同步 Outbox）；无核销记录的借还支持安全删除并进入账单回收站。

## 规则与决策

- **数据与兼容零破坏**：完全复用现有 `LoanRecord`（已有 `dueAt`、`linkedExpenseUid`、`remainingCents`、`status`），不新增表或迁移版本，100% 兼容云同步与 Schema v4 备份。
- **统计口径不变**：借出/垫付、收回、借入与归还继续独立记账，不计入日常消费统计与月度预算。
- **设计家族一致**：与首页明细卡、预算总览卡、周期订阅卡共用 `SummaryBackground()`、36pt `HeroAmountText`、12pt 圆角极浅底槽与语义微胶囊，全面遵循 `privacyBlurEnabled` 与无障碍动态字体。

## 实施清单

- [x] 新增 `Domain/LoanDashboardCalculator.swift`（净往来、逾期/到期紧迫度、按人轧差汇总与还款进度纯函数引擎）
- [x] 扩展 `Data/LedgerStore.swift`（`updateLoanMetadata`、`settleLoanFully`、`deleteLoanSafely`）
- [x] 新增 `Features/Budget/LoansLedgerViews.swift`（借还 Hero 总览卡、筛选与按人/按笔切换、精致卡片、编辑 Sheet 与精修还款 Sheet）
- [x] 重构 `Features/Budget/BudgetAndLoansScreen.swift`（顶部双分段 `预算 | 借还`、自适应顶栏切换、移除旧底部入口与旧 `loanSections`）
- [x] 新增 `ios/LiteLedgerTests/LoanDashboardTests.swift`（3 项单测）并完成 Tree-sitter 静态校验（87/87 `ERRORS=0`）与 `git diff --check`
- [ ] macOS / GitHub Actions 编译单测与真机验收

## 验收场景及实测

### 已完成（Windows 本地静态校验）
- Tree-sitter Swift 解析：`ios/` 下全部 87 个 Swift 文件（主应用 + 单元测试）`has_error=False`（`TOTAL=87 ERRORS=0`）。
- `git diff --check -- ios/ docs/` 零空白与合并冲突错误。
- 说明：Windows 环境无 Xcode，本轮改动及新增 3 项单测尚待 macOS / GitHub Actions 编译与执行验证。

### 待实测（macOS 构建 + 真机）
- 预算 Tab 顶部双分段切换：预算态保留月份切换且底部无重复借还行；借还态顶栏切为「借还往来」+ `+ 记借还` 与隐私切换，滚动收缩呈现净往来微胶囊。
- 借还总览卡、状态筛选胶囊、按笔/按人轧差汇总、约定还款日与逾期徽标、还款进度条、记一笔还款/一键结清、折叠式核销明细与左滑撤销、编辑往来信息及安全删除入回收站。

## 当前交接

- 2026-12-25，基线 `1671e5c`（未提交，与账单回收站、周期订阅升级共同位于本地工作区，按用户指示暂不出包）。
- 本轮正式变更：`Domain/LoanDashboardCalculator.swift`、`Features/Budget/LoansLedgerViews.swift`、`Features/Budget/BudgetAndLoansScreen.swift`、`Data/LedgerStore.swift`、`ios/LiteLedgerTests/LoanDashboardTests.swift`、`docs/changes/loans-redesign.md`、`docs/INDEX.md`。
- 下一步：待用户确认是否继续优化其他模块，或统一提交推送并触发 GitHub Actions 出包推机验收。
