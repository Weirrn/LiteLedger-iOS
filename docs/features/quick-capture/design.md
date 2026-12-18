# 快捷自动记账技术设计（Design）

## 1. LiveContainer 官方源码验证结论

基于 `LiveContainer/LiveContainer` 官方仓库最新实现核查（`LCAppListView.swift`、`LCAppModel.swift`、`LCBootstrap.m`、`LCSharedUtils.m`、`LaunchAppIntent.swift`、`UIKit+GuestHooks.m`）：

1. **自定义 URL Scheme 限制**：Guest App 的 `CFBundleURLSchemes`（`liteledger`）在 LiveContainer 下未独立注册到系统 LaunchServices，必须通过宿主 `livecontainer://`（或多开 `livecontainer2://` / `livecontainer3://`）转发。
2. **已验证可用的官方主协议（支持冷启动 / 热启动 / 前台 / 应用切换）**：
   ```text
   livecontainer://livecontainer-launch?bundle-name=<BUNDLE>&container-folder-name=<UUID>&open-url=<URL_ENCODED_BASE64>
   ```
   - **冷启动 / LiveContainer 主界面**（`LCAppListView.swift:1187-1214`、`LCBootstrap.m:764-890`、`UIKit+GuestHooks.m:542-599`）：解码 Base64 的 `open-url` 并通过 `launchAppUrlScheme` / `LCLaunchExtensionLaunchURL` 在启动场景注入 `UIOpenURLAction`，最终送达 SwiftUI `.onOpenURL`。
   - **热启动 / 前台已运行 LiteLedger**（`UIKit+GuestHooks.m:444-492, 161-172, 502-514`）：`LCHandleControlAppURL` 识别当前运行的 `bundle-name` 与 `container-folder-name` 匹配后，调用 `openUniversalLink` 转发非 HTTP 链接为 `<lcScheme>://open-url?url=<BASE64>`，随后替换为解码后的 `liteledger://...` 触发 `.onOpenURL`。
   - **多开与 Launch App 快捷指令动作**（`LaunchAppExtension/LaunchAppIntent.swift:126-143`）：LiveContainer 自带的 `Launch App` 动作原生支持解析该链接及 `open-url` 参数。
   - **必须规避的编码陷阱**：
     - LiveContainer 使用 `Data(base64Encoded:options:0)`（不忽略换行），苹果快捷指令的「Base64 编码」默认每 76 字符插换行会导致解码返回 `nil`，必须在快捷指令中将换行设为 **「无 (None)」**，再过一次「URL 编码」。
     - `bundle-name` 在 LiveContainer 中对应安装目录 `relativeBundlePath`（可能为 `.app` 目录名而非纯 Bundle ID），因此不能手写猜测，应通过 LiveContainer 内长按轻记 → `Add to Home Screen` → `Copy Launch URL` 获取官方基础链接。
3. **不可作为主入口的协议**：`livecontainer://open-url?url=<BASE64>` 仅在 Guest App 运行中有效；冷启动时 `LCAppListView.swift:1176-1186` 会将其当网页在 `LCWebView` 中打开，不会启动轻记。
4. **App Intents 限制**：iOS 仅注册宿主 App 的 AppIntents 元数据，Guest App 的 `LiteLedgerAppIntents.swift` 在 LiveContainer 下不可被系统快捷指令发现；仅在独立安装版本下可用（方案 C）。

## 2. 内部深链接协议规范

```text
liteledger://capture?source=<shortcut|clipboard|intent>&text=<URL_ENCODED>&platform=<wechat|alipay>&req=<OPTIONAL_ID>
```

- 可选替代字段：`text_b64`（标准 Base64 或 URL-Safe Base64 编码的 UTF-8 文本，兼容特殊字符/换行）。
- **安全与边界**：
  - 仅接受 `host == "capture"`，拒绝任何 `save`/`delete`/`commit` 等写操作语义。
  - 最大文本长度限制为 `4000` 字符（超出时安全截断并附提示）。
  - 检测到 `data:image/` 前缀立即拒绝（禁止经 URL 传图）。
  - 入口先执行敏感信息清洗（银行卡号、身份证号、邮箱、手机号；交易单号先提取供哈希指纹后再脱敏），禁止在日志打印原始 OCR 文本或单号。
  - 短时防重窗口（8 秒内相同 `req` 或相同规范化文本指纹自动去重，防止 LiveContainer 热启动重复投递或用户连击触发两次）。

## 3. 模块架构与复用设计

