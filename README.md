# ZTAppClean

ZTAppClean 是一个基于 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) 的 iOS 应用数据盘点与安全清理工具，由两个配套 App 组成：

- **ZTAppClean（iOS 采集端）**：在已签名的真机 App 进程内完成容器枚举、扫描、目录浏览、文件读写与清理执行。
- **ZTAppCleanMac（macOS 管理端）**：通过局域网向 iOS 采集端发送指令，集中完成容器列表、扫描概览、目录树浏览、文件预览、备份恢复、清理与删除统计。

典型使用场景：在不删除聊天记录、账号、支付数据等核心数据的前提下，只清理微信、钉钉、支付宝等 App 中可再生的缓存、临时文件与日志。

**项目目的**：开发 ZTAppClean 的目的是定位并删除 App 产生的冗余缓存文件，释放手机磁盘空间。它不是通用文件管理器、数据提取或取证工具，也不是远程管理或自动化平台；请仅将其用于清理可安全再生的缓存、临时文件与日志，不要用于导出、分析或迁移聊天记录、账号、支付等敏感数据。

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

### iOS 采集端（ZTAppClean）

- **自动连接与容器发现**：启动后自动连接 `com.apple.siri.VoiceShortcuts.xpc` 并枚举 App 主容器（仅展示 `/private/var/mobile/Containers/Data/Application` 下的 App 类别沙盒），失败自动重试最多 3 次，仍失败时提供手动重试按钮；默认优先选中微信主容器并自动扫描。
- **应用识别**：依次尝试容器元数据、`LSApplicationWorkspace` 本地化名称；受限系统上从容器目录结构（`Saved Application State`、`Preferences`、`SplashBoard`、`HTTPStorages`、`Caches`、`Application Support`）推断 Bundle ID，并映射常见应用中英文名称；无法识别的容器显示 UUID。
- **扫描与清理**：展示总占用、文件数、目录数、数据库文件数及目录树明细；支持导出扫描报告 JSON、导出单个候选目录。
- **懒加载目录树**：按需展开子目录并加载直接文件，显示符号链接目标、数据库标记、创建时间与修改时间；支持折叠/展开与滚动优化。
- **应用内文件预览**：点击常见类型文件通过系统 Quick Look 预览（文本、图片、PDF、音视频、HTML 等，4 MB 分块读取到临时目录，单文件预览上限 512 MB）；预览弹层带可见关闭按钮；无法内嵌预览的类型提供“用其他 App 打开”。
- **本机操作与远程操作一致**：iOS 本机界面可直接完成连接、枚举、扫描、可删除项弹窗、目录树快捷删除、应用选择与预览；同时通过内嵌 TCP/NDJSON 指令服务（默认端口 `18787`，被占用时自动切换随机端口并在界面显示）接受 Mac 管理端指令。
- **后台保活**：通过 `UIBackgroundModes: audio` 与循环播放静音音频尽量保持后台运行，降低切后台后被立即挂起的概率（低电量或系统资源紧张时仍可能被回收）。
- **监听自恢复**：监听失败自动退避重试最多 3 次，仍失败时显示“重试监听”按钮；App 回到前台会自动恢复监听。

### macOS 管理端（ZTAppCleanMac）

- **发现与连接**：通过 Bonjour（`_ztappclean._tcp`）自动发现局域网内的 iOS 采集端；也可手动输入 iOS 页面显示的 `设备 IP:端口`（默认端口 `18787`）。连接后依次执行 `ping`、设备 `connect`、容器枚举与首个容器自动扫描。
- **容器列表**：仅显示 App 容器，逐个通过远程 `size` 指令统计磁盘占用，两端列表按占用大小倒序排列；侧栏显示当前 App 在本机的已删大小。
- **目录树**：点击目录懒加载子目录与直接文件（含符号链接目标、数据库标记、创建/修改时间）；每行支持勾选多选，按住 Shift 点击可连续选择；顶层固定沙盒目录不可勾选。
- **批量操作**：多选后可在目录树上方批量预览、批量读取到 Mac、批量备份目录、批量删除选中的目录与文件（目录和文件可混合）；右击菜单同样提供对应入口。
- **快捷删除**：目录与文件行右侧均提供垃圾桶按钮，二次确认后删除并自动重新扫描；沙盒固定目录本身禁用。
- **本机预览**：双击文件行或点击眼睛图标打开。图片、文本、视频、HTML 在 App 内直接预览，其他格式或解码失败回退 macOS Quick Look；小文件默认只驻留内存，大文件与视频/Quick Look 临时文件写入临时目录并在重新预览、断开连接或退出 App 时清理；预览中可用方向键切换同级文件，Esc 关闭。
- **备份与恢复**：右击目录可“备份此目录”“恢复最新备份”或“查看备份记录...”，支持对整个目录树（含普通文件、空目录、嵌套目录、符号链接目标与数据库文件）分块备份与完整写回；恢复前会校验备份归属、路径安全性与清单大小。
- **两层删除统计**：详情区顶部展示“真机总清理空间”与“当前 App 本机已删”，持久化到本机 JSON 文件。
- **可删除项弹窗**：展示白名单规则与匹配目录，支持勾选、二次确认后执行清理并自动重新扫描。
- **其他**：扫描报告 JSON 保存到 Mac；顶部“运行日志”按钮查看运行日志；删除与重新扫描期间详情区显示加载遮罩与进度动画。

