# iPhone 记账界面升级

状态：已完成代码调整，待 Xcode 构建和设备验收

目标是让 iPhone 17 上的明细、预算、统计、设置和高频录入操作符合系统习惯。使用 iOS 26 SDK 的原生导航和玻璃控件，内容层保持可读。保留 iOS 18、已有五种主题和金额隐私设置。数据、权限、识别算法、Widget 和备份契约不变。

## 实施与验收

- [x] 改用 Tab、系统工具栏、玻璃按钮和安全区撤销提示。明细与预算共用月份控件，统计收支切换移入右上角。
- [x] 调整概览、录入、识图和设置。检查金额格式化、图表和预算描述的隐私分支。编辑、退款等主动输入状态仍显示所需金额。
- [x] Windows 静态验证：41 个 Swift 文件通过 Tree-sitter 语法解析，工程和 CI YAML 可解析，git diff --check 无报错。模拟器选择脚本用合成列表测试了优先 iPhone 17、回退其他 iPhone、无模拟器三个分支。
- [ ] Xcode 26+ 构建应用与扩展，跑 LiteLedgerTests，确认实际测试数量。检查 iOS 18 的按钮、材质回退和 iPhone 17 的浅色、深色、辅助功能字号、降低透明度与减弱动态效果。
- [ ] 用合成账单跨年翻月再点标题返回，检查预算月份同步，统计禁止进入未来。验证隐私切换、搜索、手工保存、取消、识图、编辑、退款和侧滑删除后撤销。滚动时确认提示与标签栏不遮挡末行。

## 当前交接

2026-12-16，基线 4d312b0。未提交改动位于 ios/LiteLedger/App、Features（含新增 Components/LedgerControls.swift）、.github/workflows/ios-build.yml、ios/README.md、docs/development.md 和本记录。已有初始化文档和独立目录 IOS-LiteLedger 保留。临时解析器在 .work/swift-check/，不提交。Windows 无 Xcode，以上静态检查未覆盖 SwiftUI 类型检查、链接和实际渲染。下一步按未勾选项验收。
