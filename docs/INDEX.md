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

- 当前尚未建立独立生效规范文档；待活动变更验收通过后，将稳定规则按需合并至 [架构说明](architecture.md) / [开发与验证](development.md) 或新增 `docs/specs/<功能>.md` 并登记于此。

## 活动变更（`docs/changes/`）

- [全局导航与快捷记账](changes/adaptive-navigation.md)：主页工具栏、双区域胶囊和导航收缩偏好。

- [账单字段重整](changes/bill-fields.md)：支付渠道、资金来源、商家别名、交易内容与备注分开管理，33 项单测通过，IPA 已传入 LiveContainer，待真机验收。
- [快捷自动记账](changes/quick-capture.md)：当前状态为「源码与单测已完成并通过本地静态检查，待构建与真机验收」，兼容 LiveContainer 与独立安装的快捷指令截屏识账、4 级智能分类、重复检测与 Bottom Sheet 确认面板；专题文档见 `docs/features/quick-capture/`（[需求](features/quick-capture/requirements.md)、[设计](features/quick-capture/design.md)、[任务](features/quick-capture/tasks.md)、[用例](features/quick-capture/test-cases.md)、[快捷指令教程](features/quick-capture/shortcuts-setup.md)）。
- [iPhone 记账界面升级](changes/ios-native-ui.md)：当前状态为「云端构建与单测通过，待真机验收」，包含明细/预算/快速记账/撤销与统计分周期改版的实施记录及最新交接点。
