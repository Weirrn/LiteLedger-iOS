# 全局导航与快捷记账

状态为源码、云端构建和 USB 传输已完成，待真机交互验收。2026-12-22。目标是让四个主页在任意滚动位置都有一步记账入口，释放重复标题和常驻搜索行的空间。

## 规则与实施方案

复用 RootTabView 的 TabView、各 NavigationStack、日期绑定、ActiveSheet、PhotosPicker、OCR 及快捷指令路径。保留系统二级导航。主列表使用统一安全区工具栏和原有底栏观察器，避免在系统导航栏中挤压触控区。复用 MonthNavigator，统计使用周期菜单。移除主页面大标题、汇总卡日期、常驻搜索框和底部两个独立圆按钮。改造明细更多菜单，保留所有业务动作。预算无总额时显示已花金额，年度统计显示结余，其他统计跟随收支。搜索或筛选跨月时明确标识范围。

- [x] PreferencesStore 持久化 quickEntryPosition（bottom 默认，另可 top）、collapseNavigationOnScroll（默认 true），设置增加两张预览和独立开关。
- [x] 共用一个双区域胶囊，分别打开选图和手记，保留长按。底部模式左侧导航可收缩、右侧定位稳定。顶部模式四项平分底部。
- [x] 四个主页共享工具栏及滚动监听，按汇总实际可见比例双阈值切换，隐私遮挡。搜索聚焦及退出，保留跨月检索与筛选。尊重减少动态效果及透明度。
- [x] 自动化覆盖默认值、四种组合重载、隐私偏好保留，短内容、非当前页、键盘抑制、手动及切页展开。
- [ ] 真机验收四种组合、重启、切页与短列表、反向滚动、键盘弹窗、跨年月份、统计四周期、隐私、深浅色主题、大字小屏和末行可达。回归借还、模板、导入、OCR、记账及撤销。

不改模型、业务计算、备份、权限、Widget 契约和 CI。只在现有 Swift 文件内组织组件与测试，无增删源文件或工程配置变动。

## 交互规范与代码位置

| 页面 | 初始显示 | 卡片离开后 | 操作 |
| --- | --- | --- | --- |
| 明细 | 选中年月 | 月净支出 | 点击选月、横滑切月。跨月筛选时标明全部月份，搜索保留高级筛选，退出仅清空关键词 |
| 预算 | 与明细共用年月 | 预算剩余、用完、超支，未设总预算显示净支出 | 点击选月，保留调整与借还 |
| 统计 | 日、周、月、年对应周期 | 当前净支出或收入，年度用结余 | 菜单切周期、切维度、前后翻页及回本期，不进未来 |
| 设置 | 设置 | 设置 | 外观与交互中并排展示两个 SwiftUI 绘制的布局预览，选择即生效 |

以下路径相对 ios/LiteLedger。App/RootTabView.swift 统一提供快捷动作，识图直接弹 PhotosPicker，手动记账沿用当前月份默认日期。长按分别提供拍照、识图页和模板、借还、导入。Features/Components/FloatingLedgerBottomBar.swift 的 QuickEntryBar 使用主题色、分隔线、胶囊和独立无障碍标签。顶部每侧 44 pt，底部每侧 50 pt。底部模式胶囊固定右下，左侧四项平分余宽。顶部模式右上常驻，四项平分底部。两种模式都不重建页面。

Features/Components/LedgerControls.swift 的 AdaptiveHeader 通过顶部安全区插入，高度 56 pt，水平边距 8 pt。汇总可见比例低于 22% 切到金额，恢复至 55% 切回日期，中间保持，减少动态效果时禁用过渡。隐私开启时用遮挡文本，超支标签也还原中性文案。大额文本优先精确金额，空间不足用紧凑单位，辅助功能保留完整读数。明细低频操作放在 CommonLedgerViews.swift 的菜单内。

底栏沿用 BottomBarScrollController。非当前页、键盘聚焦、关闭收缩时不累计。可滚动量不超过 60 pt 保持展开。向下浏览累计 36 pt 收起，反向 28 pt 展开，方向变化清零。冷却 0.22 秒内保留累计值，明确滑过双倍阈值允许接续弹簧。顶部 24 pt 展开，底端 24 pt 内抑制回弹。点击图标、切页或变更收缩设置均展开。列表预留 86 pt，底栏收起不改变内容高度。搜索聚焦让出导航，仍可选图、手记。

Data/PreferencesStore.swift 沿用 UserDefaults，pref_quick_entry_position 存 bottom/top，pref_collapse_navigation_on_scroll 存布尔值。缺值采用底部与开启。Features/Settings/SettingsScreen.swift 维护预览、主题与开关。只实施 iOS。Android 后续同步逻辑字段、默认值、周期与金额规则、独立开关、收缩方向与恢复、搜索范围、入口及预览语义，采用 Material 3 Expressive 和每侧至少 48 dp 触控区，按平台验证阈值。

## 首版实测（3fb2ad3）