### 双端共同能力

- **系统应用高风险提示**：Bundle ID 以 `com.apple` 开头的系统应用会在容器列表与详情区标记为“系统应用 · 高风险”，并在清理、目录树快捷删除与批量删除的确认弹窗中提示系统应用不建议清理或删除；确认按钮会标注高风险，需再次确认后才会执行。
- **国际化**：简体中文与英文界面，随系统语言切换；不支持的系统语言回退英文；本地网络权限弹窗说明同步本地化。内部日志、协议字段和代码标识保持英文。
- **统一协议**：TCP 换行分隔 JSON（NDJSON），请求包含 `id` / `command` / `params`，响应包含 `id` / `ok` / `result` 或 `error`。

## 适用系统范围

| 项目 | 要求与说明 |
| --- | --- |
| 构建环境 | macOS 与 Xcode；工程包含已生成的 `ZTAppClean.xcodeproj`，修改 `project.yml` 后需要 XcodeGen 重新生成。开发与验证环境为 macOS 26.6.2、Xcode 27.1。 |
| macOS 管理端运行环境 | macOS 14.0 及以上；开发验证使用 macOS 26.6.2。 |
| iOS 采集端运行环境 | 最低部署版本 iOS 17.0；支持 iPhone 与 iPad 真机。必须在已签名的真机 App 进程内运行。 |
| 真机验证情况 | 已在 iPhone 13（iOS 17.4.1）验证自动连接、容器枚举（208 个 App 容器）与扫描完成；开发期间也在 iOS 27.2.1 真机完成过连接与扫描验证。系统补丁状态会影响可用性。 |
| 模拟器 | 仅用于编译、界面、协议与单元测试；模拟器不包含真机 XPC 服务、沙盒守护进程与私有框架，无法完成沙盒逃逸授权与真机容器枚举。 |
| 免 Xcode 安装（普通用户） | macOS 为稳定方案：使用预编译的 `ztappclean-install` 与 `cider`，无需 Xcode、CLT 或 Homebrew；Windows amd64 为实验性方案（需 Apple 设备驱动，尚未完成真机端到端验收）。详见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。 |
| Windows / Linux（App 本体） | 不支持构建或运行 iOS 采集端与 macOS 管理端；App 本体依赖私有框架、XPC 与 Apple 平台签名机制。Windows 仅可通过实验性安装器参与签名与安装流程。 |
| 网络与权限 | iOS 与 Mac 需处于同一局域网；iOS 首次监听需允许“本地网络”权限；真机需信任开发者证书并开启开发者模式。 |
| 签名 | 需要 Apple 开发者签名；普通用户可通过免 Xcode 安装流程使用自己的免费 Apple ID 个人团队签名（约 7 天过期需 `refresh` 续签；同一时间最多登记 3 台设备、每台设备最多 3 个自签 App、最多 10 个 App ID，不能共用证书分发）。长期使用可考虑付费 Apple Developer 账号。 |

## 构建与签名

### 1. 准备工程

```sh
git clone <你的仓库地址> ZTAppClean
cd ZTAppClean
open ZTAppClean.xcodeproj
```

仓库已经包含生成好的 Xcode 工程。如需修改 `project.yml`（例如文件列表、target 或构建配置），先安装 XcodeGen 再重新生成：

