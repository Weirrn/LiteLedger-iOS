# LiteLedger 跨平台云同步与云备份协议规范（v1）

- **状态**：已定稿（Phase 0），优先由 iOS 端落地，Android 端后续按同一规范对接。
- **传输底座**：标准 WebDAV（HTTPS + HTTP Basic Auth），默认预设坚果云（`https://dav.jianguoyun.com/dav/`），同时开放自定义标准 WebDAV 服务器（Nextcloud / Alist / 群晖 NAS 等）。
- **设计红线**：不依赖 WebDAV `LOCK`、不依赖强一致 `If-Match` / `If-None-Match`、不依赖跨文件事务或 `MOVE` 原子性；单目录文件数常年控制在远低于坚果云单次 `PROPFIND` 750 条上限的水平；客户端串行请求、严控 30 分钟请求频次。

---

## 1. 云端目录结构与命名规范

默认根目录 `<root>` 为 `/LiteLedger/`（允许用户在高级设置中自定义子目录）：

```text
<root>/
├── space.json                                      # 空间元信息（纯 UTF-8 JSON）
├── epochs/
│   └── epoch_<epoch4>_<hlcMs>_<deviceId>.llbin     # 代际声明文件（整本恢复时递增）
├── devices/
│   └── dev_<deviceId>.llbin                        # 设备心跳与消费水位（仅本设备写入）
├── ops/
│   └── e<epoch4>_<hlcMs>_<deviceId>_<seq6>.llbin   # 不可变状态增量批次
├── snapshots/
│   └── e<epoch4>_snap_<hlcMs>_<deviceId>_<id8>.llbin  # 不可变周期全量快照
├── attachments/
│   └── <sha256_prefix2>/<sha256>.llbin             # 可选票据图片（内容寻址、按需拉取）
└── backups/
    └── backup_<YYYYMMDD_HHmmss>_<deviceId>_v4.llbak # 独立历史云备份
```

### 命名约束
- `epoch4`：4 位十进制补零整数，如 `0001`、`0002`。
- `hlcMs`：13 位 UTC 毫秒整数（来自批次生成时的 HLC 物理毫秒部分），保证按文件名字典序天然近似按时间递增。
- `deviceId`：稳定设备标识，格式 `<platform>_<8位小写十六进制>`（如 `ios_9f3a2c11`、`and_4b7e0d22`），仅含 `[a-z0-9_]`。
- `seq6`：该设备在当前 `epoch` 内单调递增的 6 位十进制补零序号，如 `000001`。
- **不可变原则**：`ops/`、`snapshots/`、`epochs/`、`attachments/`、`backups/` 下所有文件一经 `PUT` 成功即不可变，绝不原地覆写。

---

## 2. 二进制信封格式（`LLSY` Envelope v1）

所有 `.llbin` 文件均采用统一二进制信封，既支持首版明文压缩 + 完整性校验，又为未来端到端加密预留平滑升级位：

### 2.1 首版默认格式（明文 Gzip + SHA-256，`Flags = 0x01`）

| 偏移 | 长度 | 字段 | 说明 |
| --- | --- | --- | --- |
| 0 | 4 B | `Magic` | ASCII `"LLSY"`（`0x4C 0x4C 0x53 0x59`） |
| 4 | 1 B | `FormatVer` | `0x01` |
| 5 | 1 B | `Flags` | Bit0(`0x01`)=Gzip 压缩；Bit1(`0x02`)=AES-256-GCM 加密。首版固定为 `0x01`（压缩、未加密）；`0x00` 允许未压缩调试载荷 |
| 6 | 2 B | `KeyVer` | 大端 `UInt16`，未加密时固定 `0x0000` |
| 8 | 32 B | `Checksum` | `SHA-256(PayloadBytes)`，校验紧随其后的整个载荷字节流 |
| 40 | N B | `PayloadBytes` | `Flags & 0x01 != 0` 时为标准 RFC 1952 Gzip 压缩的 UTF-8 JSON（附件为压缩/原图片字节） |

### 2.2 未来加密格式预留（`Flags = 0x03`）

