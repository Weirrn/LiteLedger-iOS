# iPhone 记账界面升级

状态：构建与单测通过，待真机界面验收

目标是让 iPhone 17 上的明细、预算、统计、设置和高频录入操作符合系统习惯。使用 iOS 26 SDK 的原生导航和玻璃控件，内容层保持可读。保留 iOS 18、已有五种主题和金额隐私设置。数据、权限、识别算法、Widget 和备份契约不变。

## 实施与验收

- [x] 改用 Tab、系统工具栏、玻璃按钮和安全区撤销提示。明细与预算共用月份控件，统计收支切换移入右上角。
- [x] 调整概览、录入、识图和设置。检查金额格式化、图表和预算描述的隐私分支。编辑、退款等主动输入状态仍显示所需金额。
- [x] Windows 静态验证：41 个 Swift 文件通过 Tree-sitter 语法解析，工程和 CI YAML 可解析，git diff --check 无报错。模拟器选择脚本用合成列表测试了优先 iPhone 17、回退其他 iPhone、无模拟器三个分支。
- [x] Xcode 26.6 在 iPhone 17 模拟器执行 LiteLedgerTests，7 项通过，0 失败。真机 Release 构建通过，主应用与扩展均已打包。
- [ ] 检查 iOS 18 的按钮、材质回退和 iPhone 17 的浅色、深色、辅助功能字号、降低透明度与减弱动态效果。
- [ ] 用合成账单跨年翻月再点标题返回，检查预算月份同步，统计禁止进入未来。验证隐私切换、搜索、手工保存、取消、识图、编辑、退款和侧滑删除后撤销。滚动时确认提示与标签栏不遮挡末行。

## 输入与交互优化

状态：构建及单测通过，待真机交互验收。保留上轮已构建版本及 iOS 18 回退，不改账本数据结构、导入格式和权限。

- 统一输入焦点。键盘上的收起只结束编辑，不保存或关闭表单。列表滚动可收起键盘，选择分类后让出屏幕，避免切换页面时重置已有输入。
- 数字输入保留编辑中的小数。预算清除只走独立操作，超额退款、还款、垫付及无效筛选就地提示，失败时保留输入。
- 筛选先修改草稿，取消不影响结果；标明跨月搜索范围。收起键盘时不改变筛选。
- 待验收：手工记账、借还、退款、预算、识图多笔、筛选、分类及设置逐字段收起键盘，验证空值、超额、零头和误触退出；运行单测，实测系统键盘和第三方输入法。

- [x] 在金额下方直接填写备注，分类按打开或切换收支类型时排序。取消有输入的手工账单需确认。识图多笔保存前检查勾选的金额，有写入异常时保留失败项。
- [x] 静态检查 42 个 Swift 源文件及 11 个表单 27 处输入绑定，新增两项金额测试，Xcode 26.6 已执行全部 9 项，0 失败。

## 当前交接

2026-12-16，基线 93b69e5，代码提交 e8aa785。[Actions 49735158433](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/49735158433) 模拟器单测和真机 Release 构建成功。已核对主应用与 Widget，产物 ios/build/LiteLedger-e8aa785-unsigned.ipa 未纳入版本控制。未安装或实测真机键盘。下一步按上述输入场景验证，特别关注第三方键盘、长表单跳转及大字号下的工具栏。

## 截图评审后的 UI 微调

状态：构建与单测通过，IPA 已传至手机，待真机界面验收。

基线：3cbc73a（2026-12-16），发布提交：1715a53。本轮只在既有原生 UI 升级基础上做小步调整，不覆盖工作区已有文件；数据模型、金额计算、备份格式和权限均未改。

### 已实施

- [x] 明细月度总览将「结余」改为「收支差额」，明确该值是收入减净支出的期间差额，不代表银行账户余额。
- [x] 预算预警卡增加「当前已使用」与「月末预计」并列信息，帮助区分实际进度和预测结果；两个金额继续遵循隐藏金额设置。
- [x] 分类预算进度条增加可访问性标签和百分比读数。

### 明确暂不修改