```sh
xcodegen generate
open ZTAppClean.xcodeproj
```

工程包含两个 App scheme：`ZTAppClean`（iOS 采集端）与 `ZTAppCleanMac`（macOS 管理端），并分别附带测试 target `ZTAppCleanTests` 与 `ZTAppCleanMacTests`。

### 2. 配置签名并安装到真机

1. 在 Xcode 中选中 `ZTAppClean` target，进入 `Signing & Capabilities`。
2. 选择你自己的 `Team`，并将 `Bundle Identifier` 修改为唯一值（默认 `com.zt.appclean`；如与已有 App ID 冲突请替换）。
3. 将一台 iOS 17.0 及以上版本的真机连接到 Mac，选择该设备运行。
4. 首次安装后按系统提示信任开发者证书；如系统要求，开启“设置 → 隐私与安全性 → 开发者模式”并重启设备。
5. 在 Mac 上直接运行 `ZTAppCleanMac` scheme 并构建安装即可；若移动了 App 位置，请在系统提示时允许其访问本地网络。

> 免费 Apple ID 也可签名安装，但签名 7 天后过期，需要重新构建或续签；重装前注意备份 `ZTAppCleanMac` 的本地删除统计与备份目录（如需要保留）。如果本机不安装完整 Xcode，请直接使用下一节的免 Xcode 安装流程。

### 3. 命令行构建

```sh
# iOS 模拟器编译验证（不需要签名）
xcodebuild -project ZTAppClean.xcodeproj -scheme ZTAppClean \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/ZTAppClean-dd \
  CODE_SIGNING_ALLOWED=NO build

# iOS 真机构建（替换为你的 Team ID 与签名方式）
xcodebuild -project ZTAppClean.xcodeproj -scheme ZTAppClean \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/ZTAppClean-device-dd \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> CODE_SIGN_STYLE=Automatic build

# macOS 管理端构建
xcodebuild -project ZTAppClean.xcodeproj -scheme ZTAppCleanMac \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath /tmp/ZTAppCleanMac-dd \
  CODE_SIGNING_ALLOWED=NO build
```

说明：

- 真机构建需要配置有效的 `DEVELOPMENT_TEAM` 与签名；`CODE_SIGNING_ALLOWED=NO` 仅用于模拟器或本机编译验证。
- `FPCarrier` 优先从本应用 `Documents` 目录的书签提取 FileProvider 标识，无需登录 iCloud Drive；自身书签不可用时回退到 `/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs` 书签。

## 免 Xcode 安装（CLI + Skill）

普通用户无需安装完整 Xcode 即可在 iPhone/iPad 上安装 ZTAppClean：

- **安装器**：`tools/ztappclean-install/` 提供 Go 编写的单文件 CLI，支持 `doctor`、`setup`、`login`、`team`、`trust`、`install`、`refresh`、`status`、`version` 等子命令；仅使用 Go 标准库。
- **签名后端**：固定版本 `cider v0.1.6`，由 CLI 下载并校验 SHA256 后执行，不需要 Xcode 工程；支持免费 Apple ID 登录、创建描述文件、签名、安装和续签。
- **AI Skill**：`skills/ztappclean-install/SKILL.md`，引导 AI 按平台执行安装流程；涉及 Apple ID 密码和 2FA 时只把交互式 `login` 命令交给用户本人，在本地终端输入，AI 不收集、不代填、不记录。
- **未签名 IPA 与二进制**：`.github/workflows/release-unsigned-ipa.yml` 在 macOS runner 上无签名构建 `ZTAppClean-unsigned.ipa`，并交叉编译 macOS arm64/amd64 与 Windows amd64 的 CLI；打 `v*` 标签时上传 Release，手动触发时保留为 Actions artifacts。
- **使用说明**：[docs/install-without-xcode.md](docs/install-without-xcode.md)，包含 macOS 稳定方案、Windows 实验性方案、凭据安全、免费账号限制、常见错误与第三方许可。

平台支持边界：

| 平台 | 支持级别 | 说明 |
| --- | --- | --- |
| macOS（`darwin`） | 稳定 | 使用系统自带 `usbmuxd`，CLI 自动下载并校验 `cider`；无需 Xcode、CLT、Homebrew 或 Python |
| Windows（`windows`） | 实验性 | 已提供 amd64 二进制与独立平台实现；需要 iTunes 或 Microsoft Store 的 Apple Devices 驱动，尚未在真实 Windows + iPhone 环境完成端到端验收，失败时请改用 macOS 方案 |