- 偏移 0..7 相同，`KeyVer >= 1`；偏移 8..19 为 12 B 随机 `Nonce`；偏移 20..(end-16) 为 AES-256-GCM 密文；最后 16 B 为 GCM `AuthTag`。
- 首版客户端遇到 `Flags & 0x02 != 0`（尚未支持的加密标志）或 `FormatVer > 1` 时，**不得静默丢弃或误解析**，必须返回 `unsupportedEnvelopeVersion` 并提示升级 App。

### 2.3 独立云备份格式（`.llbak`）

为了在不下载整份大备份的前提下实现备份列表预览，`.llbak` 在文件头部采用简单定界 JSON 头 + `LLSY` 信封体：
- 前 4 字节：`Magic("LLBK")`
- 第 4..7 字节：大端 `UInt32` 表示明文 `headerJsonLength`（上限 64 KB）
- 接下来 `headerJsonLength` 字节：UTF-8 JSON 摘要头（仅包含 `backupId`、`createdAtMs`、`deviceId`、`deviceName`、`platform`、`schemaVersion`、`transactionCount`、`loanCount`、`budgetCount`、`recurringCount`、`note`——**不含金额、商家、备注等业务明细**）
- 剩余全部字节：标准 `LLSY` 信封（内部 JSON 兼容现有 Android/iOS **Schema v4** 备份结构，并可附带 `billTags`、`merchantCategoryRules` 等可选扩展键）。

---

## 3. `space.json` 空间元信息

明文 UTF-8 JSON，存放于 `<root>/space.json`：

```json
{
  "app": "LiteLedger",
  "protocolVersion": 1,
  "minReaderProtocolVersion": 1,
  "spaceId": "sp_7c2e9f1a4b8d9012",
  "encryptionMode": "none",
  "createdAtMs": 1798081200000,
  "createdByDeviceId": "ios_9f3a2c11",
  "createdByPlatform": "ios"
}
```

---

## 4. 混合逻辑时钟（HLC）规范

格式严格固定为定长可字典序比较的字符串：

```text
<physicalMs_13digits>:<counter_4digits>:<deviceId>
示例：1798081200123:0000:ios_9f3a2c11
```

### 推进规则
- **本地事件生成 `tick(nowMs, lastHlc, localDeviceId)`**：
  - `pt = max(lastHlc.physicalMs, nowMs)`
  - 若 `pt == lastHlc.physicalMs`，则 `counter = lastHlc.counter + 1`；否则 `counter = 0`。
  - 产出 `HLC(pt, counter, localDeviceId)`。
- **接收远端事件 `receive(nowMs, lastHlc, remoteHlc, localDeviceId)`**：
  - `pt = max(lastHlc.physicalMs, remoteHlc.physicalMs, nowMs)`
  - 若三者相等且等于 `lastHlc.physicalMs` 与 `remoteHlc.physicalMs`，`counter = max(lastHlc.counter, remoteHlc.counter) + 1`；
  - 仅等于 `lastHlc.physicalMs` 时，`counter = lastHlc.counter + 1`；
  - 仅等于 `remoteHlc.physicalMs` 时，`counter = remoteHlc.counter + 1`；
  - 否则 `counter = 0`。
- **全序比较**：先比 `physicalMs`（数值），再比 `counter`（数值），最后按 `deviceId` ASCII 字典序比较。由于 `physicalMs` 固定 13 位、`counter` 固定 4 位补零，直接 ASCII 字符串比较与三元组比较完全等价。

---

## 5. 跨平台数据实体与 Schema 定义

### 5.1 增量批次顶层结构（`SyncBatchDocument`）

```json
{
  "protocolVersion": 1,
  "minReaderProtocolVersion": 1,
  "batchId": "01JGQX8K3P7V2M9N4R5T6W8Y0Z",
  "spaceId": "sp_7c2e9f1a4b8d9012",
  "epoch": 1,
  "deviceId": "ios_9f3a2c11",
  "deviceSeq": 42,
  "createdAtMs": 1798081200123,
  "appPlatform": "ios",
  "appVersion": "1.1.0",
  "records": [ /* SyncEntityRecord[] */ ]
}
```

### 5.2 全量快照顶层结构（`SyncSnapshotDocument`）

