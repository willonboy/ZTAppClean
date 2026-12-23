# 重要说明

本文记录苏打清理（SodaClean）的平台限制、能力边界、真机前提与操作安全事项。这些说明与 `README.md`（英文默认）、`README.zh-Hans.md`（简体中文）、`PROJECT_INDEX.md` 同等重要，修改功能或对外交付前请先阅读。

## 1. 适用范围与合规

- 本项目基于公开的 `lostfnm/hotd0g` 沙盒逃逸 PoC，发布时属于公开零日利用链路。
- 仅可用于自己拥有或明确获得授权的设备；不得用于他人的设备或数据。
- Apple 修复漏洞后功能即失效；不要将本项目打包上架 App Store 或作为恶意控制工具分发。
- 项目不提供 root，不绕过 Keychain、TCC、数据保护或系统完整性校验。

## 2. 平台限制（为什么不能在 Windows 直接运行 App）

- 最终产物必然是一个 **iOS App**，需要在目标 iOS 真机上的**已签名 App 进程内**执行。漏洞利用依赖 `NSXPCConnection` 连接 `com.apple.siri.VoiceShortcuts.xpc`、`sandbox_extension_consume` 消费当前进程的沙盒扩展、以及 `fsgetpath` 查询设备卷 inode，这些都是设备进程内 API，无法从 Windows 通过 USB 或网络远程调用。
- 构建和签名需要 macOS、Xcode 和 iOS SDK。当前工程是原生 SwiftUI + Objective-C 工程，Windows 上不能直接编译或运行。普通用户安装阶段无需本机 Xcode：仓库提供 `sodaclean-install` 使用预构建的未签名 IPA 完成签名与安装（macOS 稳定，Windows 实验性，见 `docs/install-without-xcode.md`）。
- Windows 只能承担辅助角色：编辑源码、通过远程 Mac/CI 构建，或使用实验性的 `sodaclean-install`（需要 Apple 设备驱动）签名安装预构建的未签名 IPA；真正的利用和文件访问仍发生在真机上的 iOS App 内。
- 本项目已实现 **macOS 管理端（苏打清理 Mac / SodaCleanMac）+ iOS 采集转发端（苏打清理 / SodaClean）** 的局域网控制结构：iOS App 已启用 `audio` 后台模式并循环播放静音音频以尽量保持后台运行，但锁屏、低电量或系统资源紧张时仍可能被挂起或终止，进程退出后沙盒扩展失效，需要重新启动并授权。Windows 仍不能直接运行 iOS 端或 Mac 端 App；也不应将该控制结构用于武器化控制他人设备。
- 模拟器只用于编译和界面验证。模拟器没有真机的 `siriactionsd`、沙盒守护进程、私有框架和真实文件系统权限，**无法完成漏洞授权和真实清理**。

## 3. 能力边界（不是 root，也不是全盘访问）

- 上游 hotd0g README 声称影响 iOS 15.0–27.3 (RC)，可读写 `/private/var/mobile/Containers`、`/private/var/mobile/Media`、`/private/var/mobile/Library` 下由 `mobile` 用户拥有的数据，但排除 Keychain、TCC 和实时 Health 数据。
- 本项目实际只对以下容器根目录授权（通过上游 `hd_photos_grant`）：
  - `/private/var/mobile/Containers/Data/Application`
  - `/private/var/mobile/Containers/Shared/AppGroup`
  - `/private/var/mobile/Containers/Data/PluginKitPlugin`
- 因此可以管理其它三方 App 的**数据沙盒文件**（如微信的主数据容器和 AppGroup 共享容器），但这不等于接管 App 或拥有系统权限：
  - 进程仍以 `mobile` 用户身份运行，没有 root，也不是越狱
  - 不能修改 App 安装包（bundle 位于 `/private/var/containers/Bundle/Application`，不在授权范围内）
  - 不能访问 `/System`、`/usr`、`/Applications`、`/private/var/root`、`/private/var/db` 等系统路径
  - 不能读取其他 App 的 Keychain 条目，不能绕过 TCC、实时 Health 或数据保护（锁屏未解锁时受保护文件仍不可读）
  - 不能继承其他 App 的 entitlements、iCloud 或 Keychain 身份
  - 当前 PoC/工程只做用户态文件读写，不能操作其他进程内存或内核