| 模块 | 文件 | 职责 |
| --- | --- | --- |
| `CaptureModels` | `Recognition/Capture/CaptureModels.swift` | `PaymentPlatform`、`TransactionStatusHint`、`CaptureEntrySource`、`CaptureInput`、`MerchantCategoryRule`、`CategoryMatchSource` |
| `CaptureRouter` | `Recognition/Capture/CaptureRouter.swift` | 解析 `liteledger://capture`、编码解码、长度/图片拦截、请求防重 |
| `CaptureCoordinator` | `Recognition/Capture/CaptureCoordinator.swift` | 管理冷/热启动待处理输入、并发冲突队列保护（不覆盖正在填写的表单）、识别生命周期、幂等保存锁与取消清理 |
| `TextNormalizer` | `Recognition/Parser/TextNormalizer.swift` | 统一换行/全半角、去状态栏与营销噪点、保留跨行键值结构、计算规范化文本指纹 |
| `BillParser` | `Recognition/Parser/BillParser.swift` | 统一本地规则引擎：支付平台、状态/非交易页拦截、原价/优惠/实付多行识别与交叉验算、多金额防盲选、退款/收款/转账/信用还款/借还款区分、商户与备注分离 |
| `MerchantCategoryMatcher` | `Recognition/Parser/MerchantCategoryMatcher.swift` | 4 级分级分类（用户规则 → 历史账单 → 本地关键词 → AI 回退）与商户归一化工具 |
| `DuplicateBillDetector` | `Recognition/Parser/DuplicateBillDetector.swift` | 平台+交易单号哈希指纹（`txh:`）、截图/文本/请求指纹、多信号相似度检测（修正同金额不同商户误判） |
| `RecognitionOrchestrator` | `Recognition/Orchestrator/RecognitionOrchestrator.swift` | 统一编排 `.image` 与 `.text` 输入，串联 4 级分类、脱敏 AI 文本解析、离线门控、异常降级与重复检测 |
| `QuickCaptureConfirmSheet` | `Features/Sheets/QuickCaptureConfirmSheet.swift` | 紧凑型原生 Bottom Sheet 确认面板，支持剪贴板 `PasteButton`、重复预警与查看原账单、字段就地编辑、记住商户分类、防连点确认与撤销提示 |
| `QuickCaptureSettingsView` | `Features/Settings/QuickCaptureSettingsView.swift` | 设置页「快捷记账」配置中心（教程、LiveContainer 助手、6 组脱敏测试样本、剪贴板实测、商户分类规则 CRUD、去重与隐私说明） |

## 4. 存储与迁移策略

- **SwiftData Schema**：保持既有 4 张表（`TransactionRecord`、`BudgetRecord`、`LoanRecord`、`RecurringRuleRecord`）完全不变，**零数据库迁移风险**。
- **Android Schema v4 JSON 备份**：保持既有 JSON 结构不变；快捷记账正式保存沿用 `TransactionSource.ocr`，并在 `externalDedupKey` 写入脱敏指纹（`txh:` / `txt:` / `req:` / `img:`）。
- **用户商户分类规则**：以 Codable JSON 持久化在 `PreferencesStore`（`UserDefaults` 键 `pref_merchant_category_rules_json`），与现有 `customCategories`、`quickTemplates`、`billTags` 保持一致。

## 5. 并发冲突与异常处理矩阵

| 异常场景 | 处理策略 |
| --- | --- |
| 用户正在手动记账 / 编辑详情时收到新快捷指令 | `CaptureCoordinator` 将新输入放入 `queuedInput`，不替换当前 `activeSheet`；在顶部展示非破坏性横幅，用户可选择「查看新账单」或「忽略」 |
| 上一笔快捷记账尚未确认又收到新识别请求 | 若两笔指纹相同则直接防重忽略；若不同则放入 `queuedInput`，面板顶部提示「收到新的快捷记账」，避免覆盖当前未保存编辑 |
| 用户连续快速点击「确认记账」 | `CaptureCoordinator.isSaving` 幂等锁立即置位，二次点击被忽略，写入前再执行一次实时去重检查 |
| 支付失败 / 待支付 / 非有效支付页 / OCR 无结果 | 返回 `isBill = false`，面板展示清晰拦截说明，提供「手动记一笔」或「重新粘贴」，禁止生成无效账单 |
| 无网络 / 未配置 API Key / AI 超时 | 纯本地 1-3 级规则离线完成解析；开启了云端 AI 但超时/断网时自动降级本地并温和提示 |
| 数据库保存失败 | 保留当前草稿与编辑状态不关闭面板，弹出明确错误提示供重试 |
| 取消或下拉关闭 | 若有用户修改先弹二次确认；确认放弃后清理会话临时文本，不写入账单，不保存商户规则 |