```json
{
  "protocolVersion": 1,
  "minReaderProtocolVersion": 1,
  "snapshotId": "snap_01JGQX9A",
  "spaceId": "sp_7c2e9f1a4b8d9012",
  "epoch": 1,
  "createdAtMs": 1798085000000,
  "createdByDeviceId": "ios_9f3a2c11",
  "maxHlc": "1798084999000:0002:ios_9f3a2c11",
  "absorbedOpFiles": ["e0001_1798081200123_ios_9f3a2c11_000042.llbin"],
  "deviceWatermarks": {
    "ios_9f3a2c11": 42
  },
  "records": [ /* 含活跃记录与 90 天内软删 Tombstone */ ]
}
```

### 5.3 通用实体包装（`SyncEntityRecord`）

```json
{
  "entityType": "transaction",
  "entityId": "A3E1F2B0-7D4C-4B21-9A01-23456789ABCD",
  "hlc": "1798081200123:0000:ios_9f3a2c11",
  "revision": 2,
  "baseRevision": 1,
  "isDeleted": false,
  "createdAtMs": 1798080000000,
  "updatedAtMs": 1798081200123,
  "deletedAtMs": null,
  "updatedByDeviceId": "ios_9f3a2c11",
  "resolvedConflictIds": [],
  "payload": { }
}
```

### 5.4 10 类标准 `entityType` 与 `entityId` 规则

| `entityType` | `entityId` 规则 | 所属级别 | 核心 `payload` 字段 |
| --- | --- | --- | --- |
| `transaction` | `TransactionRecord.uid` | 必须同步 | `type`, `cashFlowDirection`, `amountCents`, `currency`("CNY"), `categoryId`, `paymentMethod`, `fundingSource`, `transactionContent`, `merchant`, `merchantNote`, `counterparty`, `loanUid`, `parentTransactionUid`, `timestampMs`, `source`, `externalDedupKey`, `tags`, `attachmentSha256` |
| `budget` | `"\(monthKey)::\(categoryId ?? "ALL")"` | 必须同步 | `monthKey`, `categoryId`, `monthlyLimitCents` |
| `loan` | `LoanRecord.uid` | 必须同步 | `direction`, `counterparty`, `principalCents`, `createdAtMs`, `dueAtMs`, `note`, `paymentMethod`, `linkedExpenseUid`（注：`remainingCents`/`status` 由合并后重算，可选附带供展示参考） |
| `recurring_rule` | `RecurringRuleRecord.uid` | 必须同步 | `title`, `amountCents`, `categoryId`, `paymentMethod`, `dayOfMonth`, `isActive`, `lastPostedMonth` |
| `custom_category` | `CustomCategoryDef.id` | 必须同步 | `name`, `type`, `iconKey`, `colorHex` |
| `bill_tag` | `BillTagDef.id` | 必须同步 | `name`, `colorHex` |
| `merchant_alias` | 归一化原商家小写键 | 必须同步 | `rawKey`, `unifiedName` |
| `payment_catalog` | 固定 `"default"` | 必须同步 | `paymentMethods: [String]`, `fundingSources: [String]`（并集优先策略合并） |
| `quick_template` | `QuickTemplateDef.id` | 可选同步 | `title`, `defaultAmountCents`, `categoryId`, `defaultPaymentMethod`, `iconKey`, `colorHex` |
| `merchant_category_rule` | `"\(transactionType)::\(normalizedMerchant)"` | 可选同步 | `id`, `normalizedMerchant`, `displayMerchant`, `transactionType`, `categoryId`, `updatedAtMs` |

*(注：分类手动排序 `expenseCategoryOrder` / `incomeCategoryOrder` 可作为可选实体 `category_order`，`entityId` 为 `"EXPENSE"` / `"INCOME"`，`payload` 为 `{"categoryIds": [...]}`。)*

---

## 6. 确定性冲突解决规则（双端一致）

1. **相同 `entityId` + 相同或更旧 `hlc`**：直接忽略（幂等）。
2. **不同 `entityId`**：直接插入；若同为 `transaction` 且 `externalDedupKey` 非空且完全相等：
   - 若为 `recurring:<ruleUid>:<monthKey>`：按 `entityId` 字典序保留较小者，自动将较大者标记为软删除。
   - 若为外部导入 `txid:`/`txh:`：不静默删除，写入 `SyncConflictRecord(kind: .duplicateImport)` 提示用户一键去重。
