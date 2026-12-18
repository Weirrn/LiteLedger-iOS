# iOS 快捷指令与轻点背面配置手册（Shortcuts Setup）

> 说明：自 iOS 15 起，系统仅允许导入经苹果签名（macOS `shortcuts sign`）的 `.shortcut` 文件。为避免提供无法导入的伪文件，本手册给出精确到每一个系统动作与参数的手动配置步骤，约 2 分钟即可完成。

---

## 一、LiveContainer 用户配置（方案 A · 推荐主路径）

适用于通过 LiveContainer 运行 LiteLedger（轻记）的场景，完整支持冷启动、热启动与前台运行。

### 第 0 步：获取本机轻记的 LiveContainer 启动链接

1. 打开 **LiveContainer** 应用。
2. 长按已安装的 **轻记（LiteLedger）** 图标。
3. 选择 **Add to Home Screen（添加到主屏幕）** → 点击 **Copy Launch URL（复制启动链接）**。
4. 得到的链接类似（请以你本机复制的为准，切勿手改 `bundle-name`）：
   ```text
   livecontainer://livecontainer-launch?bundle-name=com.liteledger.ios.app&container-folder-name=XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX
   ```
   *(若使用多开实例，前缀可能为 `livecontainer2://`)*

### 第 1 步：在系统「快捷指令」新建指令

打开系统 **快捷指令** App，点右上角 **+** 新建，命名为 **「轻记快捷记账」**，按顺序添加以下 **7 个动作**：

1. **截取屏幕**（Take Screenshot）
   - 无需修改参数，输出变量为 `屏幕快照`。
2. **从图像提取文本**（Extract Text from Image）
   - 输入自动连接上一步的 `屏幕快照`，输出变量为 `图像中的文本`。
3. **（可选，强烈推荐隐私过滤）替换文本**（Replace Text）
   - 查找：`(?<!\d)(?:\d{4}[\s-]?){3,4}\d{3,4}(?!\d)`
   - 替换为：`[卡号已隐藏]`
   - 输入：`图像中的文本`
   - 展开选项 → 打开 **「正则表达式」**。
4. **URL 编码**（URL Encode）
   - 输入：上一步的 `更新后的文本`（若跳过第 3 步则选 `图像中的文本`）
   - 模式：**编码**
   - 输出变量：`URL 编码后的文本`。
5. **文本**（Text）—— 构造轻记内部链接
   - 填入以下内容（将 `<变量>` 替换为上一步输出）：
     ```text
     liteledger://capture?source=shortcut&text=<URL 编码后的文本>
     ```
6. **Base64 编码**（Base64 Encode）—— 封装给 LiveContainer
   - 输入：上一步的 `文本`
   - 操作：**编码**
   - **关键设置**：点击展开选项，将 **「换行符（Line Breaks）」设为「无（None）」**！（LiveContainer 严格解析无换行 Base64，默认 76 字符换行会导致参数丢失）
7. **URL 编码**（URL Encode）—— 保护 Base64 中的 `+`、`/`、`=`
   - 输入：上一步的 `Base64 编码`
   - 模式：**编码**
   - 输出变量：`URL 编码后的文本 2`。
8. **打开 URL**（Open URLs）*（或选用 LiveContainer 自带的 **Launch App** 动作）*
   - 将第 0 步复制的基础启动链接粘贴进来，并在末尾直接追加 `&open-url=` 及上一步变量：
     ```text
     livecontainer://livecontainer-launch?bundle-name=...&container-folder-name=...&open-url=<URL 编码后的文本 2>
     ```
   - *(也可先放一个「文本」动作拼好完整链接，再交给「URL」+「打开 URL」动作，更便于核对)*

---

## 二、LiveContainer 兼容备用方案（方案 B · 剪贴板导入）

若你的 LiveContainer 版本较旧不支持 `open-url`，或截屏文字极长超过 URL 长度限制，可使用此备用方案（仅 4 步，100% 稳定）：

1. **截取屏幕**
2. **从图像提取文本**（输入：`屏幕快照`）
3. **拷贝至剪贴板**（输入：`图像中的文本`；可展开勾「仅限本地」保护隐私）
4. **打开 URL**：粘贴第 0 步复制的轻记启动链接（若支持 `open-url`，可追加 `&open-url=bGl0ZWxlZGdlcjovL2NhcHR1cmU/c291cmNlPWNsaXBib2FyZA%3D%3D`，即 `liteledger://capture?source=clipboard` 的 Base64，打开后直接弹出剪贴板导入面板；否则打开轻记后在「设置 → 快捷记账」点击 **粘贴并识别** 按钮即可）。

> 提示：轻记使用系统原生 `PasteButton`，点击一次即可完成粘贴，**不会反复弹出系统"允许粘贴"提示框**，也不会在后台偷读剪贴板。

---

## 三、独立安装版本配置（方案 C · 免 Base64）

若你通过独立签名（个人证书 / AltStore 独立安装 / App Store 等）安装了 LiteLedger，可直接二选一：

### 方式 1：使用轻记内置 App Intent（最简单，3 步完成）
1. **截取屏幕**
2. **从图像提取文本**（输入：`屏幕快照`）
3. 添加轻记自带动作 **「识别账单文字」**（搜索「轻记」即可找到），将 `识别文字` 参数设为 `图像中的文本`。

### 方式 2：使用自定义 URL Scheme（4 步）
1. **截取屏幕**
2. **从图像提取文本**
3. **URL 编码**（输入：`图像中的文本`）
4. **打开 URL**：`liteledger://capture?source=shortcut&text=<URL 编码后的文本>`

---

## 四、绑定「轻点两下手机背面」

1. 打开 iPhone 系统 **设置** → **辅助功能** → **触控** → 滑动到底部选择 **轻点背面**。
2. 选择 **轻点两下**（或轻点三下）。
3. 向下滑动至「快捷指令」分组，选中刚刚创建的 **「轻记快捷记账」**。
4. *(iPhone 15 Pro / 16 / 17 用户也可选在「设置 → 操作按钮 → 快捷指令」中绑定同一指令)*。

---

## 五、验证配置是否成功

1. 打开轻记 → **设置** → **快捷记账**，可先使用内置模拟样本确认识别与确认面板工作正常。
2. 打开微信或支付宝任意一笔已完成的账单详情页，**轻点两下手机背面**。
3. 系统完成截屏并自动拉起轻记，弹出 **「确认记账」** 面板并预填实付金额、商户与推荐分类。
4. 若冷启动未带入参数，请检查第 6 步「Base64 编码」的 **换行符是否为「无」**，以及第 0 步的 `bundle-name` 是否直接来自 LiveContainer 的「Copy Launch URL」。