- 权限 token 只在当前 App 进程生命周期内有效；App 重启后需要重新连接和授权。
- 除 `FPCarrier` 的自身书签优先/CloudDocs 回退以及 `hd_photos_grant` 无 carrier 时的 `hd_grant` 回退外，上游 `Hotd0gShim.[hm]` 保持原样未修改；其 `hd_connect` 在连接失效后不会清理全局代理，出现 `!! INVALIDATED` 后建议重启 App 重新连接。

## 4. 构建、签名与设备前提

- 工程 `IPHONEOS_DEPLOYMENT_TARGET = 17.0`，不是上游声称的 iOS 15.0；低版本系统未在工程中配置。
- `project.yml` 中 `DEVELOPMENT_TEAM` 为空，Bundle ID 为 `com.zt.appclean`（原上游为占位符 `com.example.hotd0g`）。真机运行前必须配置自己的开发者签名。
- 真机安装受 Apple 签名约束：需要已签名的 ipa、设备信任开发者证书并开启开发者模式；免费开发者账号的签名通常 7 天后失效，需要重签。免 Xcode 安装流程可通过 `sodaclean-install install` 使用自己的免费 Apple ID 签名，并在到期前用 `refresh` 续签；免费账号同一时间最多登记 3 台设备、每台设备最多保留 3 个自签 App、最多 10 个 App ID，不能共用证书分发。
- 需要设备系统仍存在对应漏洞；系统更新修复后本工具无法工作。
- `FPCarrier` 优先从本应用 `Documents` 目录的书签提取 FileProvider 标识（无需登录 iCloud Drive）；自身书签不可用时再回退到 `/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs`。若两条路径都无法获得 carrier，`hd_photos_grant` 会回退尝试 `hd_grant`，仍失败时返回 `no carrier`。
- 首次运行前需要设置好 Xcode 签名；XcodeGen 仅用于重新生成工程文件，不是运行时依赖。普通用户不安装 Xcode 时，按 `docs/install-without-xcode.md` 使用 `sodaclean-install` 与 AI Skill（`skills/sodaclean-install/SKILL.md`）完成签名、安装和续签；AI 不得索要或代填 Apple ID 密码与登录验证码，登录必须由用户在本地可交互终端执行。
- 苏打清理 Mac 提供首次启动“iOS 设备管理”向导与顶部常驻入口，构建时通过 `project.yml` 的 pre-build 阶段将 `sodaclean-install` 内置到 App（需要 Go 1.22+），界面不显示内部路径或工具名，也不要求用户选择安装器；封装其 `setup`/`doctor`/`login`/`install`/`status`/`refresh` 并读取 `--json` 输出。GUI 自动获取最新正式 Release 的未签名 IPA 并校验 SHA256，不要求用户选择 IPA/下载地址/SHA256，也不要求填写 Team ID/Bundle ID（应用标识首次运行自动生成并仅保存在本机）；仅保留可选的 Apple ID 邮箱设置。“打开终端登录”会生成 `.command` 脚本交给系统终端执行交互式 `login`，密码与验证码不进入 GUI、日志或命令行参数；GUI 不保存凭据。本机按 UDID 将安装记录保存到 `~/Library/Application Support/SodaCleanMac/ios-device-installs.json`，用于离线设备到期提醒与一键续签。

## 4.1 macOS 管理端与局域网桥接

