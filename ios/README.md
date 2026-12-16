# 轻记 LiteLedger — 原生 iOS 版（Swift 6 + SwiftUI）

面向 **iPhone 17（iOS 18+）** 从零构建的纯原生 SwiftUI 记账应用，零第三方重型依赖，完整兼容 Android 端 LiteLedger Schema v4 JSON 备份格式。

## 核心技术栈
- **UI & 导航**：SwiftUI（原生 `NavigationStack`、`TabView`、`.insetGrouped`、`swipeActions`、`.presentationDetents`、`.sensoryFeedback`）
- **数据存储**：SwiftData + UserDefaults + Keychain（安全存储云端 AI API Key）
- **本地中文 OCR**：Apple Vision（`VNRecognizeTextRequest`，`zh-Hans`，`.accurate`，长图自动切片）
- **统计图表**：Swift Charts（柱状图、折线面积图、甜甜圈环形图）
- **系统集成**：WidgetKit（主屏小/中号 + 锁屏矩形预算小组件）+ App Intents（「记一笔」「识图记账」「查看本月预算」，支持绑定 iPhone 17 操作按钮与轻点背面）

## 无 Mac 云端编译与安装到 iPhone 17（Windows 工作流）

1. 将代码推送到 GitHub 仓库，`.github/workflows/ios-build.yml` 会自动触发（或在 GitHub Actions 页面点击 **Run workflow** 手动触发）。
2. Workflow 在 `macos-26` 上自动执行：
   - 安装 `xcodegen` 并根据 `ios/project.yml` 生成 `LiteLedger.xcodeproj`
   - 优先在 iPhone 17 模拟器上运行 `LiteLedgerTests` 单元测试；无可用模拟器时只编译测试目标
   - 编译真机 Release 无签名产物并打包 `LiteLedger-unsigned.ipa`
3. 在 GitHub Actions 运行完成后，下载 Artifact `LiteLedger-iOS-unsigned-ipa` 并解压出 `LiteLedger-unsigned.ipa`。
4. 在 Windows 上使用 **Sideloadly** 或 **AltStore** 连接 iPhone 17，登录 Apple ID 重签名安装即可（主 App + Widget 共占 2 个免费 App ID，不超个人账号 3 个配额）。

## 本地 Mac 打开方式

使用 Xcode 26 或更新版本和 iOS 26 或更新的 SDK。iOS 26 起使用系统液态玻璃，iOS 18 保留原生按钮和材质回退。

```bash
cd ios
brew install xcodegen
xcodegen generate
open LiteLedger.xcodeproj
```
