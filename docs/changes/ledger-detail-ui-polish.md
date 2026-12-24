# 首页明细卡、账单详情与编辑录入界面精修

状态：源码已完成并通过本地静态检查，待 macOS / GitHub Actions 构建单测与真机验收（决策：1.A 合并支付行 / 2.A 编辑页折叠分类图标网格 / 3.同步打磨记一笔）

基线：`94f4dd3`（2026-12-24）。本轮聚焦高频核心界面的信息层级、字段排序与视觉打磨，不修改 SwiftData 模型、Android Schema v4 JSON 备份契约、App Group 共享快照、Keychain、权限声明及 `ios/project.yml`（无增删源文件）。

## 目标与范围

1. **首页明细月度总览卡（`LedgerScreen.swift`）**：
   - 让用户第一眼明确识别核心指标为当月/该月净支出，避免与退款信息混在同一标题行造成阅读负担。
   - 用清晰的三层视觉结构（核心净支出 → 收入/收支差额轻底槽对照 → 紧凑预算状态条）降低首屏认知密度。
2. **账单详情页（`TransactionDetailSheet.swift`）**：
   - 按查账核对直觉重排字段：商家（或借还对象）→ 交易内容 → 分类 → 时间 → 支付方式（渠道与资金来源合并为一行），次要区为备注与标签、票据附件、退款、删除。
   - 合并「统一商家」与「商家」展示（存在别名时在商家行下方以小字次色展示原名）；移除与顶部头卡重复的「记录来源」行。
   - 「添加退款」按钮去掉括号内解释文案（原「添加退款（抵减净支出并释放预算）」），分区标题精简为「退款」。
3. **账单编辑页（`TransactionDetailSheet.swift`）**：
   - 字段顺序与详情页 1:1 对齐；顶部增加分类徽章实时联动的大号金额区。
   - 分类选择器升级为单行可展开的彩色图标网格（默认收起，显示当前分类图标与名称，点击就地展开与「记一笔」一致的图标网格）。
   - 表单行左侧统一 `22pt` 图标对齐轴；商家行补齐「最近商家」快捷菜单；资金来源优先推荐当前支付方式下最近用过的账户；统一去除参差的「（可选）」标注；有修改时点取消增加放弃编辑确认；键盘焦点顺序与新布局一致。
4. **记一笔新建页（`RecordEntrySheet.swift`）与公共表单组件（`TransactionExtraFields.swift`）**：
   - 与编辑页统一视觉语言、图标对齐轴、金额头区反馈及字段节奏，共享可复用的紧凑分类图标网格组件与优化后的标签胶囊密度。

## 规则与决策

- **语义色与隐私口径不变**：继续严格遵循 `financeColors`（支出/收入/退款/借还/预算三态）、5 套主题强调色、`privacyBlurEnabled` 隐藏金额模式及现有 `MonthSummaryMetrics` 计算口径。
- **首页月度卡三层规则**：
  - 第一层：主标识（当月显示「本月净支出」，非当月显示「N月净支出」）+ 右上角隐私眼睛按钮；大号 `HeroAmountText`（36pt）；当月存在退款且未隐藏金额时，在大金额下方展示一枚极轻青绿微胶囊（`↩ 已抵扣退款 ¥xxx`），无退款时不占高度。
  - 第二层：极浅圆角底槽 + 中间细竖线分隔两列展示「收入」与「收支差额」（大字号自动降级竖排，保留「收支差额」既有规范文案）。
  - 第三层：细分隔线下方保持紧凑预算入口（已设预算展示剩余/超支额、已用百分比与圆角进度条；未设预算展示单行「设置本月预算」轻入口，点击热区维持 `>= 44pt`）。
- **详情页支付方式合并规则（决策 1.A）**：
  - `paymentMethod` 与 `fundingSource` 均非空且不相等时，单行展示 `支付方式：渠道 · 资金来源`；仅一项非空（或两者同名）时展示该项；均为空时不渲染该行。
- **编辑页分类折叠网格规则（决策 2.A）**：
  - 支出/收入编辑态默认以单行呈现当前选中分类（彩色小徽章 + 分类名 + 展开指示箭头），点击就地展开可复用彩色图标网格（含「更多/收起」），选中后自动高亮并更新顶部金额区分类徽章。