- `SodaCleanMac`（macOS 14.0+）通过 TCP 上的加密桥接协议 v2 与 iOS App 通信；iOS 端用 `NWListener` 监听默认端口 `18787`（被占用时回退随机端口并在界面显示），并通过 Bonjour 广播 `_sodaclean._tcp`，服务名为 `SodaClean-设备名`。iOS 端使用 `BackgroundAudioKeeper`（`AVAudioSession` `.playback` + `.mixWithOthers` 循环静音 WAV）并配置 `UIBackgroundModes: audio`，进入后台后仍尽量保持监听。
- iOS 监听失败（含 `NWError -65569 DefunctConnection` 等）会自动退避重试最多 3 次，旧 listener 的状态回调通过代际计数隔离；3 次仍失败时显示“重试监听”按钮，App 切回前台时也会自动恢复监听。iOS 启动后还会自动连接 `VoiceShortcuts.xpc` 并枚举 App 容器，失败自动重试最多 3 次，3 次仍失败才显示手动“连接 VoiceShortcuts.xpc”与“枚举已安装应用容器”按钮；自动发现后优先选中微信并自动扫描。
- iOS 本机目录明细使用可折叠/展开的目录树：展开目录时按需调用 `HDCleanListDirectory` 加载直接子目录与文件（失败可再次折叠展开重试），点击常见类型文件通过系统 Quick Look 快速查看；预览按 4 MB 分块读取到临时目录 `tmp/SodaClean/Previews/<UUID>/<文件名>`，单文件上限 512 MB，预览弹层标题栏提供“用其他 App 打开”分享入口和关闭按钮，关闭后清理临时文件；`QLPreviewController.canPreview` 判定无法预览的类型（如 zip 压缩包）会显示“该文件类型无法在应用内预览”和“用其他 App 打开”按钮，通过系统分享面板交给其他 App 处理。选择或切换目标容器后自动触发授权并扫描，无需再手动点击“授权并扫描”。
- 两端文件行信息均显示创建时间与修改时间：iOS `list` 返回 `createdAt`/`modifiedAt`（文件系统 epoch 秒），iOS 与 macOS 的 `RemoteEntry` 解析后按本地时间 `yyyy-MM-dd HH:mm` 展示；旧版服务端响应缺失时间戳或时间戳为 0 时不显示该行。
- iOS 主界面滚动性能：目录树行由 `CleanerViewModel.directoryTreeRows` 缓存并在展开/加载变化时重建，`Form` 直接 `ForEach` 懒加载行；日志迁到独立 `LogStore`（0.3 秒合并刷新），容器大小迁到独立 `ContainerSizeStore`（每 8 个或 0.4 秒合并），避免日志和后台大小计算反复刷新整个主界面。
- Mac 端默认通过 `NWBrowser` 浏览 `_sodaclean._tcp` 自动发现设备，主机输入框默认为空，可点击发现的设备连接，也可手动填写 iOS 页面显示的 IP 和端口；连接失败时会提示检查同一局域网、iOS 保持运行、本地网络权限和端口。连接后自动完成 `ping` / `connect` / `discover` 并扫描首选容器。
- 真机与 Mac 需处于同一局域网；iOS 首次监听会触发本地网络权限提示，必须允许。模拟器联调时 Mac 可连接 `127.0.0.1` 与界面显示的端口，或依赖 Bonjour 发现。
- 桥接协议 v2：TCP 连接后先完成 X25519 握手，使用 CryptoKit 的 X25519、HKDF-SHA256 与 ChaChaPoly 派生双向会话密钥；握手后所有命令和响应都在长度前缀加密帧中，未认证连接不会进入命令处理。旧版明文 NDJSON 客户端会被拒绝，不提供降级。
- 新 Mac 首次连接时，iOS 会弹出连接请求，显示 Mac 名称与地址；用户确认这是自己的 Mac 后点击允许。该流程没有短码或带外校验，只应在可信局域网中使用，防止主动中间人伪造配对请求。 配对弹窗 60 秒无操作会自动关闭；超时后同一 Mac 30 秒内不再弹窗，所有新 Mac 共享 10 秒全局冷却。用户点击拒绝后，同一 Mac 5 分钟内不再弹窗。客户端在弹窗期间断开连接时，同一 Mac 30 秒内不再弹窗，所有新 Mac 共享 10 秒全局冷却。已授权 Mac 的身份公钥保存在本机 Keychain，可在“更多工具 > Mac 管理端接入 > 已授权 Mac”中查看或撤销。
- 配对批准即唯一授权：之后该 Mac 可执行 `write` / `delete` / `mkdir` / `symlink` / `rulesources set`，不再重复弹窗确认；撤销授权会立即关闭该 Mac 的连接。`permissions` 的 `request_modify` 仅为旧客户端兼容保留，对已配对 Mac 直接返回允许。
- 授权仅保存在本机 Keychain；撤销会立即关闭该 Mac 的连接。仍只应在可信局域网或隔离网络中使用，不要将端口映射到公网。
- 远程指令：`ping`、`status`、`identity`、`connect`、`discover`、`scan`、`delete`、`list`、`read`（支持 `offset`）、`write`（支持 `offset`）、`mkdir`、`symlink`、`size`、`permissions`（`status` / `request_modify`）。请求 `{id, command, params}`，响应 `{id, ok, result}` 或 `{id, ok:false, error}`。原 `delete` 的 `dryRun` 预演参数已移除；若旧客户端传入 `dryRun: true`，iOS 端会直接返回错误而不会执行删除。
- `discover` 仅枚举 `Data/Application` 下的 App 主容器；同时枚举 `Shared/AppGroup` 容器并按标识归属附加 `groupContainerPaths` 到对应 App，App Group 数据会计入应用总占用，并在扫描目录树中作为不可删除的 `App Group` 顶层分组展示（共享数据可查看和清理）；Extension 容器仍可按显式路径使用远程文件操作，不在列表中单独展示。应用名称依次尝试容器 metadata、`LSApplicationWorkspace` 本地化名称、两端拉取的 `config/app-names.json`（raw GitHub 与 jsDelivr CDN 节点并行请求，缓存 24 小时）、内置 Bundle ID 名称表，最后回退 Bundle ID / UUID；Mac 管理端在 `discover` 时同样拉取并缓存该配置，手动刷新会强制更新；远端配置更新后无需发版即可动态调整系统未返回名称的 App 显示名。
- 受限系统上 `LSApplicationWorkspace` 返回空、容器 metadata plist 为 root 所有且 `open` 返回 `errno=1`，因此 `HDCleanInferIdentifierFromContainer` 会扫描 `Library/Saved Application State`、`Library/Preferences`、`Library/SplashBoard/Snapshots`、`Library/HTTPStorages`、`Library/Caches`、`Library/Application Support` 并按可信度打分推断 Bundle ID，过滤 Apple 内置噪音域与统计/SDK 域；已知常见应用的 Bundle ID 通过映射表显示中文名。
- Mac 目录树文件行支持本机预览与多选批量操作：双击文件行或点击眼睛图标打开；图片、文本、HTML、视频在 App 内直接预览，其他格式或解码失败回退 macOS Quick Look；按分块 `read` 下载，不受 32 MB 单次读取限制；默认 16 MB 以内的小文件仅保存在内存，超过上限的文件、视频与 Quick Look 文件写入 `/tmp/SodaCleanMac/Previews/<UUID>/<原文件名>`；重新预览、断开连接或退出 App 时清理。预览中左右/上下方向键切换同级文件，Esc 关闭。目录树勾选行可批量预览、批量读取到 Mac、批量备份目录与批量删除可删除目录（二次确认）；独立“真机文件浏览”sheet 已移除。目录树目录行与文件行右侧均提供垃圾桶“快速删除”按钮（二次确认后经远程 `delete` 删除并重新扫描），多选行后目录树上方显示批量操作栏且右击菜单提供批量入口，可批量删除选中的目录与文件；按住 Shift 点击勾选框可按当前可见顺序连续选择；勾选任意目录会将其下所有目录与文件显示为已选，顶层固定沙盒目录同样可勾选但目录本身不会被删除；删除与重新扫描期间详情区显示加载遮罩与进度动画；目录树行结果使用缓存，避免滚动和选择时逐行重算全量选择。Mac 端删除统计分两层持久化记录：`真机总清理空间` 汇总本机记录的所有 App 累计释放字节/文件/目录/操作次数，`当前 App 本机已删` 按当前容器路径统计并在侧栏 App 行显示；仅实际删除成功计入。右击目录提供“快速删除”（沙盒固定目录本身禁用，其余目录可用）、“备份此目录”、“恢复最新备份”、“查看备份记录...”，右击文件提供“本机预览”“读取到 Mac”与“快速删除”。备份保存在 `~/Library/Application Support/SodaCleanMac/Backups/<时间戳>-<id>/`（`manifest.json` + `payload/`）：备份普通文件、数据库、目录列表与符号链接目标，只有无法读取目标的符号链接与特殊文件跳过；读写采用分块传输，不受 32 MB 限制；恢复校验容器/目录归属、安全相对路径与 payload 大小，随后创建目录、写回全部文件（含数据库）并恢复符号链接，不删除目标目录中多余文件。
- 远程 `delete` 受 `HDCleanPolicy` 与 `HDCleanDeleteItems` 约束：只允许固定容器根目录内、除 `Documents` / `Library` / `tmp` / `SystemData` 固定目录本身以外的任意目录与文件（含数据库文件、符号链接与特殊文件）；上述固定目录自身拒绝删除，其子目录可递归删除，子目录中的数据库文件随目录一起删除；单个文件仅删除目标本身并保留父目录，目标为符号链接时只解除链接本身、不跟随目标；容器根、`..` 与路径中间组件中的任何符号链接仍拒绝。iOS 与 Mac 目录树的目录行和文件行均提供快捷删除按钮，实际清理或快捷删除前必须二次确认，ViewModel/模型与 ObjC 层会再次校验。
- 远程 `list` / `read` / `write` / `mkdir` / `symlink` 强制路径位于固定容器根目录内，拒绝 `..` 与任何符号链接组件；单次读写默认上限 32 MB，支持 `offset` 分块；`write` 允许覆盖数据库文件（`.sqlite/.db/.realm/.mmkv` 等）与普通文件，上传或恢复前必须在 Mac 端确认目标路径和内容。
- 每次 `list` / `read` / `write` / `mkdir` / `symlink` / `size` / `delete` 前会按目标容器（及归属 App Group）重新执行 `hd_photos_grant`，权限 token 只在当前 iOS App 进程生命周期内有效；iOS 端退出或授权失效后 Mac 端需重新连接并授权。
- 枚举 App 后自动逐个统计占用磁盘大小：iOS 本机使用 `HDCleanDirectoryUsageForContainer`（主容器 + 归属 App Group，不跟随符号链接），Mac 端通过远程 `size` 指令按容器路径计算合并后大小；结果缓存在界面，断开连接或重新枚举时清空。

