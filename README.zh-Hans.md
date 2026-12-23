# 苏打清理（SodaClean）

[English](README.md) | 简体中文

苏打清理（SodaClean）是一个基于 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) 的 iOS 应用数据盘点与安全清理工具，由两个配套 App 组成：

- **苏打清理（iOS 采集端）**：在已签名的真机 App 进程内完成容器枚举、扫描、目录浏览、文件读写与清理执行。
- **苏打清理 Mac（macOS 管理端）**：通过局域网向 iOS 采集端发送指令，集中完成容器列表、扫描概览、目录树浏览、文件预览、备份恢复、清理与删除统计。

典型使用场景：在不删除聊天记录、账号、支付数据等核心数据的前提下，只清理微信、钉钉、支付宝等 App 中可再生的缓存、临时文件与日志。

**项目目的**：开发苏打清理的目的是定位并删除 App 产生的冗余缓存文件，释放手机磁盘空间。它不是通用文件管理器、数据提取或取证工具，也不是远程管理或自动化平台；请仅将其用于清理可安全再生的缓存、临时文件与日志，不要用于导出、分析或迁移聊天记录、账号、支付等敏感数据。

**使用限制声明**：本项目仅用于技术研究与学习交流，严禁任何形式的商业使用，包括但不限于销售、付费服务、商业部署、商业产品集成或以本项目提供商业支持。

> **重要提示**
>
> - 本项目仅用于你本人拥有或已获得明确授权的设备与数据，请勿用于未经授权的设备。
> - 删除操作不可恢复。使用前请先完成整机加密备份与聊天记录备份，并在“可删除项”或目录树中先备份、再删除。
> - 本项目不提供 root 权限，不绕过 Keychain、TCC、数据保护或系统完整性校验，也不能读取其他 App 的 Keychain 条目。
> - 本项目依赖未公开系统接口与上游沙盒逃逸能力，系统更新修复相关漏洞后可能失效；请自行评估使用风险。
>
> 更完整的平台限制、能力边界与安全清单见 [IMPORTANT_NOTES.md](IMPORTANT_NOTES.md)。

## 目录