- 底部栏来自 RootTabView 的系统 TabView，不是项目自绘 overlay。当前没有足够证据认定是自定义栏覆盖内容，因此不额外叠加 safeAreaInset，以免重复预留空间或破坏 iOS 26 系统标签栏行为。需在设备上滚动到各页末尾确认。
- 预算总额已有圆形 Gauge，分类预算已有线性进度条；本轮保留现有表现，不重复添加第二套进度视觉。
- 统计洞察需要避免把「最高分类」等现有指标包装成未经验证的智能结论，后续单独设计并以现有 AnalyticsSnapshot 为数据边界。

### 验收与交接

- [x] Tree-sitter Swift 语法解析本轮修改文件（`LedgerScreen.swift`、`BudgetAndLoansScreen.swift` 均 `has_error=False`）。
- [x] iOS 构建/测试：[Actions 49776782609](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/49776782609) 在模拟器执行 `LiteLedgerTests` 共 12 项全部通过（0 失败），真机 Release 构建与无签名 IPA 打包成功（含主应用与 Widget）。
- [ ] 真机检查明细「收支差额」文案、预算实际/预测金额、隐藏金额模式、动态字体和底部 Tab 滚动边界。
- 2026-12-16 交接：已提交推送 `1715a53` 至 `origin/main`；产物保存于 `ios/build/LiteLedger-1715a53-unsigned.ipa`（未纳入版本控制），并已传至手机 LiveContainer `/Documents/LiteLedger-1715a53-unsigned.ipa`（3,811,124 字节）。本地仅保留本交接文档更新及原有未追踪文件。下一步在手机 LiveContainer 导入该 IPA 并做真机界面验收。

## 2026-12-17 明细、预算与快速记账

状态为源码已改，待构建、单测与真机验收。基线 e8298cf，沿用上轮本地交接记录。

### 目标与决定

- 明细突出月净支出，普通流水两行，保留特殊类型、附件及详情。将常用记账和识图放到底部安全区，方便单手操作。月份选择复用同一控件。
- 预算优先展示剩余额度与含今天的日均可用。实际超支和预测风险分色，预测按需展开，未设限分类默认仅推荐支出靠前的三项。保留四个标签页和借还路由。
- 手工录入用支出、收入、借还单层切换和系统键盘，保留现有分类排序、草稿保护及校验，低频项折叠并显示已填摘要。沿用既有计算、存储、权限和主题。
- 验收用合成数据覆盖切月与回本月、筛选、预算入口、无预算、恰好用完、预测和实际超支、隐藏金额、分类展开、收支切换、垫付和借还保存、附件、键盘顺序、动态字体与滚动边界。

### 实施与实测

- [x] 明细和月选择（源码）
- [x] 预算与分类（源码）
- [x] 记账面板与标签（源码）
- [x] 账单长按与撤销（源码）。首轮七个视图文件语法解析通过。复查发现删除恢复遗漏商户、标签。普通新增用保存快照比对后撤销，分拆垫付和借还涉及关联记录，排除在单笔撤销之外。复制创建可编辑草稿，不复用票据及关联关系。仅调整内存提示及已有账单操作，SwiftData 模型、备份、权限都沿用现状，无迁移脚本生成或执行。
- [x] 本地静态检查。Tree-sitter Swift 解析 9 个应用源码文件及 1 个测试文件，均无语法错误。git diff --check 通过，另查新测试文件行尾空白。
- [ ] Xcode 构建、单测和设备交互验收。新增 LedgerUndoTests 两项用例，验证删除恢复完整且幂等、编辑后过期撤销保护以及普通新增撤销。内存测试账本跳过 Widget 快照写入。

### 当前交接

2026-12-17，Git 基线 e8298cf。未提交改动包括本记录（含上轮交接）、ios/LiteLedger 下 App/RootTabView、Data/LedgerStore、Features 下 Ledger/LedgerScreen、Budget/BudgetAndLoansScreen、Components/CommonLedgerViews、LedgerControls、TransactionExtraFields、Sheets/RecordEntrySheet、TransactionDetailSheet，以及新增 ios/LiteLedgerTests/LedgerUndoTests.swift。保留既有未追踪文件，未新增临时文件。