> 安装器只负责签名与安装，不读取或清理手机数据；数据清理仍必须在 App 界面中由用户手动确认。免费 Apple ID 约 7 天过期，请连接设备运行 `ztappclean-install refresh` 续签；同一时间最多登记 3 台设备、每台设备最多保留 3 个免费自签 App、最多 10 个 App ID，且不能共用证书分发。

## 使用指南

### 开始前的准备

1. 用 Finder 做一次加密的本地完整备份并确认可恢复；聊天类 App 再使用官方客户端备份聊天记录；确认支付宝等账号可在另一台设备正常登录与验证。
2. 从多任务界面划掉待清理的目标 App，确保数据库没有正在写入；清理期间不要重新打开它。
3. 确保 iPhone 与 Mac 连接到同一个局域网（关闭会隔离客户端的访客 Wi-Fi 或 AP 隔离）。
4. 仅在可信网络中使用：iOS 采集端与 Mac 管理端之间是明文 TCP/NDJSON，无 TLS、无认证。

### 第一步：启动 iOS 采集端

1. 在真机上打开 `ZTAppClean`，首次启动时按提示允许“本地网络”权限。
2. App 会自动连接 `VoiceShortcuts.xpc` 并枚举 App 主容器；失败会自动重试最多 3 次，成功后会显示设备系统信息（`os=... build=... uid=...`）、“发现 N 个 App 容器”以及“扫描完成”等信息；界面仅展示应用名称，不展示 Bundle ID。
3. 在“Mac 管理端接入”区域确认以下信息：
   - 监听状态与监听端口（默认 `18787`，被占用时以界面显示为准）；
   - Bonjour 名称（`ZTAppClean-设备名`）；
   - 设备地址（如 `192.168.x.x:18787`）。
4. 建议保持 App 在前台运行。App 使用后台音频保活尽量保持监听，但系统低电量或资源紧张时仍可能挂起进程。
5. 如果自动连接或枚举失败，点击页面中的手动“连接 VoiceShortcuts.xpc”“枚举已安装应用容器”或“重试监听”按钮，并展开运行日志查看具体原因。

### 第二步：连接 Mac 管理端

1. 在 Mac 上打开 `ZTAppCleanMac`。
2. 等待“发现的设备”列表出现以 `ZTAppClean-` 开头的 iOS 采集端，点击连接。
3. 如果网络禁止组播或 Bonjour 发现不到，在顶部手动填写 iOS 页面显示的 `设备 IP:端口`，点击“连接并授权”。注意真机上不要填写 `127.0.0.1`。
4. 连接成功后 Mac 会先执行 `ping`，再调用设备 `connect`，随后自动枚举 App 容器、逐个计算占用大小，并自动扫描首选容器（已安装微信时优先选择微信主容器）。

### 第三步：在 Mac 上盘点与清理

1. **选择容器**：在左侧按占用大小查找目标 App（如微信、钉钉、支付宝对应的主容器），点击切换后会自动重新扫描并在右侧展示概览、可删除项入口与目录树。
2. **查看概览**：确认总占用、文件数、目录数、数据库文件数，以及顶部“真机总清理空间”“当前 App 本机已删”统计。
3. **查看可删除项**：点击“打开可删除项”，弹窗会列出目录名（不区分大小写）匹配白名单 `caches`、`cache`、`tmp`、`temp`、`logs`、`log`、`.cache`、`.tmp` 的目录及规则说明。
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
  - 小文件只放内存，大文件与视频/Quick Look 临时文件写入 `/tmp/ZTAppCleanMac/Previews`，重新预览、断开连接或退出 App 时清理。
- 多选目录树中的行：点击勾选框选择单行，按住 Shift 点击可连续选择一段；目录和文件可以混合选择后批量预览、读取、备份目录或删除。
- 顶层固定沙盒目录（`Documents`、`Library`、`tmp`、`SystemData`）不可勾选、不可快捷删除，但其下任意嵌套目录和文件可以删除。

### 使用 iOS 采集端本机界面

不连接 Mac 也可以直接在 iOS App 内操作，能力与远程路径一致：

