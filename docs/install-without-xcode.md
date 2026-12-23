# 不安装 Xcode 安装苏打清理（SodaClean）到 iPhone/iPad

本文说明如何让普通用户在**不安装完整 Xcode**的情况下，使用自己的 Apple ID（免费个人团队即可）为苏打清理（SodaClean）的未签名 IPA 签名并安装到真机。流程可使用 Windows 单文件图形界面（实验性）、`sodaclean-install` CLI 与配套 AI Skill。

- 安装器只负责下载未签名 IPA、签名和安装，不读取、上传或清理手机里的任何 App 数据；数据清理仍只能在已安装的 App 界面内手动操作。
- macOS 是**稳定支持方案**；Windows 是**实验性方案**，已提供图形界面与 CLI 独立实现及预编译产物，但尚未在真实 Windows + iPhone 环境完成端到端验收。Windows 图形界面封装同一套 CLI 参数，Windows 细节隔离在独立平台文件中，不会影响 macOS 构建。

## 1. 方案选择

| 方案 | 支持级别 | 需要安装的电脑侧组件 | 说明 |
| --- | --- | --- | --- |
| [方案 A：macOS](#3-方案-amacos稳定) | 稳定，推荐 | 仅系统自带 `usbmuxd` 与 CLI 自动下载的 `cider` | 不需要 Xcode、Command Line Tools、Homebrew 或 Python |
| [方案 B：Windows 图形界面](#42-图形界面流程推荐普通用户) | 实验性，普通用户推荐 | 图形界面按需检测并提示确认后自动安装 VC++ 运行库、Apple 设备驱动并启动服务；CLI 自动下载 `cider.exe` | 单文件 `SodaClean-Windows-amd64.exe` 已内置安装组件，无需 PowerShell 操作 |
| Windows CLI（进阶） | 实验性 | Apple 设备驱动（iTunes 或 Microsoft Store 的 Apple Devices）、VC++ 运行库与 CLI 自动下载的 `cider.exe` | 单独分发 `sodaclean-install-windows-amd64.exe`，供脚本或高级用户使用 |

两个方案都需要准备：

1. Windows 普通用户从 Release 或 CI 产物下载 `SodaClean-Windows-amd64.exe`；macOS 或 Windows 进阶用户下载对应的 `sodaclean-install` 可执行文件；
2. 一台安装了 iOS 17.0 及以上的 iPhone/iPad、数据线，以及用户自己的 Apple ID。

> 未签名 IPA 由 GitHub Actions 在 macOS runner 上无签名构建。安装器默认会自动获取当前 GitHub 仓库最新正式 Release 中的 IPA 并校验 SHA256，无需手动下载；需要离线或指定文件时仍可手动下载后通过 `--ipa` 安装。

> 本项目不提供 App Store 分发或预签名 IPA。免费 Apple ID 的个人团队由每个用户自己签名，不能共用证书或安装包签名分发。

## 2. 免费 Apple ID 的共同限制

开始前请确认接受以下限制：

- **7 天有效期**：免费个人团队签出的 App 约 7 天后失效。到期前连接设备并运行 `sodaclean-install refresh` 续签；建议每 6 天左右操作一次，不要等到过期。
- **同一时间最多登记 3 台设备**：免费个人团队最多登记 3 台设备，设备登记约 7 天后过期，需要重新登记；不是无限台设备，也不能用一个免费 Apple ID 给多人长期分发。
- **每台设备最多 3 个自签 App**：免费配置描述文件同时最多保留 3 个自签 App，达到上限时需要先删除旧的签名 App。
- **最多 10 个 App ID**：免费个人团队最多注册 10 个 App ID，每个约 7 天后过期；每个不同的 Bundle ID 通常需要单独占用一个 App ID。
- **设备侧手工步骤**：首次连接需在手机上点“信任此电脑”并输入锁屏密码；需要开启开发者模式；首次打开 App 如提示未受信任，需要到“设置 > 通用 > VPN 与设备管理”中信任开发者证书。
- **不能共用证书分发**：每位用户必须使用自己的 Apple ID 登录并签名，不能把别人的签名或账号缓存复制给其他人。
- **Apple 可能调整免费配置策略**：免费账号的证书、App ID 与设备数量限制由 Apple 控制，部分能力需要付费 Apple Developer 账号；付费账号也仍然不能让一个签名无限期或跨设备分发。
- **只能在自己的设备上使用**：免费签名只用于本人设备；请遵守 Apple 开发者协议和当地法律法规。

## 3. 方案 A：macOS（稳定）

### 3.1 准备

1. 从 Release 下载 `sodaclean-install-darwin-arm64`（Apple 芯片）或 `sodaclean-install-darwin-amd64`（Intel 芯片）；如使用手动触发的 CI 构建，可从 `cli-binaries` 产物下载。放入某个目录并增加可执行权限：

   ```sh
   chmod +x sodaclean-install-darwin-arm64
   mv sodaclean-install-darwin-arm64 sodaclean-install
   ```

2. 无需预先下载 IPA：`install` 默认会自动获取当前 GitHub 仓库最新正式 Release 的未签名 IPA 并校验 SHA256；如需离线安装或指定特定构建，可手动下载 `SodaClean-unsigned.ipa` 后使用 `--ipa`。
3. 用支持 USB 数据传输的数据线连接 iPhone/iPad，解锁屏幕；如果手机弹出“信任此电脑”，点“信任”并输入锁屏密码。
4. 确保手机已开启开发者模式：进入“设置 > 隐私与安全性 > 开发者模式”，按提示开启并重启。若尚未显示该菜单，请先执行后面的 `install` 或 `trust`，待系统提示后再开启。
5. 若通过浏览器下载的 CLI 被 macOS 拦截并提示无法验证开发者，可在“系统设置 > 隐私与安全性”中允许打开，或由用户确认文件来源可信后执行 `xattr -dr com.apple.quarantine sodaclean-install`。CLI 不会要求安装 Xcode、Command Line Tools 或 Homebrew；`setup` 自动下载的 `cider` 不经过浏览器 quarantine，不会触发该提示。

### 3.2 执行流程

在终端中按顺序执行（将路径替换为实际路径）：

```sh
# 1. 下载并校验固定版本 cider（也可以跳过，后续命令会自动下载）
./sodaclean-install setup

# 2. 检查 cider、设备连接与 Apple ID 登录状态
./sodaclean-install doctor

# 3. 由用户本人在可交互终端输入 Apple ID 密码和登录验证码
./sodaclean-install login --apple-id you@example.com

# 4. 再次检查登录状态
./sodaclean-install doctor

# 5. 自动获取最新 Release IPA，签名并安装到当前连接的唯一设备
./sodaclean-install install

# 6. 查看安装记录与预计到期时间
./sodaclean-install status
```

说明：

- `setup` 会从固定地址下载 `cider v0.1.6`，校验 SHA256 后放到本机缓存目录；之后每次运行都固定使用该版本。
- `login` 只做交互式登录，**不接收密码命令行参数**。CLI 不保存密码，只由 `cider` 保存登录 token；密码输入不会显示在屏幕上。
- 如果账号下有多个 Team，可在 `install` 时附加 `--team-id <TEAM_ID>`，或先执行 `./sodaclean-install team --team-id <TEAM_ID>` 选择并记住 Team。免费账号通常只有一个个人 Team。
- 如果连接了多台设备，用 `--udid <UDID>` 指定目标；`doctor` 会列出当前发现的所有设备 UDID。
- `install` 未指定 IPA 时会读取 `https://api.github.com/repos/willonboy/SodaClean/releases/latest`，选择最新正式 Release 的未签名 IPA `SodaClean-unsigned.ipa`，从资产 digest、`.sha256` 文件或 `SHA256SUMS` 获取 SHA256 并校验后缓存到本机数据目录；校验不通过或缺少校验值会拒绝安装。
- 需要手动覆盖时，可指定本地文件、下载地址或期望哈希：

  ```sh
  ./sodaclean-install install --ipa ~/Downloads/SodaClean-unsigned.ipa
  ./sodaclean-install install \
    --ipa-url https://example.com/SodaClean-unsigned.ipa \
    --sha256 <SHA256哈希>
  ```

  也可以用环境变量 `SODACLEAN_INSTALL_IPA_URL` 提供默认下载地址；未设置时才会自动使用最新 Release。`--sha256` 在自动模式下会与最新 Release 的校验值比对。

- 若手机首次没有信任电脑，可单独执行 `./sodaclean-install trust`，在手机上点“信任”后再运行 `install`。

### 3.3 首次打开 App

1. 安装完成后，如手机提示“未受信任的开发者”，进入“设置 > 通用 > VPN 与设备管理”，找到你的 Apple ID 开发者证书并选择信任。
2. 如系统要求开启开发者模式，进入“设置 > 隐私与安全性 > 开发者模式”开启并重启设备。
3. 打开苏打清理，按 App 内提示允许“本地网络”权限。之后按 [中文 README](../README.zh-Hans.md) 的使用指南操作。

### 3.4 7 天续签

在签名到期前，用数据线连接设备并解锁，然后执行：

```sh
./sodaclean-install refresh
```

`refresh` 会调用已保存的续签记录，按需重新签名并更新设备上的描述文件或覆盖安装，同时保留 App 内数据。建议先运行 `doctor` 确认设备和 Apple ID 登录状态正常；如果登录已失效，需要由用户本人重新执行 `login --apple-id <邮箱>`。多设备时附加 `--udid <UDID>` 选择目标设备的记录；省略时使用当前激活（最近安装或续签）的设备。需要覆盖 Bundle ID 时可附加 `--bundle-id <Bundle ID>`，覆盖值会写回该设备的记录。

### 3.5 使用 Mac App 图形界面（可选）

`SodaCleanMac` 首次启动时会自动打开“iOS 设备管理”向导；之后可随时从顶部“iOS 设备管理”按钮再次进入，用于新增设备、重装或续签：

- 图形界面封装随 App 内置的安装组件（`setup`、`doctor`、`login`、`install`、`status`、`refresh`），通过 `doctor --json` 与 `status --json --udid <UDID> [--bundle-id <Bundle ID>]` 读取状态，其中 `status` 会检测设备上的实际安装状态（macOS 优先使用 `xcrun devicectl`，不可用时回退到只读的 `cider` 探测），不会只依赖本机安装记录；Release 通用包内置 arm64 与 x86_64 两个架构，Apple 芯片与 Intel Mac 均可运行。无需另外下载安装器或手动选择路径，开发环境可用 `SODACLEAN_INSTALL_CLI` 覆盖。
- 无需手动选择 IPA：安装时会自动获取 GitHub 最新正式 Release 的未签名 IPA 并校验 SHA256；界面不显示或要求填写 Team ID、Bundle ID，应用标识会在首次运行时自动生成并只保存在本机。界面只保留可选的 Apple ID 邮箱设置，Apple ID 仅支持单个账号并可退出登录，选择在线或离线设备后即可安装/重装或一键续签。
- 点击“打开终端登录”会在系统终端打开生成的脚本并运行 `sodaclean-install login`；Apple ID 密码与验证码只在终端输入，图形界面不提供密码输入框，也不保存凭据。
- 每台设备的安装记录保存在本机 `~/Library/Application Support/SodaCleanMac/ios-device-installs.json`，离线设备仍会显示到期状态并在主界面提醒到期；在线设备会根据设备实际检测结果显示“已安装”“未安装”或“无法检测安装状态”，本机记录过期不会覆盖真实检测结果。
- 首次由新 Mac 连接 iOS 采集端时，iPhone 必须解锁并保持苏打清理在前台，在弹出的连接请求中点击允许；配对批准是唯一一次桥接授权，之后这台 Mac 可读取、修改和删除，不再重复弹窗确认。可随时在 iPhone“更多工具 → Mac 管理端接入 → 已授权 Mac”中撤销授权；仅应在可信局域网中使用。

## 4. 方案 B：Windows（实验性）

> 重要：Windows 支持标注为**实验性**。图形界面与 CLI 均已提供 Windows amd64 预编译产物、单元测试和冒烟检查，但尚未在真实 Windows + iPhone 环境完成 Apple ID 登录、签名和安装的端到端验收。如果遇到无法解决的环境或设备问题，请改用方案 A 的 macOS 设备。

### 4.1 准备

1. 从 Release 或 CI 产物下载 `SodaClean-Windows-amd64.exe`（图形界面，已内置安装组件）。未签名 IPA 会在安装时自动从 GitHub 最新正式 Release 获取并校验，无需提前下载。不需要安装 Xcode、Python 或 Go。若 SmartScreen 提示未知发布者，请确认文件来自本项目 Release/CI 后再选择运行，不要关闭安全软件。
2. 进阶用户也可单独下载 `sodaclean-install-windows-amd64.exe` 使用命令行流程；图形界面与该 CLI 使用相同的本机记录与安装结果。
3. 用支持数据传输的数据线连接 iPhone/iPad，解锁屏幕；如弹出“信任此电脑”，点“信任”并输入锁屏密码；在 iPhone 设置中确认已开启“开发者模式”。
4. 无需手动准备运行库或驱动：图形界面会检测 Microsoft Visual C++ 运行库、Apple 设备驱动与 `Apple Mobile Device Service`，并在你逐项确认后自动下载/安装或启动；也可提前从 Apple 官网安装 iTunes，或在 Microsoft Store 安装 **Apple Devices**。

### 4.2 图形界面流程（推荐普通用户）

双击运行 `SodaClean-Windows-amd64.exe`，按向导从顶部到下方操作：

1. **检查组件状态**：在“组件状态”中点击“下载并校验签名组件”，下载固定版本并校验 SHA256。界面不会显示安装路径或内部工具名。
2. **处理环境依赖**：在“环境依赖”中查看缺失或未运行的项目，点击“安装运行库”“安装设备驱动”或“启动服务”。每次操作都会先弹出确认对话框（默认取消），只有点击确认后才会执行，并由 Windows 弹出管理员授权（UAC）或打开 Microsoft Store 页面；随后点击“重新检查”。图形界面不会在后台静默安装系统组件。
3. **登录 Apple ID**：在“Apple ID”中可填写邮箱（可选），点击“打开登录窗口”。Apple ID 区块仅保留单个账号，登录后会显示当前 Apple ID 与“退出登录”按钮。密码与登录验证码只能由你本人在新打开的控制台窗口中输入，图形界面不提供密码/验证码输入框，也不会保存凭据或把凭据写入日志。完成登录后回到图形界面点击“检查登录状态”，界面也会每 2 秒自动检查。
4. **安装**：安装时会自动获取当前 GitHub 仓库最新正式 Release 的未签名 IPA 并校验 SHA256，无需手动选择 IPA；应用标识会在首次运行时自动生成并写入本机设置，界面不显示也不要求填写 Team ID 或 Bundle ID。在“设备”中选择已连接设备，点击底部“安装到选中设备”。首次使用时请在手机上完成信任电脑、开发者模式与证书信任（“设置 > 通用 > VPN 与设备管理”）。
5. **续签与离线记录**：界面按 UDID 保存本机安装记录并显示到期时间；离线设备同样显示状态并在临近到期或过期时提醒。在线设备的安装状态由 `status --json` 检测设备实际结果，界面会显示“已安装”“未安装”或“无法检测安装状态”。连接设备后点击“续签”或“续签选中设备”即可覆盖安装并保留 App 数据。

说明：

- 图形界面会使用本机应用数据目录中的内嵌安装组件与本地记录；删除或移动单个 exe 后重新打开会重新释放内嵌组件，不会影响已保存的安装记录。
- 图形界面打包为单个 exe，不依赖 WebView2 前端，也不显示安装包区块和运行日志；CLI 仍单独分发，需要排障时可在 CLI 终端查看输出。
- 若在驱动、配对或签名阶段反复失败，请停止重试并改用 macOS 方案；不要通过关闭安全软件或替换未知来源的二进制来绕过问题。

### 4.3 CLI 流程（进阶用户）

在 PowerShell 中进入 `sodaclean-install-windows-amd64.exe` 所在目录（路径含空格时使用引号）：

```powershell
# 0. 检查并安装系统依赖（交互确认默认 N；非交互需显式 --yes）
.\sodaclean-install-windows-amd64.exe deps
.\sodaclean-install-windows-amd64.exe deps --install vc-runtime --yes
.\sodaclean-install-windows-amd64.exe deps --install apple-devices --yes
.\sodaclean-install-windows-amd64.exe deps --install apple-service --yes

# 1. 下载并校验 cider v0.1.6（交互终端会询问是否处理缺失依赖）
.\sodaclean-install-windows-amd64.exe setup

# 2. 检查驱动、cider、设备与账号状态（doctor --json 只输出状态，不提示或安装依赖）
.\sodaclean-install-windows-amd64.exe doctor

# 3. 由用户本人在可交互 PowerShell/终端窗口输入 Apple ID 密码与登录验证码
.\sodaclean-install-windows-amd64.exe login --apple-id you@example.com

# 4. 自动获取最新 Release IPA，签名并安装
.\sodaclean-install-windows-amd64.exe install

# 5. 查看状态
.\sodaclean-install-windows-amd64.exe status
```

说明：

- `deps` 会检测 `vc-runtime`（Microsoft Visual C++ 运行库）、`apple-devices`（Apple 设备驱动）与 `apple-service`（Apple Mobile Device Service）；`deps --json` 只输出状态，不会提示或安装。`--install` 在交互终端默认取消，非交互模式必须显式 `--yes`。VC++ 运行库安装包会校验数字签名后请求 UAC；Apple Devices 优先通过 winget 安装 Microsoft Store 版本，失败时打开 Microsoft Store 页面；启动服务同样需要 UAC。
- 其余 `--team-id`、`--udid`、`--bundle-id`、`--ipa`、`--ipa-url`、`--sha256`、`refresh`、`trust` 参数与 macOS 方案一致；不指定 IPA 参数时同样自动使用最新 Release 并校验 SHA256。

## 5. 让 AI 按 Skill 执行

仓库提供 AI Skill：[skills/sodaclean-install/SKILL.md](../skills/sodaclean-install/SKILL.md)。支持 Skill 的 AI 工具可加载该文件，AI 会：

- 先识别 macOS 或 Windows，并分别按稳定方案或实验性方案处理；
- 自动调用 `version`、`setup`、`doctor`、`install`、`status`、`refresh` 等 CLI 命令并检查退出码；
- 在需要输入 Apple ID 密码或登录验证码时暂停，把交互式 `login` 命令交给用户本人在本地终端执行；
- 在需要点“信任”、开启开发者模式或信任证书时提示用户在手机上完成，再继续下一步；
- 明确说明 Windows 为实验性，不夸大未验证的能力。

也可以直接把下面这段话发给 AI：

```text
请读取 skills/sodaclean-install/SKILL.md，按其中的流程帮我在这台电脑上安装苏打清理（SodaClean）。
如果需要输入我的 Apple ID 密码或登录验证码，请只给我命令，让我自己在终端输入，不要让我把密码或验证码发到聊天里。
```

### AI 与凭据安全约定

- Apple ID 密码和登录验证码只能由用户在**本地可交互终端**中输入。
- AI 不得索要、代填、复述或记录密码与登录验证码；不得把 `login` 放进非交互脚本、CI、日志或聊天记录。
- `sodaclean-install` 不提供密码命令行参数；它调用 `cider account login` 时只传 Apple ID 邮箱，不传 `-p` / `--password`。
- 登录态 token 由 `cider` 保存在本机配置目录中；请勿把该目录复制给他人。使用公共电脑后可在确认不再使用时清理本机缓存目录，或运行 `sodaclean-install logout`（在 Mac App 或 Windows 图形界面的 Apple ID 区块也可点击“退出登录”）退出当前账号。

## 6. 文件位置、命令参考与退出码

### 6.1 本机缓存位置

| 内容 | macOS | Windows |
| --- | --- | --- |
| 安装器数据根目录 | `~/Library/Application Support/sodaclean-install/` | `%LOCALAPPDATA%\sodaclean-install\` |
| `cider` 可执行文件 | `<数据根目录>/bin/cider` | `<数据根目录>\bin\cider.exe` |
| 下载的 IPA 缓存 | `<数据根目录>/downloads/ipa/` | `<数据根目录>\downloads\ipa\` |
| 安装/续签记录（按 UDID） | `<数据根目录>/state.json` | `<数据根目录>\state.json` |
| Windows 图形界面设置与安装记录 | — | `%LOCALAPPDATA%\sodaclean-install\gui\` |
| 图形界面内嵌 CLI 释放位置 | — | `%LOCALAPPDATA%\sodaclean-install\bin\sodaclean-install-<哈希>.exe` |
| `cider` 登录与续签缓存 | `~/.config/Cider/` | `%APPDATA%\Cider\` |

测试或高级使用可通过环境变量覆盖：`SODACLEAN_INSTALL_HOME`（CLI 数据根目录）、`SODACLEAN_CIDER_PATH`（指定已有 `cider` 路径）、`SODACLEAN_INSTALL_IPA_URL`（默认 IPA 下载地址）、`SODACLEAN_INSTALL_CLI`（图形界面开发时指定外部 CLI，优先级高于内嵌 CLI）。CLI 的 HTTP 下载遵循系统代理环境变量（如 `HTTPS_PROXY`）。

从旧版 `ztappclean-install` 升级时，CLI 会自动把已有的 `ztappclean-install` 数据根目录迁移到 `sodaclean-install`，已下载的 `cider` 与安装记录会继续保留。`state.json` 按 UDID 保存每台设备的记录；首次写入时会把旧版单条记录格式自动迁移为按设备存储。

### 6.2 子命令

| 命令 | 作用 |
| --- | --- |
| `doctor [--json]` | 检查平台支持级别、cider、设备连接、Apple ID 登录状态、系统依赖与当前是否交互终端；`--json` 只输出状态，不提示或安装依赖 |
| `deps [--json]` | 检测 Windows 系统依赖并输出状态；`--json` 不提示或安装 |
| `deps --install <vc-runtime\|apple-devices\|apple-service> [--yes]` | 逐项确认后处理系统依赖（交互默认取消，非交互必须 `--yes`）；需要时请求 UAC 或打开 Microsoft Store |
| `setup [--force]` | 下载并校验固定版本 cider；已有 cider 无法运行时自动重新下载，`--force` 强制重新下载；交互终端会询问是否处理缺失依赖 |
| `login [--apple-id <邮箱>]` | 仅限可交互终端，由用户本人登录 Apple ID；会先检测依赖并逐项询问 |
| `team --team-id <Team ID>` | 选择并记住当前账号的 Team |
| `trust [--udid <UDID>]` | 配对并信任当前连接的设备 |
| `install [--ipa <路径> \| --ipa-url <地址>] [--sha256 <哈希>] [--udid <UDID>] [--team-id <Team ID>] [--bundle-id <Bundle ID>]` | 未指定 IPA 时自动获取最新正式 GitHub Release 的 IPA 并校验 SHA256（也支持显式覆盖）；交给 cider 签名并安装，同时保存续签记录 |
| `refresh [--udid <UDID>] [--bundle-id <Bundle ID>]` | 为指定或当前激活设备的记录续签并覆盖安装 |
| `status [--json] [--udid <UDID>] [--bundle-id <Bundle ID>]` | 查看指定或当前激活设备的 Bundle ID、来源、预计到期时间，并检测设备上的实际安装状态（`installState`: `installed`/`not-installed`/`unknown`，`detectionMethod`: `devicectl`/`cider`） |
| `version` / `help` | 输出版本或用法 |

默认 Bundle ID 为 `com.zt.appclean`；若该账号下已有冲突的 App ID，可用 `--bundle-id` 指定唯一值。

### 6.3 退出码

| 退出码 | 含义 | 建议处理 |
| --- | --- | --- |
| `0` | 成功 | 继续下一步 |
| `2` | 参数错误 | 按 `help` 修正参数 |
| `10` | 需要用户本人在终端登录 Apple ID | 给出 `login` 命令并等待用户完成，不要索要密码或登录验证码 |
| `11` | 设备问题（未连接、未解锁、未信任、驱动缺失等） | 检查数据线、解锁、信任、开发者模式和 Windows 驱动 |
| `12` | 依赖缺失、依赖自动安装被取消/失败或无法运行 | 检查平台、网络、cider 资源与 Windows 依赖状态；必要时重新运行 `deps` |
| `13` | 下载或 SHA256 校验失败（含最新 Release 查询/校验文件异常） | 检查网络、代理、GitHub Release 状态、IPA 地址与哈希，不要绕过校验 |
| `1` | 其他错误（如签名、选择 Team、保存记录失败） | 阅读完整错误输出后处理，必要时重新 `doctor` |

## 7. 常见问题

### 提示“设备已锁定”

解锁 iPhone 并保持屏幕点亮，重新运行 `trust` 或 `install`。

### 提示未发现设备或设备枚举失败

- macOS：确认使用支持数据传输的数据线，手机已解锁并点“信任”；在 Finder 中确认电脑能看到设备。
- Windows：按第 4.1 节确认 iTunes 或 Apple Devices 已安装，且 `Apple Mobile Device Service` 正在运行，然后重新插拔设备。
- 多台设备同时连接时使用 `--udid` 指定。

### Windows 提示缺少 VCRUNTIME140.dll 或其他运行库错误

在图形界面的“环境依赖”中点击“安装运行库”并确认，或运行 `sodaclean-install-windows-amd64.exe deps --install vc-runtime --yes`；也可手动安装 Microsoft Visual C++ 2015-2022 Redistributable (x64)。安装完成后点击“重新检查”或重新运行 `setup`。如果 `cider` 仍无法运行，请保留完整错误信息并改用 macOS 稳定方案。

### 登录后仍显示未登录或运行失败

先运行 `doctor` 查看账号状态；Apple ID 登录会话失效时，由用户本人重新执行 `login`。如果账号下存在多个 Team，使用 `--team-id` 或 `team` 子命令选择正确的 Team。

### 安装成功但 App 打不开或提示未受信任

进入 iPhone“设置 > 通用 > VPN 与设备管理”，信任你的开发者证书；再检查“设置 > 隐私与安全性 > 开发者模式”是否已开启。若仍失败，解锁手机后重新运行 `install` 查看具体错误。

### 到期后续签失败

确认设备已连接、解锁并处于信任状态，且 Apple ID 登录未失效；检查 `status` 与 `doctor` 输出。必要时由用户本人重新 `login`，再执行 `refresh`；仍无法续签时重新运行 `install`（会使用已下载的 IPA）。

### 安装时报 Bundle ID 冲突或 App 数量上限

使用 `--bundle-id <唯一 Bundle ID>` 更换 Bundle ID；免费 Apple ID 同一时间最多登记 3 台设备、每台设备上最多同时保留 3 个自签 App、账号最多 10 个 App ID。达到设备或 App 数量上限时，请更换设备前等待旧登记过期，或先删除不需要的自签 App。

### 网络无法访问 GitHub

下载 cider、最新 Release IPA 或指定 IPA 地址时如遇网络问题，请配置系统可用的 HTTPS 代理，或手动从官方 Release 下载 IPA 后用 `--ipa <本地路径>` 安装。cider 下载地址与哈希在 CLI 中固定，CLI 不会接受未校验的 cider 替代包；自动获取最新 Release 时会要求 IPA 具备可校验的 SHA256。

## 8. 第三方组件、验证范围与许可

- 签名与设备安装后端使用 [cider-cli](https://github.com/Battzz/cider-cli)（原仓库 `Muonagi/cider-cli`），版本固定为 `v0.1.6`，许可证为 MIT（Copyright 2025 Muonagi）。CLI 在校验 SHA256 后执行：
  - macOS arm64：`cider-aarch64-apple-darwin.tar.gz`，SHA256 `4d2b127fed60e891dcf1a554af05ff175f98f46a4be0dbeefda87f85183d3a9a`
  - macOS amd64：`cider-x86_64-apple-darwin.tar.gz`，SHA256 `da470d9fbdf7b44e1855a9d638ac76703029957e21031e7fc9feadfed03eb98f`
  - Windows amd64：`cider-x86_64-pc-windows-msvc.zip`，SHA256 `417c5d11c701edd27bcc067e5ff46eebc2f9234354858987bebb15c05fa0c00a`
- `sodaclean-install` 为本项目一部分，遵循项目 AGPL-3.0 许可证；它只使用 Go 标准库编译，不引入其他第三方库。
- 本项目与 Apple Inc. 无关联；iPhone、iPad、iOS、macOS、Xcode、iTunes 等为 Apple Inc. 的商标。
- 验证范围说明：
  - CLI 依赖 Go 单元测试覆盖参数、SHA256 校验、下载、解压、登录保护、设备解析、最新 Release IPA 解析与校验、安装/续签流程、依赖检测/确认/安装与退出码；
  - macOS 上已实际验证未签名 IPA 的构建与产物结构、`setup` 下载校验 `cider v0.1.6`、`cider --version`、真实设备枚举，以及 `login` 在非交互环境拒绝执行；完整的 Apple ID 登录、签名与真机安装必须由用户本人使用自己的账号并在解锁设备上完成，尚未在开发环境中执行；
  - Windows 图形界面使用 mygo 原生 UI，不依赖 WebView2；已通过无头界面/模型测试、Windows 交叉编译与单 exe 构建验证，CI 会在 Windows runner 上运行 GUI 单元测试、单 exe 构建与 CLI `doctor --json` / `deps --json` 冒烟检查；真实 Windows + iPhone 环境下的 UAC 依赖安装、Apple ID 登录、签名、安装与续签端到端流程尚未验收；CI 检查不覆盖真实 Apple ID、UAC 交互与设备驱动环境。