- 在线规则：iOS 与 Mac 的“可删除项”页面默认只列规则命中项。Mac 端规则库卡片可展开“编辑规则 URL”，通过 `rulesources` 的 `get`/`set`/`validate` 与 iOS 同步；iOS 负责 HTTPS、重复地址、返回 JSON、bundleId、路径、正则与危险 `allow` 校验。校验失败时 Mac 仍可保存规则源，但会保持禁用并显示错误，避免无效规则参与清理。iOS 规则添加页支持扫描二维码填入 HTTPS URL，需要相机权限；模拟器无法验证相机扫码和真实网络拉取。

## 5. 通用安全清理流程（适用于微信 / 钉钉 / 支付宝等）

核心原则：**先留后路，再只读盘点；确认可再生后才删，永远不碰核心数据。**

### 阶段一：留后路（开始前必须完成）

1. 用 Finder 做一次加密的本地完整备份，并实际确认备份可恢复。
2. 对聊天类 App（微信、钉钉等）额外用官方客户端再备份一份聊天记录 / 文件；支付宝在操作前确认账号可正常登录、支付验证方式可用。确认备份可恢复后再继续。
3. 从多任务中划掉目标 App（微信 / 钉钉 / 支付宝），确保没有进程正在写数据库或缓存。操作过程中不要重新打开目标 App。
4. 设备保持解锁并连接稳定电源，避免清理中锁屏导致受保护文件不可读或中途断电。

