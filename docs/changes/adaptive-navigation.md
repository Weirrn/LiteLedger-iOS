# 全局导航与快捷记账

状态为实施中，2026-12-22。目标是让四个主页在任意滚动位置都有一步记账入口，释放重复标题和常驻搜索行的空间。

## 规则与实施方案

复用 RootTabView 的 TabView、各 NavigationStack、日期绑定、ActiveSheet、PhotosPicker、OCR 及快捷指令路径。保留系统二级导航。主列表使用统一安全区工具栏和原有底栏观察器，避免在系统导航栏中挤压触控区。复用 MonthNavigator 和 PeriodNavigator。移除主页面大标题、汇总卡日期、常驻搜索框和底部两个独立圆按钮。改造明细更多菜单，保留所有业务动作。预算无总额时显示已花金额，年度统计显示结余，其他统计跟随收支。搜索或筛选跨月时明确标识范围。

- [x] PreferencesStore 持久化 quickEntryPosition（bottom 默认，另可 top）、collapseNavigationOnScroll（默认 true），设置增加两张预览和独立开关。
- [x] 共用一个双区域胶囊，分别打开选图和手记，保留长按。底部模式左侧导航可收缩、右侧定位稳定。顶部模式四项平分底部。
- [x] 四个主页共享工具栏及滚动监听，按汇总实际可见比例双阈值切换，隐私遮挡。搜索聚焦及退出，保留跨月检索与筛选。尊重减少动态效果及透明度。
- [ ] 验收四种组合、重启、切页与短列表、反向滚动、键盘弹窗、跨年月份、统计四周期、隐私、深浅色主题、大字小屏和末行可达。回归借还、模板、导入、OCR、记账及撤销。

不改模型、业务计算、备份、权限、Widget 契约和 CI。只在现有 Swift 文件内组织组件与测试，无增删源文件或工程配置变动。

## 当前交接

基线 69d0a75。工作区原有 docs/INDEX.md、docs/changes/quick-capture.md、docs/features/quick-capture/tasks.md 的改动保留。已核对架构及工具栏实现。已 fetch、快进核对 origin/main，仍为 69d0a75。用户授权直接推送和云端构建、USB 传输至 LiveContainer。已完成 4 主页、共享组件、设置和存储改造。LedgerUndoTests.swift 追加 AdaptiveNavigationTests 三例。下一步检查并推送云端测试。
