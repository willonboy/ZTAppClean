---
name: sodaclean-install
description: 在不安装完整 Xcode 的情况下，使用用户自己的 Apple ID 将苏打清理（SodaClean）未签名 IPA 签名并安装到 iPhone/iPad（macOS 稳定，Windows 实验性）。当用户要求安装苏打清理、重签/续签真机 App 或排查免 Xcode 安装问题时使用。
---

# 苏打清理（SodaClean）免 Xcode 安装

本 Skill 指导 AI 使用仓库自带的 `sodaclean-install` CLI，在本机调用固定版本 `cider` 完成苏打清理（SodaClean）未签名 IPA 的签名、安装和 7 天续签。它**只负责签名与安装**，不读取、清理或上传手机里的任何 App 数据；数据清理必须由用户在 App 界面中手动完成。

完整使用说明见 `docs/install-without-xcode.md`。CLI 源码位于 `tools/sodaclean-install/`。

## 不可违反的规则

1. **密码与登录验证码只能由用户在本地可交互终端输入。** 绝不向用户索要 Apple ID 密码或登录验证码；绝不把密码/验证码写进命令行参数、脚本、日志、环境变量或聊天记录；绝不通过非交互方式替用户执行 `login`。如果用户已经把密码或验证码发到聊天中，提醒用户立即修改密码，并且不要复述或使用它。
2. **不要要求用户安装完整 Xcode、Command Line Tools、Homebrew 或 Python。** CLI 与固定版本 `cider` 为预编译产物；Windows 仅需 Apple 设备驱动（iTunes 或 Microsoft Store 的 Apple Devices）。
3. **不要混淆两个平台的支持级别。**
   - macOS（`darwin`）是稳定方案，按标准流程执行。
   - Windows 是**实验性**方案，必须明确告知用户尚未完成真实 Windows + iPhone 端到端验收；不得保证成功。若 Windows 在驱动、配对或签名阶段反复失败，建议改用 macOS 方案，不要用未知来源的替代工具。
4. **不要共用证书或账号缓存。** 每个用户必须使用自己的 Apple ID 登录与签名；不要复制 `cider` 配置目录或证书给他人。
5. **不要绕过校验。** 不要修改固定 `cider` 下载地址或 SHA256，不要执行 `setup --force` 之外的替换二进制方案，也不要跳过 IPA 的 `--sha256` 校验（在用户提供哈希时）。
6. **不要自动处理设备上的隐私数据。** 不调用任何数据导出、读取、清理或删除命令；安装完成后只提示用户打开 App 并按 App 界面操作。
7. **系统依赖修改必须由用户逐项明确确认。** Windows 的依赖安装/启动服务会修改系统并触发 UAC 或打开 Microsoft Store；不要替用户默认同意，不要在用户未确认具体依赖时附加 `--yes`，不要绕过 UAC。`--json` 输出与非交互模式不得提示或安装依赖。

## 平台识别

先确认当前系统：

- macOS：`uname -s` 返回 `Darwin`，CLI 文件名通常为 `sodaclean-install` 或 `sodaclean-install-darwin-arm64` / `sodaclean-install-darwin-amd64`。
- Windows：PowerShell 中 `$env:OS` 为 `Windows_NT`，CLI 文件名通常为 `sodaclean-install-windows-amd64.exe`。

找不到 CLI 时，让用户从 Release 或 CI 的 `cli-binaries` 产物下载对应平台文件并放到工作目录。`install` 默认会自动从当前 GitHub 仓库最新正式 Release 获取未签名 IPA 并校验 SHA256，无需用户提前下载 `SodaClean-unsigned.ipa`。不要自行编译或从非官方地址下载未知二进制。

## 免费 Apple ID 限制（需向用户说明）

- 签名约 **7 天**过期，需在到期前连接设备运行 `refresh` 续签（建议每 6 天一次）。
- 同一时间最多登记 **3 台设备**，设备登记约 7 天后过期，需要重新登记；不能用一个免费 Apple ID 给多人长期分发。
- 每台设备最多同时保留 **3 个**免费自签 App；达到上限需先删除不用的自签 App。
- 最多 **10 个 App ID**，每个约 7 天后过期；不同的 Bundle ID 通常各占一个 App ID。
- 首次连接需在手机上点“信任此电脑”并输入锁屏密码；需要开启**开发者模式**；首次打开 App 可能需在“设置 > 通用 > VPN 与设备管理”信任开发者证书。
- 不能共用签名/证书分发；免费配置策略受 Apple 控制，部分能力需要付费账号。
- 只用于用户本人拥有或获授权的设备。

## 标准流程（macOS 稳定方案）

将 `<CLI>` 替换为实际 CLI 路径（例如 `./sodaclean-install`）。

### 1. 检查依赖与设备