### 阶段二：只读盘点（不删除任何文件）

5. 对目标 App 的**主容器**和所有关联的 **AppGroup 容器**分别执行只读扫描；应用数据可能同时分布在多个容器中。
6. 查看递归目录列表及各自占用，按大小排序，先找出占用最大的目录和疑似缓存目录。
7. 把候选目录导出到本应用 `Documents/Exports`，再拷到电脑上离线查看内容，确认其中是**可再生缓存 / 临时数据 / 日志**，而不是聊天数据库、聊天媒体、账号凭证、支付数据或离线文件。
8. 如果候选目录内容不确定，宁可不删。工具只保护少量固定沙盒目录本身，删除范围已放开到任意子目录，数据库与其它文件都会被删除，必须由人工确认并提前备份。

### 阶段三：先列删除清单，再二次确认

9. 优先选择确认可再生的缓存/临时/日志子目录，例如 `Library/Caches`、`tmp` 子目录、`Logs`、缩略图、表情/贴图缓存、视频号/朋友圈/小程序缓存等；固定目录 `Documents`、`Library`、`tmp`、`SystemData` 本身不可删除。具体目录名随版本变化，以实际扫描结果为准。
10. 不要删除包含聊天数据库、聊天媒体、账号与支付数据的目录；如确需删除，先使用目录树“备份此目录”并验证可恢复。
11. 确认无误后执行“清理选中项”，并在二次确认弹窗中再次核对目录数量和预计释放空间。