2026-12-22，已 fetch 并确认 main 基线 69d0a75。应用代码和三项新增测试已随 3fb2ad3 推送 main。修改上述组件及 Features/Ledger/LedgerScreen.swift、Budget/BudgetAndLoansScreen.swift、Analytics/AnalyticsScreen.swift、Settings/QuickCaptureSettingsView.swift。测试位于 ios/LiteLedgerTests/LedgerUndoTests.swift 中的 AdaptiveNavigationTests。没有增删 Swift 源文件，工程配置保持原样。

- 11 个 Swift 文件通过 Tree-sitter 语法检查，git diff --check 通过。[云端工作流 50956989724](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50956989724) 在 macos-15 上重新生成工程，模拟器执行 36 项测试，零失败，含新增 3 项。真机 Release 编译、打包成功。
- 已校验 Actions 压缩包摘要、IPA 内部 CRC、LiteLedger 主程序和 LiteLedgerWidget 扩展可执行文件。产物 ios/build/LiteLedger-3fb2ad3-unsigned.ipa 共 4,935,004 字节，SHA-256 为 9cce0a91d6f0b1411f4a2f3bc7b38cecad19dd15a1960d8400113e4a9eee5aed。仅通过 USB 传入 LiveContainer 的 /Documents/LiteLedger-3fb2ad3-unsigned.ipa，读回逐字节一致。未执行导入或安装。
- 保留工作区原有 docs/INDEX.md 中的快捷自动记账状态变更、docs/changes/quick-capture.md、docs/features/quick-capture/tasks.md 未提交改动，无新增临时文件。
- 下一步在 LiveContainer 导入后按上面的清单验证。尤其检查列表实测可见比例切换、顶部搜索键盘与胶囊共存、导航滚动流畅性、OCR 及手动保存、深浅主题、小屏和辅助字号。自动化结果不代表这些真机交互已通过。验收后将生效规则归入现有架构文档并更新地图。

## 真机反馈修订（2026-12-22，已交付待真机验收）

首版反馈为弹性收缩丢失、控件错位及图标缺失。以用户提供的工具栏参考图为准。复用原有颜色、筛选、搜索和记账事件，保持数据与权限不变。

- [x] 明细从左至右为圆底筛选、加粗年月和下拉箭头、搜索、更多、双区胶囊。统一中线，窄屏优先缩短日期，单侧触控宽高至少 44 pt。
- [x] 底栏保留同一材质表面与选中图标，以左侧为锚点连续伸缩，固定右侧动作。反向滚动、回弹、点按、减少动态效果均需检查。
- [x] 补充图标、布局与滚动测试，核对云端编译和手机传输。
- [ ] 待真机核实视觉与触控表现，见下。

## 顶部栏 A1 液态玻璃重设计（2026-12-22，已交付待真机验收）

真机截图暴露出五个问题：顶栏 `.background { Rectangle().fill(.bar) }` 未向顶部安全区延伸导致滚动时内容撞上状态栏时间与信号；`onScrollVisibilityChange` 在 `List` 中未稳定触发紧凑切换；8 pt 顶栏边距与下方 16 pt 卡片错位且预算/统计标题左空漂浮；44 pt 实心绿胶囊与 20/23 pt 裸绿图标体量过重；顶栏通栏语言与底部液态玻璃胶囊割裂。

按用户确认的 **A1 方案** 完成重设计（不改数据模型、备份、权限及工程文件）：

- [x] **顶部防穿帮与渐隐遮罩**：顶栏使用 `.background(LinearGradient(...), ignoresSafeAreaEdges: .top)` 完整覆盖顶部状态栏安全区（0%–58% 实色防撞字，下方柔和渐隐无硬横线），与悬浮液态玻璃控件衔接。
- [x] **16 pt 统一网格与左对齐**：顶栏水平边距对齐下方卡片 16 pt；明细左侧保留独立 36 pt 液态玻璃筛选圆钮（激活时主题色微染 + 角标点），右侧将搜索与更多收进同一枚 36 pt 液态玻璃双联胶囊；预算、统计、设置标题直接左对齐 16 pt，隐私与返回采用 36 pt 玻璃圆钮。
- [x] **A1 轻盈双区记账胶囊（顶/底统一）**：外框改用与导航同源的液态玻璃胶囊，左侧中性色识图图标，右侧内嵌主题色同心圆 `+` 主按钮（顶部高 36 pt / 宽 72 pt / 圆 30 pt；底部高 54 pt / 宽 96 pt / 圆 44 pt，与底栏 54 pt 等高），保留所有长按菜单与无障碍语义。
- [x] **搜索态临时收缩顶栏记账胶囊**：明细进入搜索时，顶部模式临时平滑收起右上角记账胶囊，将空间让给 36 pt 玻璃搜索框与关闭圆钮，退出后恢复。
- [x] **滚动偏移驱动单行紧凑汇总**：以 `onScrollGeometryChange` 偏移量 + 滞回防抖状态机（`HeaderScrollState`）替代不可靠的 `trackSummary`；滚过主卡后标题平滑切为同基线单行「微缩语义前缀 + 圆润等宽粗体金额 + 柔和下拉箭头」（超支显警示红、隐私模式保持中性遮挡）。
- [x] **测试、云端构建与 USB 传输**：更新布局宽度测试并新增 `HeaderScrollState` 滞回单测，通过云端测试与 Release 打包后传入手机 LiveContainer 校验。
- [ ] 待真机验收 A1 顶栏滚动遮罩、单行紧凑切换、搜索收起胶囊、左筛选与右双联胶囊、深浅色与 5 套主题色表现。