本地静态检查见上。Windows 缺少 Xcode，下一步在 macOS 用 XcodeGen 生成工程并运行 LiteLedgerTests，验证 iOS 18 与 26 的键盘、标签栏安全区、借还深链与还款、长按复制和撤销。用常规字号核实首屏账单数、键盘弹出时的可见分类，再检查大字号、深色模式和减少动态效果。验证通过后合并生效规则。

## 统计分周期改版（2026-12-17，云端构建与单测通过，待真机验收）

用户已确认按查账目的区分四个周期。保留 AnalyticsSnapshot 净支出、退款、收入和借还隔离规则。日用时间线，周用七柱和日均线，月默认周一起始热力日历，可切换并记住累计趋势，年用双线和分类环图。月年同屏显示收支结余。仅由本地记录计算少量可核对的观察，缺少记录不推断实际消费。保留分类、商户、大额和异常提示，隐私模式遮挡金额和图形。仅新增本机展示偏好，无模型、备份、接口或权限变更，无迁移脚本。

- [x] 以现有快照生成逐日净额、累计值、跨期比较和下钻日期，覆盖退款、闰月和跨年。
- [x] 分周期视图和联动（源码），年进月，周/月进日，账单进入已有详情。禁止进入未来，返回保留上层状态。
- [x] 本地静态检查。通过 .work/swift-check 已有 Tree-sitter Swift 解析 4 个统计文件和 LedgerCalculatorTests.swift，均无语法节点错误或行尾空白。git diff --check 通过。静态解析不验证 Swift 类型和 SDK 接口。
- [x] Xcode 模拟器 17 项测试全部通过，含新增统计和撤销用例。真机 Release 构建通过。
- [ ] 真机核实空账本、隐私、字号、主题、滑动选点与返回位置。

### 当前交接

2026-12-17，基线 e8298cf，应用与测试已随 51db76c 推送 main。修改 AnalyticsScreen.swift 和 LedgerCalculatorTests.swift，新增 AnalyticsCharts.swift、AnalyticsRanks.swift、AnalyticsSeries.swift。未提交的既有协作文件及 .work 保留，本次无新增临时文件。

月视图用 periodTransactions 逐日汇总，旧五天分组不变。洞察只比较两个月共同天数内均有记录的分类，选净额变化绝对值最大的一项。未记支出天数从月内首笔支出起算，跳过今天和未来。年度回顾只在有记录的月份中比较结余。月视图模式使用 analytics.showCumulative 保存。商户仍用未扣退款的支出，界面注明口径。

默认 Intel 构建长时间停留在测试阶段，使用同一提交在 macos-15 执行[云端构建](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50016202657)，成功后请求取消重复任务。模拟器日志显示初次存储恢复成功，17 项测试零失败。未签名 Release IPA 已核对主程序和 Widget、通过 USB 传入 AltLoad 并读回比对一致。尚未重签安装。下一步真机复核主题、隐私、字号、长短月、图表选点、下钻与返回位置以及上轮交互清单，验收后合并生效规则。

## 底部可收缩导航栏、统计风格统一与设置页重构（2026-12-17）

状态：源码已完成并通过本地静态检查，待 macOS / GitHub Actions 构建单测与真机验收（基线 `6b73590`）。不修改 SwiftData 模型、Android Schema v4 备份契约、Keychain 与权限声明；仅在 `PreferencesStore` 新增轻量 `lastBackupDate`（UserDefaults）用于真实备份后展示状态。

### 目标与规则

- **底部导航与双记账入口**：
  - 保留原生 `TabView` 作为 4 个 Tab 独立 `NavigationStack` 与滚动位置容器，隐藏系统 `.tabBar`，在 `RootTabView` 底部挂载单行自定义 `FloatingLedgerBottomBar`（iOS 26 使用 `GlassEffectContainer` + `.glassEffect`，iOS 18 回退 `.regularMaterial`）。
  - 左侧 4-Tab 胶囊自适应宽度（右侧固定 `44 + 8 + 50 = 102pt` + `10pt` 间距，兼容 375/390/430pt）；上滑累计 >= 36pt 收缩为左下角 `50×50pt` 单图标，下滑累计 >= 28pt、触顶 24pt 内或点击收缩图标平滑展开；触底 24pt 锁定状态且 220ms 冷却防抖；右侧「识图 + 手动记账」全程坐标不动。
  - 单击 `+` 直达 `RecordEntrySheet(.manual)`，长按提供已有模板快记 / 记借还 / 账单导入；单击识图直弹系统 `PhotosPicker` 选图并自动识别，长按提供已有拍照识别 / 打开识图页；不添加未实现功能的虚假入口。
  - 移除明细页底部旧悬浮条及预算页顶部重复 `+`；4 个主页面统一保留底部双入口与安全底距，撤销 Toast 避让底部控件。