1. 在“选择应用”页选择一个已枚举的 App 主容器，或在“目标容器”输入显式容器路径。
2. 点击“授权并扫描”，查看扫描概览、可删除项与目录树。
3. 展开目录查看文件与创建/修改时间；点击文件使用 Quick Look 预览；无法内嵌预览的文件可点击“用其他 App 打开”。
4. 可删除项弹窗或目录树行内垃圾桶按钮均可发起清理，执行前会二次确认；沙盒固定目录本身禁用删除。
5. 导出扫描报告或单个候选目录会写入本应用的 `Documents/Exports`，请确保设备剩余存储空间充足，完成后自行清理导出副本。

### 运行日志

- iOS：在连接/扫描区域展开运行日志，关注 `hd_connect`、`hd_photos_grant`、`no carrier`、`lstat` 等英文日志。
- Mac：点击顶部“运行日志”按钮打开日志 sheet，查看连接、远程指令与错误信息。
- 内部日志、协议字段与错误信息保持英文，不随界面语言切换。

## 安全边界与删除策略

实现集中在 `ZTAppClean/Core/HDCleanPolicy.[hm]` 与 `ZTAppClean/Core/HDCleaner.m`：

1. **允许访问的容器根目录**：`Data/Application`、`Shared/AppGroup`、`Data/PluginKitPlugin`。容器枚举列表仅展示 App 主容器；按显式路径操作其他容器仍受同一策略约束。
2. **根目录与路径校验**：拒绝删除容器根目录本身，拒绝 `..`、绝对相对路径、超深路径以及路径中间组件中的任何符号链接。
3. **固定顶层目录保护**：仅保护相对容器根目录的一级目录 `Documents`、`Library`、`tmp`、`SystemData`（大小写不敏感）本身；它们自身不可删除，但其下任意嵌套目录与文件均可删除，包括全部数据库文件。
4. **可删除项白名单**：扫描时“可删除项”只收录目录名（不区分大小写）命中 `caches`、`cache`、`tmp`、`temp`、`logs`、`log`、`.cache`、`.tmp` 的目录；最上层匹配目录作为候选，嵌套在其他候选内的子目录不会重复统计。
5. **符号链接处理**：删除过程中对从容器根到目标父目录的每一级组件做 `lstat`，中间遇到符号链接立即拒绝；目标本身为文件、符号链接、目录或特殊文件均可删除，其中符号链接只解除链接本身、不跟随目标。
6. **数据库文件标记**：`.sqlite`、`.sqlite3`、`.db`、`.realm`、`.mmkv`、`-wal`、`-shm`、`-journal`、`MM.sqlite`、`WCDB.dat`、`keychain-*.db`、`tcc.db` 等仅作为扫描/列表元数据标记，不会阻止删除或写入；删除前请务必确认已完成备份。
7. **二次校验**：扫描与导出不跟随符号链接；实际清理或快捷删除前必须由用户在界面二次确认，ViewModel 与 ObjC 层会再次校验路径与策略。
8. **远程指令约束**：Mac 远程 `list` / `read` / `write` / `mkdir` / `symlink` 同样拒绝容器根目录之外的路径、`..` 和任何符号链接组件；`read` / `write` 支持 `offset` 分块传输，单次默认上限 32 MB。
9. **备份与恢复安全**：备份读写采用分块传输（默认 8 MB 一块），先写临时目录再原子移动；恢复前校验备份归属当前容器与目录、每个清单路径为安全相对路径且位于 payload 内、payload 文件大小与清单一致。

## 数据保存位置

| 数据 | 位置 |
| --- | --- |
| Mac 目录备份 | `~/Library/Application Support/ZTAppCleanMac/Backups/<时间戳>-<id>/`（含 `manifest.json` 与 `payload/`） |
| Mac 删除统计 | `~/Library/Application Support/ZTAppCleanMac/deletion-stats.json` |
| Mac 预览临时文件 | `/tmp/ZTAppCleanMac/Previews`（重新预览、断开连接或退出 App 时清理） |
| iOS 导出报告/目录 | 本应用 `Documents/Exports` |
| iOS 预览临时文件 | 应用临时目录（关闭预览弹层后自动清理） |

## 为什么数据清理不提供 CLI 或 MCP

针对手机 App 数据的读取、导出、清理与删除，本项目**刻意不提供命令行工具（CLI）、MCP Server、Agent 工具接口或面向自动化的 SDK**，数据操作只在 iOS 与 macOS 两个图形界面 App 内完成。这是有意的安全取舍，而不是功能缺失。仓库中的 `ztappclean-install` 仅用于下载、签名与安装 App，不接触任何手机数据。