### 阶段四：删后验证与回滚

13. 清理完成后启动目标 App，检查登录状态、聊天记录、图片/视频/文件、收付款等核心功能是否正常。
14. 出现异常立即停止继续操作，用事先准备的设备备份（或聊天记录备份）恢复。
15. 实际释放空间可能与界面预计值有差异，取决于目标 App 是否重建缓存以及文件系统统计方式。
16. 导出目录可能包含隐私数据（聊天缓存中也可能残留缩略图、联系人头像等），分析完成后及时删除本应用 `Documents/Exports` 中的导出内容；导出大目录前确认设备剩余存储空间。

### 各 App 补充说明

| App | 常见 Bundle ID（以实际枚举为准） | 数据位置 | 绝对不能碰 | 额外注意 |
| --- | --- | --- | --- | --- |
| 微信 | `com.tencent.xin` | 主容器 + 多个 AppGroup（小程序、扩展、分享） | `Documents` 下聊天数据与媒体、`MM.sqlite`、`WCDB.dat` 及 `-wal/-shm/-journal` | 表情/贴图缓存需区分已下载表情资源与缓存，不确定的先导出查看；微信自带存储管理不能按此粒度清理，这是本工具的目标场景 |
| 钉钉 | `com.laiwang.DingTalk` | 主容器 + AppGroup（审批、文档、开放平台等扩展） | `Documents`、`Library/Application Support` 中的数据库/文件、`Library/Preferences`、聊天附件与审批/文档缓存中的离线文件 | 钉钉的 `Library/Caches`、`tmp` 通常是安全候选；`Application Support` 内即使出现名为 `Caches` 的子目录，也必须先导出确认不含离线聊天文件或数据库再决定 |
| 支付宝 | `com.alipay.iphoneclient` | 主容器 + AppGroup / 扩展容器 | `Documents`、`Library/Application Support`、`Library/Preferences`、SQLite/MMKV/Realm 等数据库与业务凭证文件 | 清除缓存可能导致需要重新登录、重新验证或触发风控；不要在支付/转账过程中操作；只处理确认是可再生展示缓存的目录，任何支付、账单、证件、离线凭证相关目录一律保留 |

补充说明：

- 当前删除策略只保护 `Documents`、`Library`、`tmp`、`SystemData` 固定目录本身及容器根；扫描生成的“可删除项”默认只显示规则命中的文件和目录。没有远程规则时回退到内置通用规则：目录名（不区分大小写）命中 `caches`、`cache`、`tmp`、`temp`、`logs`、`log`、`.cache`、`.tmp`。内置在线规则与用户手动添加的 HTTPS 规则源可补充或排除文件和目录，`deny` 始终优先于 `allow`，远程规则不能覆盖固定目录、容器根、路径穿越和符号链接等硬策略。目录树仍可显式查看和操作任意嵌套目录（含数据库文件，数据库只做元数据标记，不阻止删除或恢复覆盖）。
- 扫描/列表/备份中的数据库标记（`MM.sqlite`、`WCDB.dat`、`keychain-*.db`、`tcc.db`、`.sqlite/.sqlite3/.db/.realm/.mmkv` 与 `-wal/-shm/-journal`）仅用于提示，不再自动跳过；请把标记当作高风险提示，确认已有可恢复备份后再删除。
- 微信/钉钉的聊天数据、支付宝的业务数据可能以数据库文件或普通文件形式存放在 `Library/Application Support`、`Library/Preferences`、`Documents` 或 AppGroup 中；删除这些目录会破坏应用数据，建议优先保留或通过备份/恢复回滚。

