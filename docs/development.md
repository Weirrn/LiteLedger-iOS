# 开发与验证

[工程定义](../ios/project.yml) 指定 Swift 6、完整严格并发检查、iOS 18.0 起、iPhone 设备族。使用 Xcode 26 或更新版本、iOS 26 或更新的 SDK 和 XcodeGen。修改工程设置或增删源文件后重新生成工程。

## macOS 本地

从仓库根目录运行。已有 XcodeGen 时跳过安装。

```bash
brew install xcodegen
cd ios
xcodegen generate
open LiteLedger.xcodeproj
```

在 Xcode 选择 LiteLedger scheme 和已安装的 iOS 18 或更高版本 iPhone 模拟器，使用 Cmd+R 运行，Cmd+U 测试。也可在 ios 目录执行以下命令，将 SIM_ID 替换为可用模拟器的 UDID。

```bash
xcodebuild -project LiteLedger.xcodeproj -scheme LiteLedger -showdestinations
SIM_ID='替换为模拟器的 UDID'
xcodebuild test -project LiteLedger.xcodeproj -scheme LiteLedger \
  -destination "platform=iOS Simulator,id=$SIM_ID"
```

- 金额、预算与分周期统计计算查 [LedgerCalculatorTests](../ios/LiteLedgerTests/LedgerCalculatorTests.swift)，删除/新增撤销查 [LedgerUndoTests](../ios/LiteLedgerTests/LedgerUndoTests.swift)，票据解析查 [BillParserTests](../ios/LiteLedgerTests/BillParserTests.swift)，外部账单导入查 [ExternalBillImportTests](../ios/LiteLedgerTests/ExternalBillImportTests.swift)。定向运行可在测试命令末尾加 `-only-testing:LiteLedgerTests/BillParserTests` 等筛选参数。
- 界面、旧数据升级、备份兼容和组件共享按改动范围另做实测，记录环境、步骤、预期与结果。使用合成样本。

## Windows 与持续集成

Windows 可检查源码、配置和文档。编译和模拟器测试需 macOS。[GitHub Actions 工作流](../.github/workflows/ios-build.yml) 对涉及 `ios/**` 或工作流自身的 push、pull request 触发，也支持手动触发。仅修改根目录协作入口和 docs 不会触发上述路径过滤。

工作流默认使用 `macos-15-intel`（手动触发时可在 `macos-15-intel`、`macos-15`、`macos-26` 中选择，并支持勾选 `skip_tests` 跳过 iOS 模拟器单测直接打包无签名 Release IPA），自动切换至 Xcode 26 并检查 iOS SDK 版本，优先选择 iPhone 17 模拟器。常规 `push` / `pull_request` 始终执行完整单元测试；若通过 `skip_tests=true` 快速出包，仅能验证 Release 真机编译与打包，不可将单元测试标为通过。没有可用模拟器时会退回 `build-for-testing`，只能证明测试目标可编译。无签名 Release 包的下载和重签流程见 [iOS 项目简介](../ios/README.md)。

生成的 `ios/*.xcodeproj/`、`ios/build/` 与临时目录 `.work/` 均已加入 `.gitignore`，暂存前仍建议核对未跟踪文件。