3. **并发编辑同一记录（本地存在未上传 Outbox 修改且收到远端变更，或双端基于同一 `baseRevision` 分叉）**：
   - **删除 vs 修改冲突**：不静默丢弃修改，暂保留未删状态并生成 `SyncConflictRecord(kind: .deleteVsEdit)` 由用户确认。
   - **交易核心财务字段同改**（`amountCents` / `categoryId` / `type` 任一不同）：按 HLC 较大者暂定展示值，并写入 `SyncConflictRecord(kind: .financialFieldConflict)` 由用户确认。
   - **交易非核心字段独立修改**：`tags` 取并集；其余字段（商家/内容/备注/支付方式）按 HLC 较大者胜出。
4. **借还款衍生字段强一致重算**：任意涉及 `loan` 或 `lendRepay`/`borrowRepay` 的合并结束后，必须执行：
   - `repaid = sum(active repayments where loanUid == loan.uid)`
   - `loan.remainingCents = max(0, loan.principalCents - repaid)`
   - `loan.status = loan.remainingCents == 0 ? .settled : .open`
   - 若 `repaid > loan.principalCents`，写入 `SyncConflictRecord(kind: .loanOverRepaid)` 提醒用户核对。
5. **冲突解决广播**：用户在任一设备解决冲突后，生成包含最终状态、更高 `hlc` 且 `resolvedConflictIds` 包含已解决 ID 的新批次；所有设备拉取该批次后自动应用最终状态并关闭本地对应冲突记录。

---

## 7. 代际（Epoch）与整本历史恢复协议

- 普通同步始终处于 `epoch = 1`；目录 `/epochs/` 仅存在 `epoch_0001_...llbin`。
- 当用户执行 **「整本恢复到历史备份」** 时：
  1. 本机先创建本地安全备份；
  2. 本地 `epoch = currentEpoch + 1`，单事务清空业务表并加载备份数据；
  3. 上传新代际基准快照 `snapshots/e<epoch+1>_snap_...llbin`；
  4. 最后上传 `epochs/epoch_<epoch+1>_<hlcMs>_<deviceId>.llbin`（内含 `epoch`、`reason: "full_restore"`、`baseSnapshotFile`、`sourceDeviceName`、`restoredBackupTimeMs`）。
- 其他设备同步第 1 步总是检查 `/epochs/` 的最大 `epoch`：若 `remoteEpoch > localEpoch`，立即暂停常规合并，先自动创建本地安全备份并弹出用户确认（可选择跟随切换到新代际，并可选择保留本机尚未上传的新账单合并进新代际）。

---

## 8. 最小化跨端验证测试向量（Golden Vectors）

实施 Phase 1~2 时，iOS（以及未来 Android）单元测试必须逐字节验证以下固定向量：

1. **向量 V1（HLC 字典序与推进）**：
   - `local = "1798081200000:0000:ios_aaaaaaaa"`, `remote = "1798081205000:0003:and_bbbbbbbb"`, `nowMs = 1798081190000`（本机时钟落后 15 秒）
   - 期望 `receive(...) = "1798081205000:0004:ios_aaaaaaaa"`。
2. **向量 V2（LLSY 未压缩/压缩信封校验）**：
   - 明文 JSON `{"ping":1}`（UTF-8 10 字节 `7b2270696e67223a317d`），`Flags = 0x00` 时：
     - `Magic = 4c4c5359`, `FormatVer = 01`, `Flags = 00`, `KeyVer = 0000`
     - `SHA-256(7b2270696e67223a317d)` 放于字节 8..39，原始 10 字节放于 40..49；篡改任意 1 字节必须解码报错。
3. **向量 V3（借还并发还款重算）**：
   - 借款本金 `50000`（500 元），设备 A 离线还款 `20000`（uid `R1`），设备 B 离线还款 `15000`（uid `R2`）。
   - 无论先合 A 还是先合 B，最终 `remainingCents == 15000`、`status == OPEN`、无冲突。
4. **向量 V4（核心财务字段并发修改冲突）**：
   - 基准记录 `T1(rev=1, amount=3000)`；A 离线改为 `amount=3200`（hlc 较小），B 离线改为 `amount=3500`（hlc 较大）。
   - 合并结果：展示值暂为 `3500`，且生成 1 条 `financialFieldConflict`，保留双方快照 `3200` 与 `3500`。