- **数据高度敏感**：App 容器内包含聊天记录、聊天媒体、账号与登录态、支付数据、通讯录、位置、健康信息及数据库文件。这类数据一旦被工具化暴露，极容易被批量读取、复制到临时目录、上传或提交给第三方服务。
- **避免让 AI 直接操作数据**：面向数据读取、导出与清理的 CLI 与 MCP 天然适合被 AI Agent、脚本或自动化流水线调用。一旦接入模型，模型可能读取完整文件内容、将其带入上下文或上传到云端进行分析；日志、提示词、引用片段和第三方模型服务都可能造成二次留存与泄漏。
- **降低误操作与越权风险**：自动化调用缺少人工判断，容易把数据库、聊天媒体或账号配置误认为“缓存”，也可能在提示注入、循环重试或错误参数下执行批量删除；本项目中的删除不可逆。
- **坚持人工确认（human-in-the-loop）**：所有清理与删除都必须由人在图形界面中主动选择、核对目录清单、完成二次确认；备份、恢复、预览与删除统计也只保留在本机。
- **避免扩大攻击面**：现有的 TCP/NDJSON 协议仅用于同一局域网内已配对的 Mac 管理端图形界面与 iOS 采集端之间的通信，没有 TLS 和认证，不应作为公开自动化接口暴露，也不应被封装为 AI 工具、远程服务或上传通道。

如果你基于 AGPL-3.0 进行二次开发，请同样谨慎：不要为了方便而将本项目包装成让 AI 自主读取、上传、分析或删除设备数据的 MCP/CLI 服务；如确有自动化需求，应将操作限制在用户明确知情、人工确认、数据最小化且仅本机处理的范围内。

## 通信协议

Mac 管理端与 iOS 采集端之间通过 TCP 换行分隔 JSON（NDJSON）通信：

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
| `delete` | 删除目录或文件（受容器路径策略约束，需经界面二次确认） |

协议未加密且无认证，仅用于本机图形界面之间的局域网通信，仅应在可信局域网或隔离网络中使用，不要暴露到公网，也不要封装为 CLI、MCP 或 AI Agent 自动化接口。

## 项目结构

```text
ZTAppClean/
├── project.yml                         # XcodeGen 工程定义（iOS/Mac target 与测试）
├── ZTAppClean.xcodeproj                # 生成的 Xcode 工程
├── Shared/
│   ├── BridgeProtocol.swift            # 两端共享的 NDJSON 协议编解码与格式化
│   ├── L10n.swift                      # 本地化辅助（按系统语言加载显式词条表）
│   └── Localization/                   # 中英文词条表
├── ZTAppClean/                         # iOS 采集端 target
│   ├── App/                            # SwiftUI 入口、主界面、目录树、预览、监听状态
│   ├── Network/CommandServer.swift     # TCP/NDJSON 指令服务（NWListener）
│   ├── ViewModel/CleanerViewModel.swift# 状态管理、后台队列调度、远程指令处理
│   ├── Models/                         # 扫描/清理模型、目录树、重试策略
│   ├── Core/
│   │   ├── Hotd0gShim.h                # 上游 hotd0g 头文件
│   │   ├── Hotd0gShim.m                # 上游 hotd0g（GPL-3.0-or-later，含本地 carrier 回退修改）
│   │   ├── HDCleanPolicy.h/.m          # 路径归一化、固定沙盒目录保护、白名单与数据库标记
│   │   └── HDCleaner.h/.m              # 扫描、删除、导出、容器发现、目录读写
│   └── Resources/                      # Info.plist、本地化权限文案、App 图标
├── ZTAppCleanMac/                      # macOS 管理端 target
│   ├── ZTAppCleanMacApp.swift          # macOS App 入口
│   ├── MacCleanerModel.swift           # TCP 客户端、自动扫描、备份恢复、预览、统计
│   ├── MacContentView.swift            # 工作台、目录树、弹窗、备份/日志 sheet
│   └── Resources/                      # Info.plist、本地化权限文案、App 图标
├── ZTAppCleanTests/                    # iOS 核心单元测试
├── ZTAppCleanMacTests/                 # Mac 客户端与协议集成测试
├── tools/ztappclean-install/           # 免 Xcode 签名安装 CLI（Go，macOS 稳定 / Windows 实验性）
├── skills/ztappclean-install/SKILL.md  # AI 免 Xcode 安装 Skill
├── docs/install-without-xcode.md       # 免 Xcode 安装与续签使用说明
├── .github/workflows/release-unsigned-ipa.yml # 未签名 IPA 与 CLI 构建/发布工作流
├── README.md                           # 本文件
├── IMPORTANT_NOTES.md                  # 平台限制、安全清单与实现要点
└── PROJECT_INDEX.md                    # 工程索引与模块职责
```