## 6. 操作安全清单（精简版）

1. 留后路：加密整机备份并确认可恢复；聊天 App 再用官方客户端备份聊天记录；确认支付宝账号登录与验证方式可用。
2. 停 App：从多任务划掉目标 App，确保数据库没有在写入；清理期间不要重新打开。
3. 只读盘点：分别扫描主容器和 AppGroup，按大小排序；导出候选目录到电脑检查内容。
4. 明确边界：只选经导出或备份确认可再生的目录；删除会包含数据库文件，不碰核心聊天、账号和支付数据，重要操作前先做目录备份。
5. 清单确认：核对删除清单，确认目录备份可恢复后再二次确认执行实际清理。
6. 删后验证：启动 App 检查核心功能；异常就用备份恢复；最后清理本应用中的导出副本。

## 7. 当前验证状态与已知限制

- 已验证：Xcode 27.1 下 iOS 模拟器 96 个测试与 macOS 管理端 46 个测试全部通过（含删除策略、固定目录拒绝、数据库删除、分块读写、备份/恢复数据库、空目录、符号链接与 payload 校验、App Group 统计/删除归属/文件规则、目录树、线性正则、规则校验/增强、规则源 URL、远端应用名称配置、删除记录/规则草稿、桥接握手/加密帧/信任记录与权限简化，以及 CLI JSON 解码、按 UDID 安装记录、安装参数与到期状态），双端构建成功；Mac App Debug 构建已验证首次启动“iOS 设备管理”向导与顶部常驻入口界面；真机（iPhone 13，iOS 27.2.1）目录树右击备份、恢复与快速删除端到端流程已实际验证通过；iOS 模拟器验证应用列表、应用明细、可删除项、目录树与右上角“更多工具”布局，以及自动连接最多尝试 3 次后显示手动按钮且监听端口正常启动。
- 真机诊断：`discover` 返回 334 个仅 App 主容器，通过目录结构推断识别出 150 个应用标识（含微信、支付宝、钉钉、建设银行、铁路12306 等及常见系统应用），184 个仍显示 UUID（离线全量采样显示这些容器基本没有文件或只有系统服务占位，无可用 Bundle ID 线索）；`LSApplicationWorkspace` 返回空应用列表，容器 metadata plist 受沙盒保护无法读取。
- 未验证：未在真实微信、钉钉、支付宝或其它三方 App 容器上验证大范围子目录/数据库删除效果，也未在真机上验证大文件分块备份恢复；需要解锁的真机、未修复系统环境及实际设备数据。
- 免 Xcode 安装器验证：Go 单元测试覆盖平台资源哈希、参数（不含密码）、下载/SHA256、解压、设备解析、`doctor --json`/`status --json --udid`、`refresh --udid --bundle-id`、按 UDID 状态持久化与旧格式迁移、损坏 cider 自动修复及安装/续签流程；macOS 上已实际验证未签名 IPA 构建、`setup` 下载校验 `cider v0.1.6`、真实设备枚举、`doctor --json`/`status --json` 输出，并由用户本人通过 CLI 完成过 Apple ID 登录、签名与 iPhone 真机安装（免费账号约 7 天有效期），`login` 非交互拒绝执行。Mac App 图形界面已完成编译、单元测试与首次启动界面验证，GUI 内实际点击安装/续签仍需在解锁设备上验证；Windows 仅完成交叉编译与测试代码编译检查，真实 Windows + iPhone 端到端流程未验收。
- 依赖私有 XPC 服务、私有框架、bookmark 二进制布局、`fsgetpath` syscall、PhotosFileProvider 路径穿越和固定容器元数据格式；系统版本更新后可能失效。
- 上游 `Hotd0gShim.m` 保留原有的 `performSelector` 和 `syscall` 编译警告。
- 当前目录扫描默认上限为深度 16、条目数 200000，超出会在结果中标记截断。
