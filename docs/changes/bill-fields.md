# 账单字段重整

状态：已推送 c6e2dcc，33 项单测通过，IPA 已传入 LiveContainer，待真机验收。基线 50bb75c。

## 目标与范围

贯通手记、识别、导入、编辑、查账、统计、备份。支付方式记录渠道，资金来源只存名称。商家原名与别名对应的统一名称可查，交易内容与备注独立。一级消费分类、多选标签，优惠由用户写备注。

## 规则与决策

沿用主题强调色、系统背景、主次文字及分隔色。金额用圆体数字，商家与商品左对齐，支付渠道与来源相邻，次要信息按需展开。保留旧分类 ID 和预算。兼容 v4，新增字段可缺省，旧备注不猜拆。

- 旧「外购」沿用 food_takeout，显示为餐饮。「自做」保留独立预算。商家别名按完整名称忽略大小写匹配，支持更改和删除。消费排行按支出总额，退款另计。
- SwiftData 的 fundingSource 缺失时按旧值映射，空字符串代表用户留空。旧零钱、余额宝分别归微信支付、支付宝，仅有卡种时留空渠道。transactionContent 默认空。原商家与备注保存在 merchant、merchantNote。
- Android Schema v4 追加可选交易字段 fundingSource、transactionContent 和顶层 fundingSources、merchantAliases。导入合并同名别名时保留本机规则。CSV 末尾追加资金来源、交易内容、统一商家名。

## 实施清单

- [x] 模型、存储、备份、别名与统计
- [x] 识别、导入和各录入页面
- [x] 新增回归用例并完成语法与差异检查
- [x] Xcode 编译、运行 LiteLedgerTests、构建并传输 IPA
- [ ] 旧库升级与真机验收

## 验收场景及实测

Windows 对照 HEAD 解析 63 个 Swift 文件，无新增 Tree-sitter 解析错误。git diff --check -- ios 通过，仅有换行符提示。已补充识别、导入、别名统计、备份回读、撤销和旧支付值用例。以下场景待实测。

- 瑞幸订单手记、复制、撤销、识别与导入后逐字段核对。支付截图无扣款账户时应留空。
- 合并门店别名后核对排行、搜索与原名。查看大字号、暗色、键盘和标签换行。
- 用旧版数据库和 v4 备份核实升级、预算与标签，再检查新备份跨端导入。

## 当前交接

基线 50bb75c，代码提交 c6e2dcc。代码涉及 Domain、Data、Recognition、Features 及 LiteLedgerTests 中的五个测试文件。未增删源文件。[GitHub Actions 50771697308](https://github.com/Weirrn/LiteLedger-iOS/actions/runs/50771697308) 完成 XcodeGen、模拟器测试（33 项，0 失败）和 Release 无签名打包。

已核验主程序与 Widget。产物 `ios/build/LiteLedger-c6e2dcc-unsigned.ipa` 共 4,867,315 字节，仅通过 USB 传入 LiveContainer 的 `/Documents/LiteLedger-c6e2dcc-unsigned.ipa`。读回逐字节一致，SHA-256 为 `bf57ade39c0f5a668b4eaa27374ec1c0aa195df3440e067d0c9060d1d5ba2a2d`。下一步在 LiveContainer 导入并核对上述场景。