分层关系：

- iOS：`SwiftUI View / CommandServer -> CleanerViewModel（主线程状态，后台串行队列调用 C 接口）-> ObjC Bridge -> HDCleaner/HDCleanPolicy + Hotd0gShim -> POSIX/XPC`
- Mac：`SwiftUI View -> MacCleanerModel（NWConnection 客户端、请求/响应匹配）-> Shared BridgeProtocol -> LAN TCP -> iOS CommandServer`

## 测试

```sh
# iOS 核心单元测试（将模拟器名称替换为本机可用设备）
xcodebuild -project ZTAppClean.xcodeproj -scheme ZTAppClean \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -derivedDataPath /tmp/ZTAppClean-dd \
  CODE_SIGNING_ALLOWED=NO test

# macOS 管理端客户端与协议测试
xcodebuild -project ZTAppClean.xcodeproj -scheme ZTAppCleanMac \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/ZTAppCleanMac-dd \
  CODE_SIGNING_ALLOWED=NO test

# 免 Xcode 安装 CLI 测试
cd tools/ztappclean-install && go test ./... -count=1
```

测试覆盖：

- `HDCleanPolicyTests`：路径归一化、根目录匹配、固定沙盒目录保护、可删除项目录名白名单（大小写不敏感）、数据库文件元数据标记、相对目录策略。
- `HDCleanerTests`：扫描统计与候选白名单筛选、截断、嵌套目录删除、目录连同数据库完整删除、单个普通文件/数据库文件/符号链接删除、固定沙盒目录/容器根/外部路径/符号链接父组件拒绝、报告与目录导出、列目录（含符号链接目标）、分块读写、创建目录/符号链接、目录占用统计、容器元数据解析、应用显示名与容器结构/偏好文件 Bundle ID 推断。
- `DirectoryTreeTests`：目录树排序与嵌套、懒加载直接文件、空目录/加载中/读取失败占位、快捷删除策略、自动重试最多 3 次策略、预览临时文件名清理。
- `LocalizationTests`（iOS/Mac）：中英文词条 key 集合一致、英文翻译不含中文字符、占位符类型/数量/顺序一致、关键本地化 key 覆盖、按指定语言格式化、文件时间戳摘要。
- `MacClientTests`：真实 TCP/NDJSON 连接 Mock Server，覆盖连接、ping、设备 connect、状态与断开、`discover` 过滤 App 容器与异步 `size`、自动扫描、目录树懒加载与断开清理、预览格式分类与 App 内预览/临时文件清理、多选预览与批量读取、目录与文件混合批量删除、目录备份（清单、payload、目录与符号链接）、大文件分块备份与恢复、恢复校验失败、删除大小统计与持久化、Shift 范围选择。
- `tools/ztappclean-install/main_test.go`：覆盖平台资源哈希固定、Apple ID 参数不含密码、设备 UDID 解析与错误、下载与 SHA256 校验、tar.gz/zip 解压、cider 下载/强制更新、doctor/login/install/refresh/status/team/trust 流程、状态持久化与退出码。

开发验证时 iOS 测试 45 个、Mac 测试 25 个全部通过。模拟器测试不覆盖真机 XPC 连接与沙盒逃逸授权。免 Xcode 安装 CLI 的 macOS 真机签名安装需要用户本人使用自己的 Apple ID 与解锁设备完成；已验证的部分与未验收边界见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。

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

免费 Apple ID 的签名通常 7 天后过期。使用免 Xcode 安装流程时，请在到期前连接并解锁设备后运行 `ztappclean-install refresh` 续签（详见 [docs/install-without-xcode.md](docs/install-without-xcode.md)）；用 Xcode 安装时则重新构建安装。请使用付费 Apple 开发者账号以获得更长有效期，并在重装前保存需要的备份与统计文件。