- **统计页风格统一**：顶层「统计」Tab 改为 `List(.insetGrouped)` + `.large` 大标题（下钻「月统计」保持 `.inline`），首卡对齐明细/预算 Hero Card（周期切换 + 右上角隐私眼睛 + `HeroAmountText`），分类进度条统一改用 `BudgetProgressBar`。
- **设置页信息架构重构**：顶部实用名片展示流水/借还计数与条件化「最近备份时间」（仅实际导出 JSON 备份成功后显示）；主列表重组为「快捷记账（含 AI 与识图、快捷指令与操作按钮说明、高频模板）」「自动化」「账本管理（含借还往来跳转）」「外观与体验（收进独立二级页，释放首屏）」「隐私与安全」「数据管理」「数据维护与关于」，不放置未实现的虚假开关。

### 实施与实测

- [x] 新增 `ios/LiteLedger/Features/Components/FloatingLedgerBottomBar.swift`（`BottomBarScrollController`、`FloatingLedgerBottomBar`、`observeBottomBarScroll`、iOS 26 Liquid Glass 与 iOS 18 Material 回退）
- [x] 更新 `RootTabView.swift`、`ReceiptScanSheet.swift` 接入自定义底部浮层、系统 `PhotosPicker` 选图直达识别与长按拍照识别、撤销提示避让
- [x] 更新 `LedgerScreen.swift`、`BudgetAndLoansScreen.swift` 移除顶部/底部重复记账入口，接入滚动收缩监听、搜索键盘避让与二级页 TabBar 隐藏
- [x] 更新 `AnalyticsScreen.swift`、`AnalyticsRanks.swift` 统一 `.insetGrouped` 分组卡片、大标题、首卡隐私眼睛对齐与 `BudgetProgressBar`
- [x] 更新 `PreferencesStore.swift`、`SettingsScreen.swift` 完成 8 分组架构重构、外观二级页收纳、快捷指令引导页及条件化备份时间记录
- [x] 本地静态验证：9 个变更 Swift 文件通过词法级括号/字符串平衡与行尾空白检查；全局调用点检索匹配无遗漏；`git diff --check` 无冲突/空白报错（注：未包含 Swift 编译器类型与 SDK 签名验证）
- [ ] XcodeGen 生成、Swift 6 编译、`LiteLedgerTests` 模拟器单测及真机验收（375/390/430pt 宽度、快速滚动防抖、切换 Tab 保留滚动位置、直选照片识图、长按菜单、浅色/深色与 5 套主题、设置页导出备份后状态显示）

### 当前交接

- 最近检查点：2026-12-17，Git 基线 `6b73590`（均保留在本地工作区，未提交）。正式变更含新增 `FloatingLedgerBottomBar.swift` 及 8 个已修改 Swift 文件，以及项目初始化协作文档（`AGENTS.md` 等）。
- 已验证：本地交互式 HTML 预览（`.work/ui-preview/bottom-nav-preview.html`）、静态四联预览图、9 个 Swift 文件静态词法与调用点检查、`git diff --check`。
- 未完成或受阻：Windows 环境无 Xcode / `xcodegen`，尚未执行编译与 `LiteLedgerTests` 单元测试及真机交互实测。
- 下一步：确认工作区改动后推送或交由 macOS / `.github/workflows/ios-build.yml` 执行 `xcodegen generate` + 模拟器单测 + 无签名 IPA 构建，随后在真机核对滚动收缩、直选照片识图、统计样式统一与设置页备份状态。

## 月度热力日历视觉与算法优化（2026-12-23）