```sh
<CLI> setup
<CLI> doctor
```

- `setup` 下载 `cider v0.1.6` 并校验 SHA256，缓存在 `~/Library/Application Support/sodaclean-install/bin/cider`。后续 `login`、`install` 也会自动触发下载。
- `doctor` 应显示 `[OK] cider` 和 `[OK] 发现设备: <UDID>`；Apple ID 显示未登录是正常的，下一步处理。
- 若没有发现设备：让用户用支持数据传输的数据线连接 iPhone/iPad、解锁屏幕并点“信任”，再运行 `doctor`。若出现“设备已锁定”，让用户解锁后重试。
- 若未开启开发者模式，提示用户进入“设置 > 隐私与安全性 > 开发者模式”开启并按提示重启；如果菜单尚未出现，可先运行下一步 `install`/`trust`，待系统提示后再开启。

### 2. 由用户本人登录 Apple ID

向用户给出下面这条命令，并要求用户在自己的本地终端窗口中运行：

```sh
<CLI> login --apple-id <用户邮箱>
```

- 不要由 AI 在后台、管道或非交互 shell 中执行 `login`，也不要读取/捕获用户输入。
- `login` 在非交互终端会以退出码 `10` 拒绝执行，这是预期保护。
- 等待用户明确确认登录完成后，再运行 `<CLI> doctor` 检查账号状态。
- 若账号有多个 Team：运行 `<CLI> team --team-id <TEAM_ID>`，或在 `install` 时保留 `--team-id <TEAM_ID>`。不知道 Team ID 时，让用户查看 Apple Developer 账号或 `cider account list` 输出，不要猜测。

### 3. 签名并安装未签名 IPA

无需让用户提前下载 IPA。直接运行：

```sh
<CLI> install
```

- 默认会查询 `https://api.github.com/repos/willonboy/SodaClean/releases/latest`，选择最新正式 Release 的未签名 IPA（优先 `SodaClean-unsigned.ipa`，兼容旧版 `ZTAppClean-unsigned.ipa`），从资产 digest、`.sha256` 或 `SHA256SUMS` 读取并校验 SHA256 后下载缓存；缺少校验值或校验失败会拒绝安装。
- 仅在用户明确需要离线或指定特定构建时，才手动下载并覆盖 IPA 来源。
- 可选参数：
  - `--ipa <路径>`：使用用户已下载的本地 IPA。
  - `--ipa-url <地址>`：直接下载指定的未签名 IPA（可配合 `--sha256`）。
  - `--sha256 <哈希>`：校验指定 IPA；自动获取最新 Release 时会与 Release 校验值比对。
  - `--udid <UDID>`：连接了多台设备时指定目标。
  - `--team-id <TEAM_ID>`：指定签名 Team。
  - `--bundle-id <Bundle ID>`：默认 `com.zt.appclean`，冲突或用户要求时修改。

执行期间可能需要在手机上点“信任”并输入锁屏密码；提示用户关注手机屏幕。不要同时运行多个设备操作。

### 4. 安装成功后的提示与首次打开

安装成功后运行 `<CLI> status` 查看预计到期时间，并**必须主动提示用户**：

1. 如果打开 App 时提示“未受信任的开发者”，请进入 iPhone/iPad 的“设置 > 通用 > VPN 与设备管理”，找到你的 Apple ID 开发者证书并点击“信任”。
2. 如系统要求，进入“设置 > 隐私与安全性 > 开发者模式”开启并重启。
3. 打开苏打清理，允许“本地网络”权限；后续清理操作必须在 App 界面中由用户亲自确认。

### 5. 7 天续签

在到期前让用户连接并解锁设备，然后运行：

```sh
<CLI> refresh
```

多设备时附加 `--udid <UDID>`，省略时使用当前激活（最近安装或续签）的设备；需要覆盖 Bundle ID 时附加 `--bundle-id <Bundle ID>`。若返回退出码 `10`，让用户重新执行 `login`；若返回 `11`，检查设备是否解锁、连接并已信任。安装或续签过的设备会各自保留一条本机记录，可用 `status --udid <UDID>` 查看。

## Windows（实验性方案）

Windows 流程与 macOS 相同，但必须首先向用户说明：**Windows 为实验性支持，尚未在真实 Windows + iPhone 环境完成端到端验收；失败时建议改用 macOS 稳定方案。**

前置条件：