## 已知限制

- App 本体只能在 macOS 上用 Xcode 与 iOS SDK 构建，并在已签名的真机 App 进程内运行；普通用户可用免 Xcode 安装流程在 macOS（稳定）或 Windows（实验性）为自己编译好的未签名 IPA 签名并安装，但 Windows 仍无法运行或产出纯 Windows 利用程序，模拟器无法完成漏洞授权。
- 依赖上游 hotd0g 使用的私有 XPC 服务、私有框架、bookmark 二进制布局、`fsgetpath` syscall 和 PhotosFileProvider 路径穿越；系统修复或内部实现变化后可能失效。
- 进程以 `mobile` 用户身份运行，没有 root，也不越狱；不能修改 App 安装包、不能访问 `/System`、`/usr`、`/Applications`、`/private/var/root`、`/private/var/db` 等系统路径；不能绕过 TCC、实时 Health 或数据保护。
- 除固定目录 `Documents` / `Library` / `tmp` / `SystemData` 本身外不限制删除目标，目录与单个文件/符号链接均可快捷删除；删除会连同数据库文件一起移除且不可逆，请先在 Mac 端完成备份并确认可恢复，不要删除正在运行的关键 App 数据。
- 清理释放空间受目标 App 自身缓存重建行为影响，实际释放空间可能与界面预计值有差异。
- 除 `FPCarrier` 的自身书签优先/CloudDocs 回退以及 `hd_photos_grant` 无 carrier 时的 `hd_grant` 回退外，`Hotd0gShim` 其余实现保持上游原样；其连接失效后不清理全局代理等既有细节仍然存在。
- Mac 管理端与 iOS 采集端之间使用明文 TCP/NDJSON，无 TLS 和认证；仅在可信局域网或隔离网络使用。
- iOS 采集端进程退出或权限 token 失效后，Mac 管理端需要重新连接并授权；后台音频保活只能降低被挂起概率，不能保证系统永不回收。
- 导出大目录会复制数据到本应用 `Documents/Exports`，请确保剩余存储空间充足，使用后清理导出副本。
- 本项目不提供 App Store 分发或预签名 ipa；用户需使用自己的 Apple ID 为未签名 IPA 签名（可用免 Xcode 安装 CLI），不能共用证书分发，且需遵守免费账号 7 天有效期、最多登记 3 台设备、每设备最多 3 个自签 App 等 Apple 开发者协议限制及当地法律法规。

## 许可协议与致谢

- 本项目使用 **GNU Affero General Public License v3.0（AGPL-3.0）** 开源，完整许可证文本见 [LICENSE](LICENSE)。
- 使用限制声明：本项目仅用于技术研究与学习交流，严禁任何形式的商业使用。需要说明的是，AGPL-3.0 本身是开源许可证，允许在遵守其条款的前提下进行商业使用；上述声明是本项目的使用边界与作者立场，不构成对 AGPL-3.0 条款的修改。如确需在商业场景中使用或分发，请先取得作者明确授权，或考虑改用非商业许可证。
- 如果你修改本项目并通过网络向用户提供服务，AGPL-3.0 要求你向这些用户提供对应修改版本的完整源代码；分发二进制或修改版本时也需遵守 AGPL-3.0 的相应义务并保留原有版权与许可声明。
- `ZTAppClean/Core/Hotd0gShim.[hm]` 来自 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)，作者 Simon Münch (lostfnm)，原许可为 GNU GPL v3.0 或更高版本（GPL-3.0-or-later）；原始版权与许可声明保留在源文件中。本项目对其的本地修改是在 `FPCarrier` 中优先从本应用 `Documents` 书签提取 FileProvider carrier，并在 `hd_photos_grant` 无 carrier 时回退 `hd_grant`。
- `tools/ztappclean-install` 的签名安装后端使用 [cider-cli](https://github.com/Battzz/cider-cli) v0.1.6（MIT，Copyright 2025 Muonagi）；固定下载地址与 SHA256 见 [docs/install-without-xcode.md](docs/install-without-xcode.md)。
- 感谢 lostfnm/hotd0g、cider-cli 及上游研究者的开源工作。
- 本项目与 Apple Inc. 无关联；iPhone、iPad、iOS、macOS、Xcode 等为 Apple Inc. 的商标。