状态：源码与单元测试已完成并通过本地静态检查，待 macOS / GitHub Actions 构建单测与真机验收（基线 `94f4dd3`）。不修改 SwiftData 模型、Android Schema v4 备份契约、App Group 快照、Keychain、权限与 `ios/project.yml`（无增删源文件）。

### 目标与决策

- **格内金额紧凑规则**（`Formatters.formatCalendarAmount(cents:)`）：去 `¥` 与千分位逗号；绝对值 `< 100` 元保留小数并省略无意义尾随 `0`（如 `71.54`、`8.6`、`4`）；`100 ~ 9999` 元四舍五入取整（如 `235`、`1165`、`1611`）；`>= 10000` 元（含进位）按 `1万` / `1.2万` / `12万` 紧凑展示，消除贴边挤压与字号参差。
- **抗极值 5 档离散色阶**（`AnalyticsHeatmapScale`）：基于当月非零消费日的 P90 分位上限 + 开方映射切分 1~5 档，避免单日离群大额压扁其余日常起伏；单日记录或全月等额落中档 3；双日差距不足 2 倍最高给 4 档；0 元抵消日与未来日期归 0 档。
- **深浅色高对比度与 4 态分层**（`AnalyticsCalendar`）：浅色透明度 `[0.11, 0.23, 0.40, 0.60, 0.92]`（第 5 档切纯白字），深色透明度 `[0.13, 0.24, 0.37, 0.52, 0.88]`（第 5 档切深炭黑字），覆盖 5 套主题与退款色；已过无记录日加极浅中性灰底以保持网格连续，未来日期保持透明淡灰；今日暂无记录时下方以「今」稳住重心并配主题描边，今日有记录时高亮边框且在 L5 自动切换高对比描边；点击行为保持直弹当天流水 Sheet。
- **图例、周末与字号适配**：周末列头用品牌强调色微区分；底部图例严格复用同一套 5 档透明度，并按需附带「无支出/无收入」中性色块与「净退款」退款色块；格子高度收紧至 `44pt`，`>= .xxLarge` 及无障碍大字号自动隐藏格内金额仅展示色块与日期，无障碍朗读保留精确金额。

### 实施与实测

- [x] `ios/LiteLedger/Core/Formatting/Formatters.swift`：新增 `formatCalendarAmount(cents:)`。
- [x] `ios/LiteLedger/Features/Analytics/AnalyticsSeries.swift`：新增 `AnalyticsHeatmapScale`（Sendable 抗极值 5 档标尺）。
- [x] `ios/LiteLedger/Features/Analytics/AnalyticsCharts.swift`、`ios/LiteLedger/Features/Analytics/AnalyticsScreen.swift`：重构 `AnalyticsCalendar` 视觉状态、图例与 `emptyLabel` 传参。
- [x] `ios/LiteLedgerTests/LedgerCalculatorTests.swift`：新增 `testCalendarAmountFormattingKeepsDecimalsUnderHundredAndCompactsLargeValues` 与 `testHeatmapScaleResistsOutliersAndHandlesSparseOrUniformMonths`。
- [x] 本地静态检查：Tree-sitter Swift 解析全部 5 个改动文件均 `has_error=False`，Python 交叉验证全部热力分档断言通过，`git diff --check` 无空白/冲突错误。
- [ ] macOS / GitHub Actions 编译、`LiteLedgerTests` 全量单测及真机验收（浅色/深色 × 5 套主题、百元以下小数与大额取整/万元、单日离群大额分布、今日有/无消费、0 元抵消日、净退款日、6 行月份与大字号）。

### 当前交接

- 基线：`94f4dd3`（2026-12-23），工作区未提交；保留原有未提交文档改动（`docs/INDEX.md`、`docs/changes/quick-capture.md`、`docs/features/quick-capture/tasks.md`）与 `.work/` 工具目录，未新增临时文件。
- 已验证：5 个改动 Swift 文件 Tree-sitter 语法解析通过、单测数学预期交叉核验通过、`git diff --check` 通过。
- 未完成：Windows 无 Xcode，尚未执行 Swift 6 编译、单测与真机验证。
- 下一步：在 macOS 或 `.github/workflows/ios-build.yml` 运行构建与 `LiteLedgerTests`，打包 IPA 后真机确认月度热力日历观感与各边界场景。