- **公共组件兼容规则**：
  - `FundingSourceField` 保持现有调用签名兼容（不破坏 `BillImportSheet`、`QuickCaptureConfirmSheet`、`ReceiptScanSheet`）；新增可选视觉参数均带默认值。

## 实施清单

- [x] 优化 `TransactionExtraFields.swift`：收紧 `TagSelectionSectionContent` 标签胶囊垂直间距、优化 `FundingSourceField` 行内紧凑度并新增可复用 `CategoryIconGridPicker` 组件
- [x] 重构 `LedgerScreen.swift` 中的 `monthHeroCard` 三层视觉层级与主题微光背景
- [x] 重构 `TransactionDetailSheet.swift` 查看态（头卡、字段重排、别名副行、支付合并行、去重来源、精简退款文案）与编辑态（对齐排序、折叠分类网格、图标对齐轴、最近商家菜单、放弃修改确认）
- [x] 同步打磨 `RecordEntrySheet.swift` 金额头区、胶囊快捷条、图标对齐与复用 `CategoryIconGridPicker`
- [x] 使用 `.work/swift-check` Tree-sitter 解析所有 4 个改动 Swift 文件（全部 `has_error=False`）并通过 `git diff --check`
- [ ] macOS / GitHub Actions 构建、`LiteLedgerTests` 全量单测及真机验收

## 验收场景及实测

### 已完成（Windows 本地静态校验）
- Tree-sitter Swift 解析：`TransactionExtraFields.swift`、`LedgerScreen.swift`、`TransactionDetailSheet.swift`、`RecordEntrySheet.swift` 全部 `has_error=False`。
- `git diff --check`：无空白或合并冲突错误；全库检索确认旧括号退款文案及详情重复来源行已清理，`FundingSourceField` 等公共组件签名向后兼容所有调用点。
- 说明：Windows 环境无 Xcode，静态语法解析不替代 Swift 6 类型检查、SDK 接口编译及运行时验证。

### 待实测（macOS 构建 + 真机）
- 首页月度卡：当月有退款 / 无退款、历史月份、已设预算（健康/预警/超支）/ 未设预算、隐私隐藏、5 套主题、浅色/深色、无障碍大字号。
- 账单详情页：普通支出（无退款 / 部分退款 / 全额退款）、存在商家别名的账单、同时含支付渠道与资金来源 / 仅其一 / 均为空、收入、借还往来、长备注与多标签、票据附件、隐私隐藏。
- 账单编辑页：查看态 ↔ 编辑态平滑切换、展开/收起分类网格与切换分类联动、最近商家菜单与资金来源联想、未修改直接取消 vs 已修改取消弹确认、键盘上下项顺序与收起、保存校验。
- 记一笔页：支出/收入/借还切换、复制再记一笔、识图预填草稿、垫付拆分、图标对齐、横向快捷胶囊滚动与动态字体。

## 当前交接

- 2026-12-24，基线 `94f4dd3`，工作区未提交（同时保留原有未提交的热力日历与文档改动）。
- 本轮正式改动文件：`ios/LiteLedger/Features/Components/TransactionExtraFields.swift`、`ios/LiteLedger/Features/Ledger/LedgerScreen.swift`、`ios/LiteLedger/Features/Sheets/TransactionDetailSheet.swift`、`ios/LiteLedger/Features/Sheets/RecordEntrySheet.swift`、`docs/changes/ledger-detail-ui-polish.md`、`docs/INDEX.md`（未增删源文件，未改 `ios/project.yml`、数据模型、备份契约、App Group 快照与权限）。
- 已验证：4 个改动 Swift 文件 Tree-sitter 解析通过、`git diff --check` 通过、调用点兼容性核验通过。
- 未完成：macOS / `.github/workflows/ios-build.yml` 编译、`LiteLedgerTests` 单测及真机界面交互验收。
- 下一步：在 macOS 或 GitHub Actions 运行构建与单测并打包无签名 IPA，装入真机按上述清单核验。