## 比例调优与统计体验升级（2026-12-22，已交付待真机验收）

真机截屏复核显示 A1 顶栏整体风格达标，但 36 pt 顶栏与 54 pt 底栏在大屏上略偏小，且暴露出左筛选三条线渲染发灰、明细汇总卡残留旧版绿眼睛、底栏下方露半截列表文字，以及统计页时间选择器仅支持逐期点击、日视图未连贯成时间轴等问题。

按用户确认的方案一并落地：

- [x] **顶栏与底栏黄金比例**：顶栏视觉控件 36 → 40 pt（顶栏总高 56 pt、A1 顶胶囊 40 × 80 pt / 内嵌 `+` 圆 34 pt、双联操作胶囊 40 × 74 pt、图标 16.5 pt、标题 18 pt）；底栏 54 → 60 pt（收缩圆 60 pt、内选中胶囊 52 pt、图标 20 pt、标签 10.5 pt、底部 A1 胶囊 60 × 106 pt / `+` 圆 48 pt），底栏水平边距 10 → 16 pt 与顶栏、卡片三线对齐，并补底部柔雾渐隐遮罩（列表底距 96 pt）。
- [x] **真机视觉瑕疵修复**：明细左筛选改用一致 SF Symbol（`line.3.horizontal.decrease`）与显式高对比主色修复发灰；明细汇总卡右上角隐私眼睛改为柔和中性次色（启用隐藏时亮主题色）。
- [x] **统计直达时间选择器**：点击统计顶栏标题弹出 `AnalyticsPeriodPickerSheet`，内置日/周/月/年切换与对应直达界面（按日带记账圆点的月历、按周点击整行高亮、按月 12 月网格、按年笔数卡片）及快捷胶囊；保留左右横滑顶栏步进 ±1 期并加触觉反馈。
- [x] **统计「日」视图连贯时间轴**：重构为三列单卡连贯时间轴（左侧 `HH:mm` 刻度、中间上下贯通细线与分类色光晕节点、右侧精简去重流水），标题栏支持点击切换并持久化「从早到晚 / 从晚到早」，空日提供「切换日期」按钮；月日历/周图点开的日详情弹层自动复用。
- [x] **测试、云端构建与 USB 传输**：补充比例参数、`AnalyticsSeries.offset(to:period:now:)` 与 `sortedTimeline` 单测，云端验证并传手机 LiveContainer。
- [ ] 待真机验收 40/60 pt 比例、左筛选黑度与底栏柔雾遮罩、统计四周期直达选择器、日视图连贯时间轴与早晚排序。

## 当前交接

基线 `636c361` 已推送 `main`，保留工作区原有的三处文档变更（`docs/INDEX.md`、`docs/changes/quick-capture.md`、`docs/features/quick-capture/tasks.md`）。本次共修改 6 个应用 Swift 文件（`FloatingLedgerBottomBar.swift`、`LedgerControls.swift`、`LedgerScreen.swift`、`AnalyticsSeries.swift`、`AnalyticsScreen.swift`、`SettingsScreen.swift`）及 1 个测试文件（`LedgerUndoTests.swift`），未增删工程文件。

[云端构建 50994571429](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50994571429)（`macos-15`，2m46s）模拟器执行 41 项单元测试全部通过（含 8 项 `AdaptiveNavigationTests`，新增 `testAnalyticsPeriodOffsetAndTimelineSorting` 并覆盖新图标与 40/60 pt 比例），真机 Release 编译打包成功。已校验 ZIP CRC、主程序 `LiteLedger.app`（1.0.0）与 `LiteLedgerWidget.appex`（1.0.0）可执行文件完整。

无签名包 `ios/build/LiteLedger-636c361-unsigned.ipa`（5,093,821 字节，SHA-256 `b74a605cb9cabbe6a4653766b679e9958861e77fea599ee641abae83da031c33`）已通过 USB 传入手机 LiveContainer（`com.kdt.livecontainer.WJUADXLN7F`）的 `/Documents/LiteLedger-636c361-unsigned.ipa`，读回逐字节一致。未新增工作区临时文件。下一步请在手机 LiveContainer 导入 `LiteLedger-636c361-unsigned.ipa` 真机验收：重点核对 40 pt 顶栏 / 60 pt 底栏与 16 pt 三线对齐比例、左筛选按钮黑度与底部柔雾渐隐、统计日/周/月/年直达选择器以及日视图连贯时间轴与早晚排序体验。