- [能力概览](#能力概览)
- [适用系统范围](#适用系统范围)
- [构建与签名](#构建与签名)
- [免 Xcode 安装（CLI + Skill）](#免-xcode-安装cli--skill)
- [使用指南](#使用指南)
- [安全授权](#安全授权)
- [安全边界与删除策略](#安全边界与删除策略)
- [数据保存位置](#数据保存位置)
- [为什么数据清理不提供 CLI 或 MCP](#为什么数据清理不提供-cli-或-mcp)
- [通信协议](#通信协议)
- [项目结构](#项目结构)
- [测试](#测试)
- [常见问题](#常见问题)
- [已知限制](#已知限制)
- [许可协议与致谢](#许可协议与致谢)

## 能力概览

### iOS 采集端（苏打清理）

- **自动连接与容器发现**：启动后自动连接 `com.apple.siri.VoiceShortcuts.xpc` 并枚举 App 主容器（仅展示 `/private/var/mobile/Containers/Data/Application` 下的 App 类别沙盒），失败自动重试最多 3 次，仍失败时提供手动重试按钮；首页直接展示按占用排序的应用列表，不默认选中或扫描某个应用。
- **应用识别**：依次尝试容器元数据、`LSApplicationWorkspace` 本地化名称；受限系统上从容器目录结构（`Saved Application State`、`Preferences`、`SplashBoard`、`HTTPStorages`、`Caches`、`Application Support`）推断 Bundle ID，并映射常见应用中英文名称；无法识别的容器显示 UUID。
- **应用明细与清理**：点击应用进入目录明细页，集中展示应用维度清理统计、扫描概览、可删除项、导出报告入口与目录树；支持批量删除、快捷删除、导出扫描报告 JSON、导出删除记录与规则草稿，以及导出单个候选目录。
- **App Group 数据统计**：枚举应用时自动把归属该应用的 App Group 容器附加到应用上，其占用合并计入应用磁盘大小（与 iOS 设置口径一致），并在扫描目录树中作为不可删除的 `App Group` 顶层分组展示，共享缓存与文件同样可查看和清理。
- **懒加载目录树**：按需展开子目录并加载直接文件，显示符号链接目标、数据库标记、创建时间与修改时间；支持折叠/展开与滚动优化。
- **应用内文件预览**：点击常见类型文件通过系统 Quick Look 预览（文本、图片、PDF、音视频、HTML 等，4 MB 分块读取到临时目录，单文件预览上限 512 MB）；预览弹层带可见关闭按钮；无法内嵌预览的类型提供“用其他 App 打开”。
- **本机操作与远程操作一致**：iOS 本机界面可直接完成连接、枚举、扫描、可删除项子页面、目录树快捷删除与预览；设备连接、Mac 管理端接入、全局统计与运行日志收敛在应用列表右上角“更多工具”中；同时通过内嵌的加密桥接服务（协议 v2，默认端口 `18787`，被占用时自动切换随机端口并在界面显示）接受已明确配对的 Mac 管理端指令。
- **后台保活**：通过 `UIBackgroundModes: audio` 与循环播放静音音频尽量保持后台运行，降低切后台后被立即挂起的概率（低电量或系统资源紧张时仍可能被回收）。
- **监听自恢复**：监听失败自动退避重试最多 3 次，仍失败时显示“重试监听”按钮；App 回到前台会自动恢复监听。

### macOS 管理端（苏打清理 Mac）

- **发现与连接**：通过 Bonjour（`_sodaclean._tcp`）自动发现局域网内的 iOS 采集端；也可手动输入 iOS 页面显示的 `设备 IP:端口`（默认端口 `18787`）。连接后依次执行 `ping`、设备 `connect`、容器枚举与首个容器自动扫描。
- **iOS 安装与设备管理**：首次启动时打开“iOS 设备管理”向导，通过 JSON 输出封装本机 `sodaclean-install` CLI（`setup`、`doctor`、`login`、`install`、`status`、`refresh`）；之后可随时从顶部“iOS 设备管理”进入同一页面。支持已连接与离线设备列表、本地按 UDID 保存安装记录与签名到期提醒、自动获取并校验 GitHub 最新 Release 的未签名 IPA；自动生成并仅在本机保存应用标识，不要求用户填写 Team ID 或 Bundle ID；仅保留可选 Apple ID 邮箱，以及安装/重装和一键续签。Apple ID 密码与验证码只通过生成的登录脚本在系统终端输入，App 不提供密码输入框也不保存凭据；账号区域仅支持单个 Apple ID 账号，显示当前已登录邮箱、支持退出登录，内部 Team 标识不会展示给用户。
- **容器列表**：仅显示 App 主容器，逐个通过远程 `size` 指令统计磁盘占用（合并归属 App Group 数据），两端列表按占用大小倒序排列；侧栏显示当前 App 在本机的已删大小。
- **目录树**：点击目录懒加载子目录与直接文件（含符号链接目标、数据库标记、创建/修改时间）；每行支持勾选多选，按住 Shift 点击可连续选择；勾选任意层级目录会将其下所有目录与文件显示为已选；固定顶层沙盒目录也可勾选，但目录本身不会被删除。
- **批量操作**：多选后可在目录树上方批量预览、批量读取到 Mac、批量备份目录、批量删除选中的目录与文件（目录和文件可混合）；右击菜单同样提供对应入口。
- **快捷删除**：目录与文件行右侧均提供垃圾桶按钮，二次确认后删除并自动重新扫描；沙盒固定目录本身禁用。
- **本机预览**：双击文件行或点击眼睛图标打开。图片、文本、视频、HTML 在 App 内直接预览，其他格式或解码失败回退 macOS Quick Look；小文件默认只驻留内存，大文件与视频/Quick Look 临时文件写入临时目录并在重新预览、断开连接或退出 App 时清理；预览中可用方向键切换同级文件，Esc 关闭。
- **备份与恢复**：右击目录可“备份此目录”“恢复最新备份”或“查看备份记录...”，支持对整个目录树（含普通文件、空目录、嵌套目录、符号链接目标与数据库文件）分块备份与完整写回；恢复前会校验备份归属、路径安全性与清单大小。
- **两层删除统计**：详情区顶部展示“真机总清理空间”与“当前 App 本机已删”，持久化到本机 JSON 文件。
- **可删除项与规则源**：默认只展示规则命中的文件与目录，支持勾选、二次确认后执行清理并自动重新扫描；规则库卡片内可展开“编辑规则 URL”，添加、启用、禁用或删除在线规则源。
- **其他**：扫描报告 JSON 保存到 Mac；顶部“运行日志”按钮查看运行日志；删除与重新扫描期间详情区显示加载遮罩与进度动画。

### 双端共同能力

- **系统应用高风险提示**：Bundle ID 以 `com.apple` 开头的系统应用会在容器列表与详情区标记为“系统应用 · 高风险”，并在清理、目录树快捷删除与批量删除的确认弹窗中提示系统应用不建议清理或删除；确认按钮会标注高风险，需再次确认后才会执行。
- **国际化**：简体中文与英文界面，随系统语言切换；不支持的系统语言回退英文；本地网络权限弹窗说明同步本地化。内部日志、协议字段和代码标识保持英文。
- **统一协议**：TCP 上的 Bridge v2 加密帧；握手与 iPhone 配对完成后，帧内请求包含 `id` / `command` / `params`，响应包含 `id` / `ok` / `result` 或 `error`。

## 适用系统范围

| 项目 | 要求与说明 |
| --- | --- |
| 构建环境 | macOS 与 Xcode；工程包含已生成的 `SodaClean.xcodeproj`，修改 `project.yml` 后需要 XcodeGen 重新生成；`SodaCleanMac` 构建阶段会内置安装组件，需要 Go 1.22+，Release 通用包会同时内置 arm64 与 x86_64 架构。构建 Windows 图形界面还需要符合 `tools/sodaclean-install-gui/go.mod` 的 Go 工具链（Go 1.27.3，使用 `mygo` v0.11.1）；CLI 仍只使用 Go 1.22+ 标准库。开发与验证环境为 macOS 26.6.2、Xcode 27.1。 |
| macOS 管理端运行环境 | macOS 14.0 及以上；开发验证使用 macOS 26.6.2。 |
| iOS 采集端运行环境 | 最低部署版本 iOS 17.0；支持 iPhone 与 iPad 真机。必须在已签名的真机 App 进程内运行。 |
| 真机验证情况 | 已在 iPhone 13（iOS 17.4.1）验证自动连接、容器枚举（数百个 App 容器）与扫描完成；开发期间也在 iOS 27.2.1 真机完成过连接与扫描验证。系统补丁状态会影响可用性。 |
| 模拟器 | 仅用于编译、界面、协议与单元测试；模拟器不包含真机 XPC 服务、沙盒守护进程与私有框架，无法完成沙盒逃逸授权与真机容器枚举。 |
| 免 Xcode 安装（普通用户） | macOS 为稳定方案：使用预编译的 `sodaclean-install` 与 `cider`，无需 Xcode、CLT 或 Homebrew；Windows amd64 为实验性方案：推荐普通用户使用单文件 `SodaClean-Windows-amd64.exe` 图形界面（内置 CLI），可检测 VC++ 运行库、Apple 设备驱动与服务，并仅在逐项确认且通过 Windows UAC 授权后安装；尚未在真实 Windows + iPhone 环境完成端到端验收。详见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。 |
| Windows / Linux（App 本体） | 不支持构建或运行 iOS 采集端与 macOS 管理端；App 本体依赖私有框架、XPC 与 Apple 平台签名机制。Windows 仅可通过实验性安装器图形界面或 CLI 参与签名与安装流程。 |
| 网络与权限 | iOS 与 Mac 需处于同一局域网；iOS 首次监听需允许“本地网络”权限；真机需信任开发者证书并开启开发者模式。 |
| 签名 | 需要 Apple 开发者签名；普通用户可通过免 Xcode 安装流程使用自己的免费 Apple ID 个人团队签名（约 7 天过期需 `refresh` 续签；同一时间最多登记 3 台设备、每台设备最多 3 个自签 App、最多 10 个 App ID，不能共用证书分发）。长期使用可考虑付费 Apple Developer 账号。 |

## 构建与签名

### 1. 准备工程

```sh
git clone <你的仓库地址> SodaClean
cd SodaClean
open SodaClean.xcodeproj
```

仓库已经包含生成好的 Xcode 工程。如需修改 `project.yml`（例如文件列表、target 或构建配置），先安装 XcodeGen 再重新生成：

```sh
xcodegen generate
open SodaClean.xcodeproj
```

工程包含两个 App scheme：`SodaClean`（iOS 采集端）与 `SodaCleanMac`（macOS 管理端），并分别附带测试 target `SodaCleanTests` 与 `SodaCleanMacTests`。

### 2. 配置签名并安装到真机

1. 在 Xcode 中选中 `SodaClean` target，进入 `Signing & Capabilities`。
2. 选择你自己的 `Team`，并将 `Bundle Identifier` 修改为唯一值（默认 `com.zt.appclean`；如与已有 App ID 冲突请替换）。
3. 将一台 iOS 17.0 及以上版本的真机连接到 Mac，选择该设备运行。
4. 首次安装后按系统提示信任开发者证书；如系统要求，开启“设置 → 隐私与安全性 → 开发者模式”并重启设备。
5. 在 Mac 上直接运行 `SodaCleanMac` scheme 并构建安装即可；若移动了 App 位置，请在系统提示时允许其访问本地网络。

> 免费 Apple ID 也可签名安装，但签名 7 天后过期，需要重新构建或续签；重装前注意备份 `SodaCleanMac` 的本地删除统计与备份目录（如需要保留）。如果本机不安装完整 Xcode，请直接使用下一节的免 Xcode 安装流程。

### 3. 命令行构建

```sh
# iOS 模拟器编译验证（不需要签名）
xcodebuild -project SodaClean.xcodeproj -scheme SodaClean \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/SodaClean-dd \
  CODE_SIGNING_ALLOWED=NO build

# iOS 真机构建（替换为你的 Team ID 与签名方式）
xcodebuild -project SodaClean.xcodeproj -scheme SodaClean \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/SodaClean-device-dd \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> CODE_SIGN_STYLE=Automatic build

# macOS 管理端构建
xcodebuild -project SodaClean.xcodeproj -scheme SodaCleanMac \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath /tmp/SodaCleanMac-dd \
  CODE_SIGNING_ALLOWED=NO build

# Windows 单文件图形界面 + CLI 构建（Go 1.27.3；输出 SodaClean-Windows-amd64.exe 与 CLI 到 dist/）
bash tools/sodaclean-install-gui/scripts/build-windows.sh
```

说明：

- 真机构建需要配置有效的 `DEVELOPMENT_TEAM` 与签名；`CODE_SIGNING_ALLOWED=NO` 仅用于模拟器或本机编译验证。
- Windows 图形界面构建会先将最新 Windows CLI 嵌入 `SodaClean-Windows-amd64.exe`；`tools/sodaclean-install-gui/bundle/` 中的内嵌 CLI 二进制与 `dist/` 产物均已加入 `.gitignore`。
- `FPCarrier` 优先从本应用 `Documents` 目录的书签提取 FileProvider 标识，无需登录 iCloud Drive；自身书签不可用时回退到 `/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs` 书签。

## 免 Xcode 安装（CLI + Skill）

普通用户无需安装完整 Xcode 即可在 iPhone/iPad 上安装 SodaClean：

- **安装器**：`tools/sodaclean-install/` 提供 Go 编写的单文件 CLI，支持 `doctor`、`deps`、`setup`、`login`、`logout`、`team`、`trust`、`install`、`refresh`、`status`、`version` 等子命令；`doctor --json`、`deps --json` 与 `status --json [--udid <UDID>] [--bundle-id <Bundle ID>]` 提供稳定的机器可读输出且不会提示或安装依赖，`refresh` 支持 `--udid` 与 `--bundle-id`，并按 UDID 在 `state.json` 中保存安装记录；`status` 会检测设备上的实际安装状态（`installed`/`not-installed`/`unknown`，macOS 使用 `devicectl`，不可用时回退到只读 `cider` 探测），不只依赖可能过期的本机记录；仅使用 Go 标准库。`install` 未指定 `--ipa` 或 `--ipa-url`（且未设置 `SODACLEAN_INSTALL_IPA_URL`）时，会自动查询 `willonboy/SodaClean` 最新正式 GitHub Release，选择未签名 IPA `SodaClean-unsigned.ipa`，从资产 digest、`.sha256` 文件或 `SHA256SUMS` 获取并校验 SHA256，复用已校验的本地缓存；仍保留显式 `--ipa`/`--ipa-url` 供高级用户覆盖。Windows 下 `deps` 检测 Microsoft Visual C++ 运行库、Apple Devices 驱动与 `Apple Mobile Device Service`，仅在明确确认后安装（非交互模式必须 `--yes`），按需请求 UAC，并校验 Microsoft 安装包的数字签名。
- **Mac App 图形界面**：苏打清理 Mac 的首次启动“iOS 设备管理”向导与顶部常驻入口封装该 CLI，用于首次安装、新增设备、重装与续签；本地按 UDID 保存安装记录，离线设备也会显示到期状态并提醒；在线设备显示设备实际检测到的安装状态。App 已内置安装组件，无需另外下载或手动选择路径。
- **Windows 图形界面（实验性）**：`tools/sodaclean-install-gui/` 使用 `mygo` 原生 UI 构建单文件 exe（不使用 WebView2 或网页前端），内置 CLI 并在运行时释放，CLI 仍单独分发给高级用户。中文向导沿用 Mac 端流程（组件状态、环境依赖、设备、Apple ID 与底部操作栏），不显示安装包区块和运行日志，自动获取 GitHub 最新 Release 安装包，不要求用户选择 IPA 路径、下载地址或 SHA256，界面不显示内部工具名或安装路径。Apple ID 区块仅支持单个已登录账号，并提供退出登录操作。依赖处理与任何系统修改都需要先逐项确认（默认取消）并通过 Windows UAC 授权；Apple ID 密码与验证码只能由用户在新打开的控制台窗口中输入，不进入图形界面输入框、日志或命令行参数。本地按 UDID 保存安装记录，离线设备同样显示到期状态并可一键续签；在线设备显示设备实际检测到的安装状态。
- **签名后端**：固定版本 `cider v0.1.6`，由 CLI 下载并校验 SHA256 后执行，不需要 Xcode 工程；支持免费 Apple ID 登录、创建描述文件、签名、安装和续签。
- **AI Skill**：`skills/sodaclean-install/SKILL.md`，引导 AI 按平台执行安装流程；涉及 Apple ID 密码和登录验证码时只把交互式 `login` 命令交给用户本人，在本地终端输入，AI 不收集、不代填、不记录。Mac App 与 Windows 图形界面遵循同样约束：登录会打开生成的终端/控制台脚本执行交互式 CLI 登录，命令参数只包含 Apple ID 邮箱。
- **未签名 IPA 与二进制**：`.github/workflows/release-unsigned-ipa.yml` 在 macOS runner 上无签名构建 `SodaClean-unsigned.ipa`，交叉编译 macOS arm64/amd64 与 Windows amd64 的 CLI，并在 Windows runner 上测试和构建单文件 Windows 图形界面；打 `v*` 标签时上传 Release（包含 `SodaClean-Windows-amd64.exe`、CLI 二进制与校验和），手动触发时保留为 Actions artifacts。
- **使用说明**：[docs/install-without-xcode.md](docs/install-without-xcode.md)，包含 macOS 稳定方案、Windows 实验性图形界面/CLI 方案（含依赖检测与自动安装规则）、凭据安全、免费账号限制、常见错误与第三方许可。

平台支持边界：

| 平台 | 支持级别 | 说明 |
| --- | --- | --- |
| macOS（`darwin`） | 稳定 | 使用系统自带 `usbmuxd`，CLI 自动下载并校验 `cider`；无需 Xcode、CLT、Homebrew 或 Python |
| Windows（`windows`） | 实验性 | 已提供 amd64 单文件图形界面 `SodaClean-Windows-amd64.exe`（内置 CLI）与单独分发的 CLI 二进制；图形界面可在逐项确认并通过 UAC 授权后安装 VC++ 运行库、Apple Devices 驱动与启动 Apple Mobile Device Service；尚未在真实 Windows + iPhone 环境完成端到端验收，失败时请改用 macOS 方案 |

> 安装器只负责签名与安装，不读取或清理手机数据；数据清理仍必须在 App 界面中由用户手动确认。免费 Apple ID 约 7 天过期，请连接设备运行 `sodaclean-install refresh` 续签；同一时间最多登记 3 台设备、每台设备最多保留 3 个免费自签 App、最多 10 个 App ID，且不能共用证书分发。

## 使用指南

### 开始前的准备

1. 用 Finder 做一次加密的本地完整备份并确认可恢复；聊天类 App 再使用官方客户端备份聊天记录；确认支付宝等账号可在另一台设备正常登录与验证。
2. 从多任务界面划掉待清理的目标 App，确保数据库没有正在写入；清理期间不要重新打开它。
3. 确保 iPhone 与 Mac 连接到同一个局域网（关闭会隔离客户端的访客 Wi-Fi 或 AP 隔离）。
4. 仅在可信局域网中使用。iOS 采集端与 Mac 管理端首次连接时，由 iPhone 弹出连接请求并由用户点击允许；之后使用加密且双向认证的会话。配对批准后该 Mac 可读取、修改和删除，可随时撤销授权；不要把端口暴露到公网。

### 第一步：启动 iOS 采集端

1. 在真机上打开 `SodaClean`，首次启动时按提示允许“本地网络”权限。
2. App 会自动连接 `VoiceShortcuts.xpc` 并枚举 App 主容器；失败会自动重试最多 3 次。首页应用列表展示本地化应用名称、Bundle ID 与占用大小；设备系统信息（`os=... build=... uid=...`）、枚举与扫描状态、Mac 管理端接入信息可在右上角“更多工具”中查看。
3. 在“更多工具”的“Mac 管理端接入”区域确认以下信息：
   - 监听状态与监听端口（默认 `18787`，被占用时以界面显示为准）；
   - Bonjour 名称（`SodaClean-设备名`）；
   - 设备地址（如 `192.168.x.x:18787`）。
4. 建议保持 App 在前台运行。App 使用后台音频保活尽量保持监听，但系统低电量或资源紧张时仍可能挂起进程。
5. 如果自动连接或枚举失败，在“更多工具”中点击手动“连接 VoiceShortcuts.xpc”“枚举已安装应用容器”或“重试监听”按钮，并展开运行日志查看具体原因。

### 第二步：连接 Mac 管理端

1. 在 Mac 上打开 `SodaCleanMac`。
2. 等待“发现的设备”列表出现以 `SodaClean-` 开头的 iOS 采集端，点击连接。
3. 如果网络禁止组播或 Bonjour 发现不到，在顶部手动填写 iOS 页面显示的 `设备 IP:端口`，点击“连接并授权”。注意真机上不要填写 `127.0.0.1`。
4. 连接成功后 Mac 会先执行 `ping`，再调用设备 `connect`，随后自动枚举 App 容器、逐个计算占用大小，并自动扫描首选容器（已安装微信时优先选择微信主容器）。

### 第三步：在 Mac 上盘点与清理

1. **选择容器**：在左侧按占用大小查找目标 App（如微信、钉钉、支付宝对应的主容器），点击切换后会自动重新扫描并在右侧展示概览、可删除项入口与目录树。
2. **查看概览**：确认总占用、文件数、目录数、数据库文件数，以及顶部“真机总清理空间”“当前 App 本机已删”统计。
3. **查看可删除项**：点击“打开可删除项”，默认只列出规则命中的文件与目录。没有远程规则时回退到内置通用规则（目录名不区分大小写匹配 `caches`、`cache`、`tmp`、`temp`、`logs`、`log`、`.cache`、`.tmp`）；可在“规则库 → 编辑规则 URL”中添加或替换自己的 HTTPS 规则源。
4. **确认候选**：勾选确认安全的候选目录，核对预计释放空间与目录清单；确认是可再生的缓存/临时/日志，而不是聊天数据库、聊天媒体、账号或支付数据。
5. **备份（建议）**：在目录树中右击需要清理的目录，选择“备份此目录”；备份会完整保存普通文件、嵌套目录、空目录、符号链接目标与数据库文件，恢复时不会删除目标目录中多余文件。
6. **执行清理**：点击“清理选中项”并在二次确认框中确认；执行期间详情区显示加载遮罩与进度动画，完成后自动重新扫描并更新统计。
7. **保存报告**：需要留档时点击保存扫描报告，将当前扫描结果保存为 Mac 本地 JSON 文件。
8. **验证与恢复**：启动目标 App 验证核心功能；如出现异常，用事先准备的备份恢复，或右击目录选择“恢复最新备份”。恢复前程序会校验备份归属、清单路径安全性与 payload 文件大小。
9. **清理导出副本**：使用完毕后删除 Mac 上的备份、扫描报告与导出副本。

### 目录树浏览与文件预览

- 目录树默认展开顶层目录；点击目录行可展开子目录并按需加载直接文件。
- 双击文件行或点击眼睛图标打开本机预览：
  - 图片、文本、视频、HTML 在 App 内直接预览；
  - 其他格式或解码失败时回退 macOS Quick Look；
  - 预览中可用方向键切换同级文件，Esc 关闭；
  - 小文件只放内存，大文件与视频/Quick Look 临时文件写入 `/tmp/SodaCleanMac/Previews`，重新预览、断开连接或退出 App 时清理。
- 多选目录树中的行：点击勾选框选择单行，按住 Shift 点击可连续选择一段；目录和文件可以混合选择后批量预览、读取、备份目录或删除。
- 勾选任意目录会选中其下所有目录与文件；顶层固定沙盒目录（`Documents`、`Library`、`tmp`、`SystemData`）同样可勾选，但目录本身不可删除、不可快捷删除，其下任意嵌套目录和文件仍可删除。

### 使用 iOS 采集端本机界面

不连接 Mac 也可以直接在 iOS App 内操作，能力与远程路径一致：

1. 首页应用列表会按占用大小展示已枚举的 App 主容器，可搜索名称或 Bundle ID。
2. 点击应用进入目录明细页，页面自动授权并扫描，展示应用维度清理统计、概览、可删除项和导出报告入口。
3. 展开目录查看文件与创建/修改时间；点击文件使用 Quick Look 预览；无法内嵌预览的文件可点击“用其他 App 打开”。
4. 可删除项子页面或目录树行内垃圾桶按钮均可发起清理，执行前会二次确认；沙盒固定目录本身禁用删除。
5. 导出扫描报告或单个候选目录会写入本应用的 `Documents/Exports`，请确保设备剩余存储空间充足，完成后自行清理导出副本。
6. 设备连接、Mac 管理端接入、全局清理统计与运行日志位于应用列表右上角“更多工具”。

### 运行日志

- iOS：在应用列表右上角“更多工具”中展开运行日志，关注 `hd_connect`、`hd_photos_grant`、`no carrier`、`lstat` 等英文日志。
- Mac：点击顶部“运行日志”按钮打开日志 sheet，查看连接、远程指令与错误信息。
- 内部日志、协议字段与错误信息保持英文，不随界面语言切换。

## 安全授权

Mac 管理端与 iOS 采集端通过加密且双向认证的 Bridge v2 通道通信，设备访问由 iPhone 上的显式授权控制：

1. **首次连接必须在 iPhone 上批准**：未配对的 Mac 发起连接时，iPhone 必须处于解锁状态且苏打清理在前台；界面会显示 Mac 名称与地址，由用户点击允许或拒绝。配对弹窗 60 秒无操作自动关闭。
2. **配对即唯一授权**：允许配对后，该 Mac 的公钥保存在 iPhone 本机 Keychain。当前设计只保留这一道连接授权：已配对 Mac 可在允许的容器根目录内读取、扫描、修改、创建和删除，不再重复弹窗申请权限；已配对 Mac 重新连接时沿用同一信任记录。
3. **撤销授权**：在 iPhone 的“更多工具 → Mac 管理端接入 → 已授权 Mac”中可以查看和撤销已授权 Mac；撤销会立即断开其当前连接，之后需要重新配对。
4. **仅限可信局域网**：配对没有短码或带外校验，主动中间人可能伪造配对弹窗；请只在可信局域网或隔离网络使用，不要将端口暴露到公网，配对时保持 iOS App 在前台。
5. **删除确认仍保留**：配对授权不会绕过应用内的清理二次确认、固定沙盒目录保护、路径校验、安全规则和容器根目录策略。

## 安全边界与删除策略

实现集中在 `SodaClean/Core/HDCleanPolicy.[hm]` 与 `SodaClean/Core/HDCleaner.m`：

1. **允许访问的容器根目录**：`Data/Application`、`Shared/AppGroup`、`Data/PluginKitPlugin`。应用列表仅展示 App 主容器一次；归属该应用的 App Group 容器会附加到应用上，其占用计入应用总大小，并出现在扫描目录树中不可删除的 `App Group` 分组下。按显式路径操作其他容器仍受同一策略约束。
2. **根目录与路径校验**：拒绝删除容器根目录本身，拒绝 `..`、绝对相对路径、超深路径以及路径中间组件中的任何符号链接。
3. **固定顶层目录保护**：仅保护相对容器根目录的一级目录 `Documents`、`Library`、`tmp`、`SystemData`（大小写不敏感）本身；它们自身不可删除，但其下任意嵌套目录与文件均可删除，包括全部数据库文件。
4. **可删除项规则**：扫描时“可删除项”默认只列出规则命中的文件和目录。内置通用规则按目录名（不区分大小写）命中 `caches`、`cache`、`tmp`、`temp`、`logs`、`log`、`.cache`、`.tmp` 的目录筛选候选，最上层匹配目录作为候选，嵌套在其他候选内的子目录不会重复统计；在线规则可补充或排除文件和目录。
4.1 **在线安全规则**：双端“可删除项”页面默认只显示规则命中的文件和目录。内置规则来自仓库 `rules/`（按 Bundle ID 命名，支持 `exact`、`prefix`、`glob` 和受限 `regex`）；用户也可以在页面中添加自己的 HTTPS 规则源，添加页默认预填内置规则地址，可清空替换。用户规则源只保存在本机，`deny` 始终优先于 `allow`，远程规则不能覆盖固定沙盒目录、容器根、路径穿越和符号链接等硬策略。正则使用线性时间引擎，`allow` 规则会先用危险路径语料校验，避免 `.*` 一类规则匹配到 `Documents`、`Library` 或数据库文件。

4.2 **动态应用名称**：双端默认拉取仓库中的 `config/app-names.json`，raw GitHub 与 jsDelivr CDN 节点并行请求，校验后缓存首个有效结果 24 小时，在系统未返回本地化应用名时优先于 App 内置 Bundle ID 名称表使用。手动刷新会强制重新拉取。更新 `config/app-names.json` 即可动态调整兜底显示名称，无需重新发版；离线或配置无效时回退缓存，再回退内置名称表。

4.3 **删除规则草稿**：成功删除的目录或文件会按 App 记录，并按相对路径去重。应用明细页只导出唯一的可规则化路径，文件本身就是一份有效规则文件：目录使用 `prefix`，文件与符号链接使用 `exact`，`action` 默认 `review`。导出内容不包含删除次数、时间戳或统计数字，可直接作为 `rules/<bundleId>.json` 的参考和起点。明细记录从本版本开始，历史汇总统计无法反推具体路径。
5. **符号链接处理**：删除过程中对从容器根到目标父目录的每一级组件做 `lstat`，中间遇到符号链接立即拒绝；目标本身为文件、符号链接、目录或特殊文件均可删除，其中符号链接只解除链接本身、不跟随目标。
6. **数据库文件标记**：`.sqlite`、`.sqlite3`、`.db`、`.realm`、`.mmkv`、`-wal`、`-shm`、`-journal`、`MM.sqlite`、`WCDB.dat`、`keychain-*.db`、`tcc.db` 等仅作为扫描/列表元数据标记，不会阻止删除或写入；删除前请务必确认已完成备份。
7. **二次校验**：扫描与导出不跟随符号链接；实际清理或快捷删除前必须由用户在界面二次确认，ViewModel 与 ObjC 层会再次校验路径与策略。
8. **远程指令约束**：Mac 远程 `list` / `read` / `write` / `mkdir` / `symlink` 同样拒绝容器根目录之外的路径、`..` 和任何符号链接组件；`read` / `write` 支持 `offset` 分块传输，单次默认上限 32 MB。
9. **备份与恢复安全**：备份读写采用分块传输（默认 8 MB 一块），先写临时目录再原子移动；恢复前校验备份归属当前容器与目录、每个清单路径为安全相对路径且位于 payload 内、payload 文件大小与清单一致。

## 数据保存位置

| 数据 | 位置 |
| --- | --- |
| Mac 目录备份 | `~/Library/Application Support/SodaCleanMac/Backups/<时间戳>-<id>/`（含 `manifest.json` 与 `payload/`） |
| Mac 删除统计 | `~/Library/Application Support/SodaCleanMac/deletion-stats.json` |
| Mac 按设备保存的 iOS 安装记录 | `~/Library/Application Support/SodaCleanMac/ios-device-installs.json` |
| Mac 预览临时文件 | `/tmp/SodaCleanMac/Previews`（重新预览、断开连接或退出 App 时清理） |
| iOS 导出报告/目录 | 本应用 `Documents/Exports` |
| iOS 删除历史与统计 | `Application Support/SodaClean/deletion-records.json` 与 `deletion-stats.json` |
| iOS 规则源配置 | `Application Support/SodaClean/rule-sources.json` |
| iOS 规则缓存 | `Library/Caches/SodaClean/SafetyRules/<规则源ID>/<bundleId>.json` |
| iOS/Mac 应用名称配置缓存 | `Library/Caches/SodaClean/SafetyRules/AppNames/app-names.json`（iOS 应用沙盒）与 `~/Library/Caches/SodaClean/SafetyRules/AppNames/app-names.json`（Mac） |
| iOS 预览临时文件 | 应用临时目录（关闭预览弹层后自动清理） |

## 为什么数据清理不提供 CLI 或 MCP

针对手机 App 数据的读取、导出、清理与删除，本项目**刻意不提供命令行工具（CLI）、MCP Server、Agent 工具接口或面向自动化的 SDK**，数据操作只在 iOS 与 macOS 两个图形界面 App 内完成。这是有意的安全取舍，而不是功能缺失。仓库中的 `sodaclean-install` 仅用于下载、签名与安装 App，不接触任何手机数据；`rulesources` 仅是两端 GUI 同步在线规则源配置的内部命令，不读取或清理手机数据。

- **数据高度敏感**：App 容器内包含聊天记录、聊天媒体、账号与登录态、支付数据、通讯录、位置、健康信息及数据库文件。这类数据一旦被工具化暴露，极容易被批量读取、复制到临时目录、上传或提交给第三方服务。
- **避免让 AI 直接操作数据**：面向数据读取、导出与清理的 CLI 与 MCP 天然适合被 AI Agent、脚本或自动化流水线调用。一旦接入模型，模型可能读取完整文件内容、将其带入上下文或上传到云端进行分析；日志、提示词、引用片段和第三方模型服务都可能造成二次留存与泄漏。
- **降低误操作与越权风险**：自动化调用缺少人工判断，容易把数据库、聊天媒体或账号配置误认为“缓存”，也可能在提示注入、循环重试或错误参数下执行批量删除；本项目中的删除不可逆。
- **坚持人工确认（human-in-the-loop）**：所有清理与删除都必须由人在图形界面中主动选择、核对目录清单、完成二次确认；备份、恢复、预览与删除统计也只保留在本机。
- **避免扩大攻击面**：桥接协议仅用于同一局域网内已明确配对的 Mac 管理端图形界面与 iOS 采集端之间的通信，使用 X25519 会话协商、ChaChaPoly 加密和双向认证；iPhone 上的配对批准是唯一桥接授权，配对后该 Mac 可读取、修改和删除而不再重复弹窗，可随时在 iPhone 撤销授权，应用内删除仍保留本身的二次确认。仍不应作为公开自动化接口暴露，也不应被封装为 AI 工具、远程服务或上传通道。

如果你基于 AGPL-3.0 进行二次开发，请同样谨慎：不要为了方便而将本项目包装成让 AI 自主读取、上传、分析或删除设备数据的 MCP/CLI 服务；如确有自动化需求，应将操作限制在用户明确知情、人工确认、数据最小化且仅本机处理的范围内。

## 通信协议

Mac 管理端与 iOS 采集端通过 TCP 通信。协议 v2 先完成 X25519 握手（使用 CryptoKit 的 X25519、HKDF-SHA256 与 ChaChaPoly），握手后的命令都放在加密且带完整性保护的长度前缀帧中；帧内仍然是 JSON：

- 请求：`{"id": "...", "command": "...", "params": {...}}`
- 响应：`{"id": "...", "ok": true, "result": {...}}` 或 `{"id": "...", "ok": false, "error": "..."}`

新 Mac 必须先由 iPhone 授权：iPhone 显示 Mac 名称和地址，由用户点击允许或拒绝。已授权 Mac 保存在本机 Keychain；配对批准即完成唯一一次授权，之后这台 Mac 可读取、修改和删除，不再重复弹窗确认；可随时在 iPhone 撤销授权。配对弹窗 60 秒无操作自动关闭；超时或客户端断开后同一 Mac 冷却 30 秒，所有新 Mac 共享 10 秒全局冷却；用户点击拒绝后，同一 Mac 冷却 5 分钟。

- 请求：`{"id": "...", "command": "...", "params": {...}}`
- 响应：`{"id": "...", "ok": true, "result": {...}}` 或 `{"id": "...", "ok": false, "error": "..."}`

支持命令：

| 命令 | 说明 |
| --- | --- |
| `ping` | 探测连接与延迟 |
| `status` | 查询连接、监听与忙状态 |
| `identity` | 查询设备身份（Bundle ID、系统版本、Build、uid 等） |
| `connect` | 连接 `VoiceShortcuts.xpc` |
| `discover` | 枚举 App 容器 |
| `scan` | 扫描目标容器 |
| `size` | 统计容器或目录占用大小 |
| `list` | 列出目录直接条目（含时间、符号链接、数据库标记） |
| `read` / `write` | 按 `offset` 分块读取/写入文件 |
| `mkdir` / `symlink` | 创建目录/符号链接（受容器路径策略约束） |
| `rulesources` | 获取、设置或校验用户在线规则源（`action: get/set/validate`），由 iOS 端校验并持久化 |
| `permissions` | 查询当前桥接权限（`action: status`）；`request_modify` 为旧客户端兼容保留，对已配对 Mac 直接返回允许 |
| `delete` | 删除目录或文件（受容器路径策略约束，需经界面二次确认） |

配对完成后传输会加密并双向认证；握手和信任校验完成前不会执行任何命令。仍仅用于本机图形界面之间的局域网通信，仅应在可信局域网或隔离网络中使用，不要暴露到公网，也不要封装为 CLI、MCP 或 AI Agent 自动化接口。

## 项目结构

```text
SodaClean/
├── project.yml                         # XcodeGen 工程定义（iOS/Mac target 与测试）
├── SodaClean.xcodeproj                # 生成的 Xcode 工程
├── Shared/
│   ├── BridgeProtocol.swift            # 两端共享的桥接协议编解码与格式化
│   ├── Auth/                           # 桥接身份、Keychain 信任记录、握手与加密帧
│   ├── L10n.swift                      # 本地化辅助（按系统语言加载显式词条表）
│   ├── Localization/                   # 中英文词条表
│   └── SafetyRules/                    # 规则模型、线性正则、拉取缓存、扫描增强、文件解析与远端应用名称配置
├── rules/                              # 按 Bundle ID 存放的在线安全规则、schema 与聚合文件
├── config/                             # 远端应用元数据配置，如 app-names.json
├── SodaClean/                         # iOS 采集端 target
│   ├── App/                            # SwiftUI 入口、应用列表、应用明细、更多工具、目录树、预览、规则源与二维码扫描
│   ├── Network/CommandServer.swift     # 加密认证桥接服务（NWListener）
│   ├── ViewModel/CleanerViewModel.swift# 状态管理、后台队列调度、远程指令处理
│   ├── Models/                         # 扫描/清理模型、目录树、规则源存储、设备名、重试策略
│   ├── Core/
│   │   ├── Hotd0gShim.h                # 上游 hotd0g 头文件
│   │   ├── Hotd0gShim.m                # 上游 hotd0g（GPL-3.0-or-later，含本地 carrier 回退修改）
│   │   ├── HDCleanPolicy.h/.m          # 路径归一化、固定沙盒目录保护、白名单与数据库标记
│   │   └── HDCleaner.h/.m              # 扫描、删除、导出、容器发现、目录读写
│   └── Resources/                      # Info.plist、本地化权限文案、App 图标
├── SodaCleanMac/                      # macOS 管理端 target
│   ├── SodaCleanMacApp.swift          # macOS App 入口
│   ├── MacCleanerModel.swift           # TCP 客户端、自动扫描、备份恢复、预览、统计
│   ├── MacContentView.swift            # 工作台、目录树、弹窗、备份/日志 sheet、可删除项内嵌规则源编辑
│   ├── IOSDeviceSetup.swift            # sodaclean-install CLI 封装、按 UDID 安装记录、设备管理模型
│   ├── IOSDeviceSetupView.swift        # iOS 设备安装向导与设备管理页面
│   └── Resources/                      # Info.plist、本地化权限文案、App 图标
├── SodaCleanTests/                    # iOS 核心单元测试
├── SodaCleanMacTests/                 # Mac 客户端与协议集成测试
├── tools/sodaclean-install/           # 免 Xcode 签名安装 CLI（Go，macOS 稳定 / Windows 实验性）
├── tools/sodaclean-install-gui/       # Windows 实验性单文件图形界面（mygo 原生 UI，内置 CLI）
├── skills/sodaclean-install/SKILL.md  # AI 免 Xcode 安装 Skill
├── docs/install-without-xcode.md       # 免 Xcode 安装与续签使用说明
├── .github/workflows/release-unsigned-ipa.yml # 未签名 IPA、CLI 与 Windows 图形界面构建/发布工作流
├── README.md                           # 默认英文 README
├── README.zh-Hans.md                   # 简体中文 README
├── IMPORTANT_NOTES.md                  # 平台限制、安全清单与实现要点
└── PROJECT_INDEX.md                    # 工程索引与模块职责
```

分层关系：

- iOS：`SwiftUI View / CommandServer -> CleanerViewModel（主线程状态，后台串行队列调用 C 接口）-> ObjC Bridge -> HDCleaner/HDCleanPolicy + Hotd0gShim -> POSIX/XPC`
- Mac：`SwiftUI View -> MacCleanerModel（NWConnection 客户端、请求/响应匹配）-> Shared BridgeProtocol -> LAN TCP -> iOS CommandServer`

## 测试

```sh
# iOS 核心单元测试（将模拟器名称替换为本机可用设备）
xcodebuild -project SodaClean.xcodeproj -scheme SodaClean \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath /tmp/SodaClean-dd \
  CODE_SIGNING_ALLOWED=NO test

# macOS 管理端客户端与协议测试
xcodebuild -project SodaClean.xcodeproj -scheme SodaCleanMac \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/SodaCleanMac-dd \
  CODE_SIGNING_ALLOWED=NO test

# 免 Xcode 安装 CLI 测试
cd tools/sodaclean-install && go test ./... -count=1

# Windows 图形界面测试（无头；Windows 上需要先准备 bundle CLI，其他平台可交叉编译）
cd tools/sodaclean-install-gui && go test ./... -count=1
```

测试覆盖：

- `HDCleanPolicyTests`：路径归一化、根目录匹配、固定沙盒目录保护、可删除项目录名白名单（大小写不敏感）、数据库文件元数据标记、相对目录策略。
- `HDCleanerTests`：扫描统计与候选白名单筛选、截断、嵌套目录删除、目录连同数据库完整删除、单个普通文件/数据库文件/符号链接删除、固定沙盒目录/容器根/外部路径/符号链接父组件拒绝、报告与目录导出、列目录（含符号链接目标）、分块读写、创建目录/符号链接、目录占用统计、容器元数据解析、应用显示名与容器结构/偏好文件 Bundle ID 推断。
- `DirectoryTreeTests`：目录树排序与嵌套、懒加载直接文件、空目录/加载中/读取失败占位、快捷删除策略、自动重试最多 3 次策略、预览临时文件名清理。
- `ContainerListTests`：应用列表按名称与 Bundle ID 大小写不敏感搜索、空白查询、按磁盘大小排序。
- `SafetyRuleTests`：线性正则语法与拒绝回溯语法、exact/prefix/glob/regex、deny 优先、父目录含 deny 子目录降级、过期/低置信度降级、严格 JSON 字段与日期顺序、危险 allow 语料拒绝、扫描增强、文件级规则解析与规则源 URL。
- `LocalizationTests`（iOS/Mac）：中英文词条 key 集合一致、英文翻译不含中文字符、占位符类型/数量/顺序一致、关键本地化 key 覆盖、按指定语言格式化、文件时间戳摘要。
- `MacClientTests`：真实 TCP 连接 v2 加密 Mock Server，覆盖握手/授权、连接、ping、设备 connect、状态与断开、`discover` 过滤 App 容器与异步 `size`、自动扫描、目录树懒加载与断开清理、预览格式分类与 App 内预览/临时文件清理、多选预览与批量读取、目录与文件混合批量删除、目录备份（清单、payload、目录与符号链接）、大文件分块备份与恢复、恢复校验失败、删除大小统计与持久化、Shift 范围选择。
- `IOSDeviceSetupTests`：`doctor --json` / `status --json` 解码（含设备安装状态检测字段）、按 UDID 安装记录读写、安装/续签/登录参数构造（不含密码）、到期状态计算与 CLI 可执行文件查找。
- `Mac App iOS 设备管理`：Debug 构建已通过界面截图验证首次启动向导与顶部常驻入口；GUI 内实际安装/续签仍需解锁设备与用户本人 Apple ID。
- `tools/sodaclean-install/main_test.go` / `release_test.go`：覆盖平台资源哈希固定、Apple ID 参数不含密码、设备 UDID 解析与错误、下载与 SHA256 校验、tar.gz/zip 解压、cider 下载/强制更新、最新 Release IPA 解析（digest、`.sha256`、`SHA256SUMS`，只接受 `SodaClean-unsigned.ipa`、拒绝旧版资产名）、doctor/login/install/refresh/status/team/trust 流程、依赖 JSON/确认/取消/非交互行为、JSON 输出、按 UDID 的状态持久化与迁移、cider 修复与退出码；Windows 标签测试覆盖依赖探测、数字签名失败、UAC 取消与服务启动（本地交叉编译，CI 在 Windows 上执行）。
- `tools/sodaclean-install-gui/app_test.go` 与 `system_windows_test.go`：mygo 无头界面/模型测试覆盖登录脚本转义加固、安装/续签/依赖参数不含凭据、记录存储与状态合并、登录轮询、设备选择与离线到期提醒、自动获取最新 Release IPA 且不显示手动 IPA 选择控件、依赖确认默认取消、刷新失败状态清理、界面可见文案脱敏，以及 Windows 内嵌 CLI 释放。

开发验证时 iOS 测试 96 个、Mac 测试 46 个全部通过，包含桥接握手、加密帧、信任记录、v2 Mock 客户端、App Group 统计、权限简化与 iOS 设备安装管理覆盖。模拟器测试不覆盖真机 XPC 连接、沙盒逃逸授权、相机扫码和真实网络规则拉取。免 Xcode 安装 CLI 的 macOS 真机签名安装需要用户本人使用自己的 Apple ID 与解锁设备完成；Windows 图形界面已通过无头测试、Windows 交叉编译与本地单文件 exe 构建验证，真实 Windows + iPhone 环境下的端到端签名、UAC 依赖安装与续签仍需在 Windows 机器上验证；已验证的部分与未验收边界见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。

## 常见问题

### 自动连接一直在重试或提示失败

- 先查看 iOS 运行日志，确认 `hd_connect` 是否成功、`hd_photos_grant` 是否返回 `no carrier` 或 `lstat failed`。
- 确认设备系统仍在 hotd0g 支持范围内；系统更新修复漏洞后无法通过常规方式恢复。
- 尝试切换前后台、点击“重试监听”或重启 App 后重新自动连接。
- 出现 `!! INVALIDATED` 或权限失效时，重启 App 重新建立连接并重新授权。

### Mac 发现不到 iOS 采集端

- 检查两台设备是否在同一局域网、Wi-Fi 是否开启了 AP 隔离或访客网络隔离。
- 检查 iOS 与 macOS 是否都已允许“本地网络”权限。
- 直接使用 iOS 页面显示的“设备地址”（IP:端口）在 Mac 顶部手动连接；真机上不要填 `127.0.0.1`。
- 检查 Mac 防火墙或路由器设置是否拦截 TCP 流量。

### 部分容器只显示 UUID

受限系统上 `LSApplicationWorkspace` 与容器 metadata 可能不可读；若容器内也缺少 `Saved Application State`、`Preferences`、`SplashBoard`、`Caches`、`Application Support` 等线索，就只能显示 UUID。这是 iOS 沙盒限制，不是连接失败。

### 预览失败或闪退

- iOS：文本、图片、PDF、音视频、HTML 等常见类型支持应用内预览；zip 等无法内嵌预览的类型会提示并提供“用其他 App 打开”。单文件预览上限 512 MB。
- Mac：图片、文本、视频、HTML 在 App 内预览，其他格式回退 Quick Look；如遇格式兼容问题可尝试用系统“预览”或 Quick Look 打开。
- 若设备空间不足，预览临时文件写入可能失败，请先释放存储空间。

### 切到后台后 Mac 连接断开

iOS 采集端通过后台静音音频尽量保持进程存活，但系统低电量、资源紧张或手动上滑关闭 App 后仍会挂起或终止进程。建议清理期间保持 iOS App 在前台，或重新回到前台后由 Mac 端重新连接并授权。

### 安装后过几天打不开

免费 Apple ID 的签名通常 7 天后过期。使用免 Xcode 安装流程时，请在到期前连接并解锁设备后运行 `sodaclean-install refresh`，或在苏打清理 Mac 的“iOS 设备管理”中查看到期提醒并一键续签选中设备（详见 [docs/install-without-xcode.md](docs/install-without-xcode.md)）；用 Xcode 安装时则重新构建安装。请使用付费 Apple 开发者账号以获得更长有效期，并在重装前保存需要的备份与统计文件。

## 已知限制

- App 本体只能在 macOS 上用 Xcode 与 iOS SDK 构建，并在已签名的真机 App 进程内运行；普通用户可用免 Xcode 安装流程在 macOS（稳定）或 Windows（实验性）为自己编译好的未签名 IPA 签名并安装，但 Windows 仍无法运行或产出纯 Windows 利用程序，模拟器无法完成漏洞授权。
- 依赖上游 hotd0g 使用的私有 XPC 服务、私有框架、bookmark 二进制布局、`fsgetpath` syscall 和 PhotosFileProvider 路径穿越；系统修复或内部实现变化后可能失效。
- 进程以 `mobile` 用户身份运行，没有 root，也不越狱；不能修改 App 安装包、不能访问 `/System`、`/usr`、`/Applications`、`/private/var/root`、`/private/var/db` 等系统路径；不能绕过 TCC、实时 Health 或数据保护。
- 除固定目录 `Documents` / `Library` / `tmp` / `SystemData` 本身外不限制删除目标，目录与单个文件/符号链接均可快捷删除；删除会连同数据库文件一起移除且不可逆，请先在 Mac 端完成备份并确认可恢复，不要删除正在运行的关键 App 数据。
- 清理释放空间受目标 App 自身缓存重建行为影响，实际释放空间可能与界面预计值有差异。
- 除 `FPCarrier` 的自身书签优先/CloudDocs 回退以及 `hd_photos_grant` 无 carrier 时的 `hd_grant` 回退外，`Hotd0gShim` 其余实现保持上游原样；其连接失效后不清理全局代理等既有细节仍然存在。
- Mac 管理端与 iOS 采集端使用已配对、加密且双向认证的桥接会话（协议 v2）；配对需要用户在 iPhone 上明确点击允许，已授权 Mac 可在 iPhone 上查看和撤销。由于没有短码/带外校验，仅在可信局域网或隔离网络使用，避免主动中间人伪造配对请求。
- iOS 采集端进程退出或权限 token 失效后，Mac 管理端需要重新连接并授权；后台音频保活只能降低被挂起概率，不能保证系统永不回收。
- 导出大目录会复制数据到本应用 `Documents/Exports`，请确保剩余存储空间充足，使用后清理导出副本。
- 本项目不提供 App Store 分发或预签名 ipa；用户需使用自己的 Apple ID 为未签名 IPA 签名（可用免 Xcode 安装 CLI），不能共用证书分发，且需遵守免费账号 7 天有效期、最多登记 3 台设备、每设备最多 3 个自签 App 等 Apple 开发者协议限制及当地法律法规。

## 许可协议与致谢

- 本项目使用 **GNU Affero General Public License v3.0（AGPL-3.0）** 开源，完整许可证文本见 [LICENSE](LICENSE)。
- 使用限制声明：本项目仅用于技术研究与学习交流，严禁任何形式的商业使用。需要说明的是，AGPL-3.0 本身是开源许可证，允许在遵守其条款的前提下进行商业使用；上述声明是本项目的使用边界与作者立场，不构成对 AGPL-3.0 条款的修改。如确需在商业场景中使用或分发，请先取得作者明确授权，或考虑改用非商业许可证。
- 如果你修改本项目并通过网络向用户提供服务，AGPL-3.0 要求你向这些用户提供对应修改版本的完整源代码；分发二进制或修改版本时也需遵守 AGPL-3.0 的相应义务并保留原有版权与许可声明。
- `SodaClean/Core/Hotd0gShim.[hm]` 来自 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)，作者 Simon Münch (lostfnm)，原许可为 GNU GPL v3.0 或更高版本（GPL-3.0-or-later）；原始版权与许可声明保留在源文件中。本项目对其的本地修改是在 `FPCarrier` 中优先从本应用 `Documents` 书签提取 FileProvider carrier，并在 `hd_photos_grant` 无 carrier 时回退 `hd_grant`。
- `tools/sodaclean-install` 的签名安装后端使用 [cider-cli](https://github.com/Battzz/cider-cli) v0.1.6（MIT，Copyright 2025 Muonagi）；固定下载地址与 SHA256 见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。
- 感谢 lostfnm/hotd0g、cider-cli 及上游研究者的开源工作。
- 本项目与 Apple Inc. 无关联；iPhone、iPad、iOS、macOS、Xcode 等为 Apple Inc. 的商标。
