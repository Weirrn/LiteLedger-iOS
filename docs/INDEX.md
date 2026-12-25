# LiteLedger-iOS 知识地图

先按任务定位以下文档，避免全量扫库：

## 项目入口与总览

- [协作规则](../AGENTS.md)：通用协作规范、安全边界、Spec 留痕与跨会话交接流程。
- [iOS 项目简介](../ios/README.md)：应用定位、技术栈摘要与无签名 IPA 安装方式。
- [架构说明](architecture.md)：Target 划分、模块职责、持久化与 App Group 共享边界。
- [开发与验证](development.md)：macOS 本地构建/单测、Windows 静态检查与 GitHub Actions 云端构建说明。

## 工程与自动化入口

- [XcodeGen 工程配置](../ios/project.yml)：Target、源文件排除规则、Swift 6 并发设置、Bundle ID 与 App Group 权限。
- [iOS 构建工作流](../.github/workflows/ios-build.yml)：自动与手动触发规则、macOS runner 选择、单测及无签名 IPA 打包流程。

## 生效规范（`docs/specs/`）

- [跨平台云同步与云备份协议规范 v1](specs/cloud-sync-protocol-v1.md)：基于坚果云与通用标准 WebDAV 的目录结构、`LLSY` 二进制信封、HLC 逻辑时钟、10 类业务实体协议、冲突解决及代际恢复规范。

## 活动变更（`docs/changes/`）

- [快捷指令截屏与文件夹自动记账](changes/auto-accounting.md)：当前状态为「源码、UI 闭环与 14 项单元测试已完成并通过 Windows 静态检查，待编译单测与真机/LiveContainer 验收」，基于文件目录安全书签、后台低并发 Apple Vision OCR + 布局感知解析、两层去重、统一批量确认面板与本机凭证保留清理机制，与既有即时快捷记账共存。
- [全局导航与快捷记账](changes/adaptive-navigation.md)：主页工具栏、双区域胶囊和导航收缩偏好。

- [账单字段重整](changes/bill-fields.md)：支付渠道、资金来源、商家别名、交易内容与备注分开管理，33 项单测通过，IPA 已传入 LiveContainer，待真机验收。
- [快捷自动记账](changes/quick-capture.md)：当前状态为「云端构建与 29 项单测通过，IPA 已传至手机，待真机验收」，兼容 LiveContainer 与独立安装的快捷指令截屏识账、4 级智能分类、重复检测与 Bottom Sheet 确认面板；专题文档见 `docs/features/quick-capture/`（[需求](features/quick-capture/requirements.md)、[设计](features/quick-capture/design.md)、[任务](features/quick-capture/tasks.md)、[用例](features/quick-capture/test-cases.md)、[快捷指令教程](features/quick-capture/shortcuts-setup.md)）。
- [iPhone 记账界面升级](changes/ios-native-ui.md)：当前状态为「云端构建与单测通过，待真机验收」，包含明细/预算/快速记账/撤销与统计分周期改版的实施记录及最新交接点。
- [首页明细卡、账单详情与编辑录入界面精修](changes/ledger-detail-ui-polish.md)：当前状态为「CI 编译与 67/67 单测通过，IPA 已就绪，待真机验收」，重构首页月度净支出卡三层视觉层级、优化详情字段排序与精简退款文案，并统一编辑页与记一笔交互体验。
- [预算页卡片重构与视觉打磨](changes/budget-cards-ui-polish.md)：当前状态为「已随 `1671e5c` 快速出包推至手机，待真机验收」，对齐首页明细卡视觉家族，重构月度总预算主卡、分类预算卡片百分比微胶囊与借还往来实时摘要入口卡。
- [账单回收站与周期订阅管理升级](changes/trash-and-recurring-upgrade.md)：当前状态为「全部源码与 8 项单测已完成并通过本地静态检查，待编译单测与真机验收」，新增 30 天账单回收站（兼顾云同步防复活墓碑与关联安全恢复）及周期性账单全面升级（每周/月/季/年、到期生成待确认、扣费前本地通知提醒、订阅月/年成本与扣费时间轴）。
- [借还往来位置重构与卡片体验打磨](changes/loans-redesign.md)：当前状态为「源码与 3 项单测已完成并通过本地静态检查，待编译单测与真机验收」，将预算 Tab 升级为顶部双分段「预算 | 借还」，重构借还三层总览卡、按人轧差汇总、约定还款日/逾期提示、还款进度条、一键结清与编辑删除闭环。
- [WebDAV 云同步与云备份](changes/cloud-sync.md)：当前状态为「智能低频合包策略已随 `1671e5c` 快速出包推至手机，待完整单测与真机验收」，采用状态型增量批次 + 不可变周期快照 + 代际恢复方案，支持坚果云与自定义 WebDAV。
- [CI 快速出包选项](changes/ci-fast-ipa.md)：在 `ios-build.yml` 手动触发中新增 `skip_tests` 开关以跳过模拟器单测直接打包无签名 IPA。