- 安装 Apple 设备驱动：iTunes 或 Microsoft Store 的 **Apple Devices**；确认 `Apple Mobile Device Service` 正在运行。若未安装，CLI 的 `deps` 可以检测并在逐项确认后处理。
- 普通用户若可自行操作桌面界面，优先建议下载并双击单文件图形界面 `SodaClean-Windows-amd64.exe`（已内置 CLI，无需 PowerShell）：按界面提示逐项确认环境依赖（会触发 UAC/Microsoft Store）、下载签名组件、在打开的登录窗口输入 Apple ID 密码与验证码、自动获取最新 Release 安装包、安装/续签；图形界面会自动生成并本地保存应用标识，不要求普通用户填写 Team ID 或 Bundle ID；Apple ID 区块仅支持单个账号并可退出登录。AI 不得替用户点击 UAC 或输入凭据。
- 使用 CLI 时，直接在 PowerShell 中运行 `sodaclean-install-windows-amd64.exe`；`install` 默认自动获取最新 Release IPA 并校验，无需提前下载 IPA。

步骤（使用 PowerShell，路径与超时异常按实际输出处理）：

```powershell
# 依赖检查；需要逐项确认后才允许安装（交互确认默认 N；非交互必须 --yes）
.\sodaclean-install-windows-amd64.exe deps
.\sodaclean-install-windows-amd64.exe doctor --json
# 仅在用户明确同意安装对应依赖后运行，并让用户处理 UAC / Microsoft Store：
.\sodaclean-install-windows-amd64.exe deps --install vc-runtime --yes
.\sodaclean-install-windows-amd64.exe deps --install apple-devices --yes
.\sodaclean-install-windows-amd64.exe deps --install apple-service --yes
# setup/login 在交互终端也会检测依赖并逐项询问：
.\sodaclean-install-windows-amd64.exe setup
.\sodaclean-install-windows-amd64.exe doctor
# 以下命令必须由用户自己在可交互 PowerShell/终端中运行：
.\sodaclean-install-windows-amd64.exe login --apple-id <用户邮箱>
.\sodaclean-install-windows-amd64.exe doctor
.\sodaclean-install-windows-amd64.exe install
.\sodaclean-install-windows-amd64.exe status
```

- `deps --json` / `doctor --json` 只输出状态，不会提示或安装依赖；支持依赖 ID 为 `vc-runtime`、`apple-devices`、`apple-service`。
- 如 `doctor` 提示未发现设备/枚举失败或给出驱动提示，检查驱动安装与 Apple Mobile Device Service，再重新插拔设备；不要反复盲重试。
- 若 Windows 返回 `11` 且确认驱动正常仍失败，或签名阶段失败，停止重试并建议用户改用 macOS 稳定方案。
- Windows 登录同样只能由用户在本地可交互终端/图形界面打开的登录窗口完成，AI 不得代填密码或登录验证码。

## 退出码与应对

| 退出码 | 含义 | AI 应做什么 |
| --- | --- | --- |
| `0` | 成功 | 继续下一步，必要时运行 `status` 或 `doctor` 验证 |
| `1` | 其他错误（Team、签名、保存记录等） | 阅读完整错误；检查 `doctor`、登录状态和 `status`，不要盲目循环重试 |
| `2` | 参数错误 | 按 `help` 修正命令参数 |
| `10` | 需要用户本人交互登录 Apple ID | 给出 `login --apple-id <邮箱>` 命令，暂停并等待用户在自己的终端完成，绝不索要密码/登录验证码 |
| `11` | 设备问题（未连接、锁定、未信任、Windows 驱动等） | 让用户检查数据线、解锁、点“信任”、开发者模式或 Windows 驱动，再重试一次 |
| `12` | 依赖缺失、依赖自动安装被取消/失败/平台无预编译包/cider 无法运行 | 检查平台与 CLI 对应资源；Windows 先查看 `deps`/`deps --json`，由用户确认后再处理依赖；确认 `setup` 的下载网络和代理；不要换未知 cider 二进制 |
| `13` | 下载或 SHA256 校验失败 | 检查网络、代理、URL 与哈希；绝不绕过校验 |

## 排查与安全提醒

- macOS 若下载的 CLI 被系统拦截：让用户在“系统设置 > 隐私与安全性”中允许打开，或由用户自行确认文件可信后移除 quarantine 属性。
- Windows 若 SmartScreen 提示：仅从本项目 Release/CI 下载后让用户确认运行；不要关闭杀毒软件。
- Windows 图形界面不显示安装路径或内部工具名；不要要求用户手动查找或填写安装器路径。图形界面不提供密码/验证码输入框，登录只在新打开的控制台窗口中完成。
- 不要要求用户把 Apple ID 密码、登录验证码、`~/.config/Cider/accounts.json` 或 `%APPDATA%\Cider\accounts.json` 发到聊天中。
- 不要为了“省时间”自动跳过用户手工确认步骤；设备解锁、信任和开发者模式必须由用户在手机上完成。
- 本 Skill 只负责下载、签名与安装，不操作苏打清理的数据清理协议；安装完成后停止自动化，把后续操作交还给 App 界面。
