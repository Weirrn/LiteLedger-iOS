# CI 手动触发跳过模拟器快速出包选项

状态：已实施，待首次 `workflow_dispatch` 快速出包验证

基线：`c651306`（2026-12-25）。本变更调整 `.github/workflows/ios-build.yml` 手动触发参数，按项目规范单独留痕。

## 目标与范围

- 在 `.github/workflows/ios-build.yml` 的 `workflow_dispatch` 中新增布尔输入 `skip_tests`（默认 `false`），允许 UI 快速迭代出包时跳过耗时的 Intel 模拟器启动与 `xcodebuild test` 步骤，直接执行 `xcodegen generate` → `Build Unsigned Release App (iphoneos)` → `Package Unsigned IPA` → `Upload Unsigned IPA Artifact`。
- 常规 `push`、`pull_request` 以及默认未勾选 `skip_tests` 的手动触发仍完整执行 `LiteLedgerTests` 单元测试，不削弱默认质量门禁。

## 规则与决策

- `skip_tests` 仅在 `github.event_name == 'workflow_dispatch' && inputs.skip_tests` 时生效。
- 使用 `skip_tests=true` 产出的构建仅证明 Release 真机目标（含主应用与小组件）可编译与打包，汇报结果时不得将未运行的单元测试标为通过。

## 实施清单

- [x] `.github/workflows/ios-build.yml` 新增 `skip_tests` 输入并在 `Select & Verify iOS 26 SDK` / `Run Unit Tests on iOS Simulator` 步骤接入条件判断
- [x] 同步更新 `docs/development.md` 与 `docs/INDEX.md`
- [ ] 使用 `gh workflow run ios-build.yml -f runner=macos-15-intel -f skip_tests=true` 实测快速出包并推送真机

## 当前交接

- 2026-12-25，基线 `c651306`，已完成工作流修改与文档更新，即将提交推送并触发快速出包。
