# 不安装 Xcode 安装 ZTAppClean 到 iPhone/iPad

本文说明如何让普通用户在**不安装完整 Xcode**的情况下，使用自己的 Apple ID（免费个人团队即可）为 ZTAppClean 的未签名 IPA 签名并安装到真机。流程由 `ztappclean-install` CLI 与配套 AI Skill 完成。

- 安装器只负责下载未签名 IPA、签名和安装，不读取、上传或清理手机里的任何 App 数据；数据清理仍只能在已安装的 App 界面内手动操作。
- macOS 是**稳定支持方案**；Windows 是**实验性方案**，已提供独立实现与预编译产物，但尚未在真实 Windows + iPhone 环境完成端到端验收。两套流程共用同一套 CLI 参数，Windows 细节隔离在独立平台文件中，不会影响 macOS 构建。

## 1. 方案选择

| 方案 | 支持级别 | 需要安装的电脑侧组件 | 说明 |
| --- | --- | --- | --- |
| [方案 A：macOS](#3-方案-amacos稳定) | 稳定，推荐 | 仅系统自带 `usbmuxd` 与 CLI 自动下载的 `cider` | 不需要 Xcode、Command Line Tools、Homebrew 或 Python |
| [方案 B：Windows](#4-方案-bwindows实验性) | 实验性 | Apple 设备驱动（iTunes 或 Microsoft Store 的 Apple Devices）与 CLI 自动下载的 `cider.exe` | 不需要 Xcode；若设备连接或安装失败，请改用 macOS 方案 |

两个方案都需要准备三样东西：

1. 从 Release 或 CI 产物下载的 `ztappclean-install` 可执行文件；
2. `ZTAppClean-unsigned.ipa`（由 GitHub Actions 在 macOS runner 上无签名构建，用户无需自己编译）；
3. 一台安装了 iOS 17.0 及以上的 iPhone/iPad、数据线，以及用户自己的 Apple ID。

> 本项目不提供 App Store 分发或预签名 IPA。免费 Apple ID 的个人团队由每个用户自己签名，不能共用证书或安装包签名分发。

## 2. 免费 Apple ID 的共同限制

开始前请确认接受以下限制：

- **7 天有效期**：免费个人团队签出的 App 约 7 天后失效。到期前连接设备并运行 `ztappclean-install refresh` 续签；建议每 6 天左右操作一次，不要等到过期。
- **同一时间最多登记 3 台设备**：免费个人团队最多登记 3 台设备，设备登记约 7 天后过期，需要重新登记；不是无限台设备，也不能用一个免费 Apple ID 给多人长期分发。
- **每台设备最多 3 个自签 App**：免费配置描述文件同时最多保留 3 个自签 App，达到上限时需要先删除旧的签名 App。
- **最多 10 个 App ID**：免费个人团队最多注册 10 个 App ID，每个约 7 天后过期；每个不同的 Bundle ID 通常需要单独占用一个 App ID。
- **设备侧手工步骤**：首次连接需在手机上点“信任此电脑”并输入锁屏密码；需要开启开发者模式；首次打开 App 如提示未受信任，需要到“设置 > 通用 > VPN 与设备管理”中信任开发者证书。
- **不能共用证书分发**：每位用户必须使用自己的 Apple ID 登录并签名，不能把别人的签名或账号缓存复制给其他人。
- **Apple 可能调整免费配置策略**：免费账号的证书、App ID 与设备数量限制由 Apple 控制，部分能力需要付费 Apple Developer 账号；付费账号也仍然不能让一个签名无限期或跨设备分发。
- **只能在自己的设备上使用**：免费签名只用于本人设备；请遵守 Apple 开发者协议和当地法律法规。

## 3. 方案 A：macOS（稳定）

### 3.1 准备

1. 从 Release 或 CI 的 `cli-binaries` 产物下载 `ztappclean-install-darwin-arm64`（Apple 芯片）或 `ztappclean-install-darwin-amd64`（Intel 芯片），放入某个目录并增加可执行权限：

   ```sh
   chmod +x ztappclean-install-darwin-arm64
   mv ztappclean-install-darwin-arm64 ztappclean-install
   ```

2. 从 Release 下载 `ZTAppClean-unsigned.ipa` 及其 `.sha256` 文件，例如放在 `~/Downloads/ZTAppClean-unsigned.ipa`。若使用 CI 的 `unsigned-ipa` artifact，也同样下载并解压。
3. 用支持 USB 数据传输的数据线连接 iPhone/iPad，解锁屏幕；如果手机弹出“信任此电脑”，点“信任”并输入锁屏密码。
4. 确保手机已开启开发者模式：进入“设置 > 隐私与安全性 > 开发者模式”，按提示开启并重启。若尚未显示该菜单，请先执行后面的 `install` 或 `trust`，待系统提示后再开启。
5. 若通过浏览器下载的 CLI 被 macOS 拦截并提示无法验证开发者，可在“系统设置 > 隐私与安全性”中允许打开，或由用户确认文件来源可信后执行 `xattr -dr com.apple.quarantine ztappclean-install`。CLI 不会要求安装 Xcode、Command Line Tools 或 Homebrew；`setup` 自动下载的 `cider` 不经过浏览器 quarantine，不会触发该提示。

### 3.2 执行流程

在终端中按顺序执行（将路径替换为实际路径）：

```sh
# 1. 下载并校验固定版本 cider（也可以跳过，后续命令会自动下载）
./ztappclean-install setup

# 2. 检查 cider、设备连接与 Apple ID 登录状态
./ztappclean-install doctor

# 3. 由用户本人在可交互终端输入 Apple ID 密码和 2FA 验证码
./ztappclean-install login --apple-id you@example.com

# 4. 再次检查登录状态
./ztappclean-install doctor

# 5. 签名并安装到当前连接的唯一设备
./ztappclean-install install --ipa ~/Downloads/ZTAppClean-unsigned.ipa

# 6. 查看安装记录与预计到期时间
./ztappclean-install status
```

说明：

- `setup` 会从固定地址下载 `cider v0.1.6`，校验 SHA256 后放到本机缓存目录；之后每次运行都固定使用该版本。
- `login` 只做交互式登录，**不接收密码命令行参数**。CLI 不保存密码，只由 `cider` 保存登录 token；密码输入不会显示在屏幕上。
- 如果账号下有多个 Team，可在 `install` 时附加 `--team-id <TEAM_ID>`，或先执行 `./ztappclean-install team --team-id <TEAM_ID>` 选择并记住 Team。免费账号通常只有一个个人 Team。
- 如果连接了多台设备，用 `--udid <UDID>` 指定目标；`doctor` 会列出当前发现的所有设备 UDID。
- 若已下载 IPA 的 `.sha256` 文件，可附加 `--sha256 <哈希>` 让 CLI 在安装前校验文件；也可以直接用下载地址：

  ```sh
  ./ztappclean-install install \
    --ipa-url https://example.com/ZTAppClean-unsigned.ipa \
    --sha256 <SHA256哈希>
  ```

  也可以用环境变量 `ZTAPPCLEAN_INSTALL_IPA_URL` 提供默认下载地址。

- 若手机首次没有信任电脑，可单独执行 `./ztappclean-install trust`，在手机上点“信任”后再运行 `install`。

### 3.3 首次打开 App

1. 安装完成后，如手机提示“未受信任的开发者”，进入“设置 > 通用 > VPN 与设备管理”，找到你的 Apple ID 开发者证书并选择信任。
2. 如系统要求开启开发者模式，进入“设置 > 隐私与安全性 > 开发者模式”开启并重启设备。
3. 打开 ZTAppClean，按 App 内提示允许“本地网络”权限。之后按 [README](../README.md) 的使用指南操作。

### 3.4 7 天续签

在签名到期前，用数据线连接设备并解锁，然后执行：

```sh
./ztappclean-install refresh
```

`refresh` 会调用已保存的续签记录，按需重新签名并更新设备上的描述文件或覆盖安装，同时保留 App 内数据。建议先运行 `doctor` 确认设备和 Apple ID 登录状态正常；如果登录已失效，需要由用户本人重新执行 `login --apple-id <邮箱>`。多设备时附加 `--udid <UDID>`。该命令只刷新最近一次 `install` 记录对应的设备，换设备安装后请重新执行 `install`。

## 4. 方案 B：Windows（实验性）

> 重要：Windows 支持标注为**实验性**。CLI 已提供 Windows amd64 预编译产物、单元测试和 `version` / `doctor` 冒烟测试，但尚未在真实 Windows + iPhone 环境完成 Apple ID 登录、签名和安装的端到端验收。如果遇到无法解决的环境或设备问题，请改用方案 A 的 macOS 设备。

### 4.1 准备

1. 安装 Apple 设备驱动：从 Apple 官网安装 iTunes，或在 Microsoft Store 安装 **Apple Devices**。安装后确认 `Apple Mobile Device Service` 正在运行；安装驱动可能需要管理员确认。
2. 从 Release 或 CI 产物下载 `ztappclean-install-windows-amd64.exe`，以及 `ZTAppClean-unsigned.ipa`。不需要安装 Xcode、Python 或 Go。若 SmartScreen 提示未知发布者，请确认文件来自本项目 Release/CI 后再选择运行，不要关闭安全软件。
3. `cider.exe` 依赖 Microsoft Visual C++ 运行库（`VCRUNTIME140.dll`）。如果执行 `setup` 时提示缺少该 DLL，请安装 Microsoft Visual C++ 2015-2022 Redistributable (x64) 后重试。
4. 用支持数据传输的数据线连接 iPhone/iPad，解锁屏幕；如弹出“信任此电脑”，点“信任”并输入锁屏密码；在 iPhone 设置中确认已开启“开发者模式”。

### 4.2 执行流程

在 PowerShell 中进入文件所在目录，或在命令前写 `.\` 前缀：

```powershell
# 1. 下载并校验 cider v0.1.6
.\ztappclean-install-windows-amd64.exe setup

# 2. 检查驱动、cider、设备与账号状态
.\ztappclean-install-windows-amd64.exe doctor

# 3. 由用户本人在可交互 PowerShell/终端窗口输入 Apple ID 密码与 2FA
.\ztappclean-install-windows-amd64.exe login --apple-id you@example.com

# 4. 签名并安装
.\ztappclean-install-windows-amd64.exe install --ipa .\ZTAppClean-unsigned.ipa

# 5. 查看状态
.\ztappclean-install-windows-amd64.exe status
```

说明：

- 若 `doctor` 提示未发现设备、设备枚举失败或输出驱动建议，请检查 iTunes/Apple Devices 是否安装完成、Apple Mobile Device Service 是否启动、数据线是否支持数据传输，并重新插拔设备后再试。
- 其余 `--team-id`、`--udid`、`--bundle-id`、`--sha256`、`--ipa-url`、`refresh`、`trust` 参数与 macOS 方案一致。PowerShell 中路径含空格时使用引号。
- 若 Windows 在驱动、配对或签名阶段反复失败，请停止重试并改用 macOS 方案；不要通过关闭安全软件或替换未知来源的二进制来绕过问题。

## 5. 让 AI 按 Skill 执行

仓库提供 AI Skill：[skills/ztappclean-install/SKILL.md](../skills/ztappclean-install/SKILL.md)。支持 Skill 的 AI 工具可加载该文件，AI 会：

- 先识别 macOS 或 Windows，并分别按稳定方案或实验性方案处理；
- 自动调用 `version`、`setup`、`doctor`、`install`、`status`、`refresh` 等 CLI 命令并检查退出码；
- 在需要输入 Apple ID 密码或 2FA 时暂停，把交互式 `login` 命令交给用户本人在本地终端执行；
- 在需要点“信任”、开启开发者模式或信任证书时提示用户在手机上完成，再继续下一步；
- 明确说明 Windows 为实验性，不夸大未验证的能力。

也可以直接把下面这段话发给 AI：

```text
请读取 skills/ztappclean-install/SKILL.md，按其中的流程帮我在这台电脑上安装 ZTAppClean。
如果需要输入我的 Apple ID 密码或 2FA 验证码，请只给我命令，让我自己在终端输入，不要让我把密码或验证码发到聊天里。
```

### AI 与凭据安全约定

- Apple ID 密码和双重认证验证码只能由用户在**本地可交互终端**中输入。
- AI 不得索要、代填、复述或记录密码与 2FA 验证码；不得把 `login` 放进非交互脚本、CI、日志或聊天记录。
- `ztappclean-install` 不提供密码命令行参数；它调用 `cider account login` 时只传 Apple ID 邮箱，不传 `-p` / `--password`。
- 登录态 token 由 `cider` 保存在本机配置目录中；请勿把该目录复制给他人。使用公共电脑后可在确认不再使用时清理本机缓存目录，或运行 `<数据根目录>/bin/cider account logout`（Windows 为 `<数据根目录>\bin\cider.exe account logout`）退出当前账号。

## 6. 文件位置、命令参考与退出码

### 6.1 本机缓存位置

| 内容 | macOS | Windows |
| --- | --- | --- |
| 安装器数据根目录 | `~/Library/Application Support/ztappclean-install/` | `%LOCALAPPDATA%\ztappclean-install\` |
| `cider` 可执行文件 | `<数据根目录>/bin/cider` | `<数据根目录>\bin\cider.exe` |
| 下载的 IPA 缓存 | `<数据根目录>/downloads/ipa/` | `<数据根目录>\downloads\ipa\` |
| 安装/续签记录 | `<数据根目录>/state.json` | `<数据根目录>\state.json` |
| `cider` 登录与续签缓存 | `~/.config/Cider/` | `%APPDATA%\Cider\` |

测试或高级使用可通过环境变量覆盖：`ZTAPPCLEAN_INSTALL_HOME`（CLI 数据根目录）、`ZTAPPCLEAN_CIDER_PATH`（指定已有 `cider` 路径）、`ZTAPPCLEAN_INSTALL_IPA_URL`（默认 IPA 下载地址）。CLI 的 HTTP 下载遵循系统代理环境变量（如 `HTTPS_PROXY`）。

### 6.2 子命令

| 命令 | 作用 |
| --- | --- |
| `doctor` | 检查平台支持级别、cider、设备连接、Apple ID 登录状态与当前是否交互终端 |
| `setup [--force]` | 下载并校验固定版本 cider；`--force` 强制重新下载 |
| `login [--apple-id <邮箱>]` | 仅限可交互终端，由用户本人登录 Apple ID |
| `team --team-id <Team ID>` | 选择并记住当前账号的 Team |
| `trust [--udid <UDID>]` | 配对并信任当前连接的设备 |
| `install (--ipa <路径> \| --ipa-url <地址>) [--sha256 <哈希>] [--udid <UDID>] [--team-id <Team ID>] [--bundle-id <Bundle ID>]` | 下载/校验 IPA，交给 cider 签名并安装，同时保存续签记录 |
| `refresh [--udid <UDID>]` | 为最近一次安装记录续签并覆盖安装 |
| `status` | 查看最近一次安装的设备、Bundle ID、来源、预计到期时间 |
| `version` / `help` | 输出版本或用法 |

默认 Bundle ID 为 `com.zt.appclean`；若该账号下已有冲突的 App ID，可用 `--bundle-id` 指定唯一值。

### 6.3 退出码

| 退出码 | 含义 | 建议处理 |
| --- | --- | --- |
| `0` | 成功 | 继续下一步 |
| `2` | 参数错误 | 按 `help` 修正参数 |
| `10` | 需要用户本人在终端登录 Apple ID | 给出 `login` 命令并等待用户完成，不要索要密码或 2FA |
| `11` | 设备问题（未连接、未解锁、未信任、驱动缺失等） | 检查数据线、解锁、信任、开发者模式和 Windows 驱动 |
| `12` | 依赖缺失或无法运行 | 检查平台、网络与 cider 资源 |
| `13` | 下载或 SHA256 校验失败 | 检查网络、代理、IPA 地址与哈希，不要绕过校验 |
| `1` | 其他错误（如签名、选择 Team、保存记录失败） | 阅读完整错误输出后处理，必要时重新 `doctor` |

## 7. 常见问题

### 提示“设备已锁定”

解锁 iPhone 并保持屏幕点亮，重新运行 `trust` 或 `install`。

### 提示未发现设备或设备枚举失败

- macOS：确认使用支持数据传输的数据线，手机已解锁并点“信任”；在 Finder 中确认电脑能看到设备。
- Windows：按第 4.1 节确认 iTunes 或 Apple Devices 已安装，且 `Apple Mobile Device Service` 正在运行，然后重新插拔设备。
- 多台设备同时连接时使用 `--udid` 指定。

### Windows 提示缺少 VCRUNTIME140.dll 或其他运行库错误

安装 Microsoft Visual C++ 2015-2022 Redistributable (x64)（或修复已安装的 VC++ 运行库）后，重新运行 `setup`。如果 `cider` 仍无法运行，请保留完整错误信息并改用 macOS 稳定方案。

### 登录后仍显示未登录或运行失败

先运行 `doctor` 查看账号状态；Apple ID 登录会话失效时，由用户本人重新执行 `login`。如果账号下存在多个 Team，使用 `--team-id` 或 `team` 子命令选择正确的 Team。

### 安装成功但 App 打不开或提示未受信任

进入 iPhone“设置 > 通用 > VPN 与设备管理”，信任你的开发者证书；再检查“设置 > 隐私与安全性 > 开发者模式”是否已开启。若仍失败，解锁手机后重新运行 `install` 查看具体错误。

### 到期后续签失败

确认设备已连接、解锁并处于信任状态，且 Apple ID 登录未失效；检查 `status` 与 `doctor` 输出。必要时由用户本人重新 `login`，再执行 `refresh`；仍无法续签时重新运行 `install`（会使用已下载的 IPA）。

### 安装时报 Bundle ID 冲突或 App 数量上限

使用 `--bundle-id <唯一 Bundle ID>` 更换 Bundle ID；免费 Apple ID 同一时间最多登记 3 台设备、每台设备上最多同时保留 3 个自签 App、账号最多 10 个 App ID。达到设备或 App 数量上限时，请更换设备前等待旧登记过期，或先删除不需要的自签 App。

### 网络无法访问 GitHub

下载 cider、IPA 或 IPA 地址时如遇网络问题，请配置系统可用的 HTTPS 代理或手动下载文件后用 `--ipa <本地路径>` 安装。cider 下载地址与哈希在 CLI 中固定，CLI 不会接受未校验的 cider 替代包。

## 8. 第三方组件、验证范围与许可

- 签名与设备安装后端使用 [cider-cli](https://github.com/Battzz/cider-cli)（原仓库 `Muonagi/cider-cli`），版本固定为 `v0.1.6`，许可证为 MIT（Copyright 2025 Muonagi）。CLI 在校验 SHA256 后执行：
  - macOS arm64：`cider-aarch64-apple-darwin.tar.gz`，SHA256 `4d2b127fed60e891dcf1a554af05ff175f98f46a4be0dbeefda87f85183d3a9a`
  - macOS amd64：`cider-x86_64-apple-darwin.tar.gz`，SHA256 `da470d9fbdf7b44e1855a9d638ac76703029957e21031e7fc9feadfed03eb98f`
  - Windows amd64：`cider-x86_64-pc-windows-msvc.zip`，SHA256 `417c5d11c701edd27bcc067e5ff46eebc2f9234354858987bebb15c05fa0c00a`
- `ztappclean-install` 为本项目一部分，遵循项目 AGPL-3.0 许可证；它只使用 Go 标准库编译，不引入其他第三方库。
- 本项目与 Apple Inc. 无关联；iPhone、iPad、iOS、macOS、Xcode、iTunes 等为 Apple Inc. 的商标。
- 验证范围说明：
  - CLI 依赖 Go 单元测试覆盖参数、SHA256 校验、下载、解压、登录保护、设备解析、安装/续签流程与退出码；
  - macOS 上已实际验证未签名 IPA 的构建与产物结构、`setup` 下载校验 `cider v0.1.6`、`cider --version`、真实设备枚举，以及 `login` 在非交互环境拒绝执行；完整的 Apple ID 登录、签名与真机安装必须由用户本人使用自己的账号并在解锁设备上完成，尚未在开发环境中执行；
  - Windows 已完成交叉编译与测试代码编译检查，真实 Windows + iPhone 端到端流程尚未验收；CI 中的 `smoke-windows` 任务会在 Windows runner 上运行单元测试与 `version` / `doctor` 冒烟检查，但仍不覆盖真实 Apple ID 与设备驱动环境。
