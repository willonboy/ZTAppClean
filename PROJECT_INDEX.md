# PROJECT_INDEX.md

## 项目定位
- `ZTAppClean`：基于 `lostfnm/hotd0g` 沙盒逃逸 PoC 的 iOS App 容器缓存盘点与安全清理工具（自有/授权设备；典型目标：微信、钉钉、支付宝等）
- `ZTAppCleanMac`：macOS 管理端，通过局域网 NDJSON/TCP 指令控制 iOS 采集转发端，完成容器枚举、扫描、清理、目录备份/恢复与真机沙盒文件读写
- 仅支持真机利用；模拟器用于编译、UI 与协议验证
- 平台限制、能力边界、真机前提、Mac 网桥安全边界、通用安全清理流程（留后路/只读盘点/导出确认/备份/二次确认/删后验证）与各 App 注意事项见 `IMPORTANT_NOTES.md`，修改功能或对外交付前需同步阅读

## 分层
- 共享协议：`Shared/BridgeProtocol.swift`（NDJSON 编解码、请求/响应构造、默认端口 `18787`、Bonjour 服务类型、类型转换与字节格式化）
- 共享本地化：`Shared/L10n.swift`（`L10n.text`/`format`/`text(_:language:)`/`table(language:)`，通过 `Bundle(for: BundleToken.self)` 定位 app/test bundle 并回退 `Bundle.main`）；词条表位于 `Shared/Localization/{zh-Hans,en}.lproj/Localizable.strings`（key 即中文源文案，`zh-Hans` 表 key=value 并覆盖 `应用名.提示`/`应用名.视频`，`en` 表提供自然英文翻译；`project.yml` 将 `L10n.swift` 与 `Shared/Localization` 加入全部 app/test target，`developmentLanguage` 为 `en`）；双端 `Resources/{en,zh-Hans}.lproj/InfoPlist.strings` 本地化 `NSLocalNetworkUsageDescription`
- iOS 展示层：`ZTAppClean/App/ZTAppCleanApp.swift`（含 `BackgroundAudioKeeper` 静音音频后台保活）、`ContentView.swift`、`DirectoryViews.swift`、`ServerStatusSection.swift`、`ActivityView.swift`
- iOS 网络层：`ZTAppClean/Network/CommandServer.swift`（`@MainActor`，`NWListener` 监听、Bonjour 广播、逐行分发与响应）
- iOS 状态与调度：`ZTAppClean/ViewModel/CleanerViewModel.swift`（`@MainActor`，串行后台队列调用 ObjC；实现 `handleRemoteCommand` 与本地授权/扫描/清理动作复用）
- iOS 模型与解析：`ZTAppClean/Models/ScanModels.swift`（Mac target 复用该文件解析模型，含 `FileTimestamp` 时间解析与格式化、`SystemAppPolicy` 与 `InstalledContainer.isSystemApp` 识别 `com.apple` 系统应用并触发双端高风险清理提示）、`ZTAppClean/Models/DirectoryTree.swift`（目录树构建与扁平展开、`RemoteEntry` 创建/修改时间与预览文件名清理上限、自动重试策略）、`ZTAppClean/Models/DeletionStats.swift`（iOS 端清理统计 `DeletionStats`、按容器归属的 `DeletionStatsAggregator` 与 `Library/Application Support/ZTAppClean/deletion-stats.json` 持久化 `DeletionStatsStore`）
- ObjC 策略与能力：`ZTAppClean/Core/HDCleanPolicy.[hm]`、`HDCleaner.[hm]`
- 上游利用能力：`ZTAppClean/Core/Hotd0gShim.[hm]`（GPL-3.0，来自 lostfnm/hotd0g；本地补充 `FPCarrier` 自身 `Documents` 书签优先与 CloudDocs 回退，以及 `hd_photos_grant` 无 carrier 时的 `hd_grant` 回退）
- macOS 管理端：`ZTAppCleanMac/ZTAppCleanMacApp.swift`（含退出清理预览临时目录的 AppDelegate）、`MacCleanerModel.swift`（`NWConnection` 客户端、自动发现/扫描、目录备份与恢复、App 内预览与 Quick Look 回退、批量操作、两层删除统计 `DeletionStats` 持久化）、`MacContentView.swift`（连接栏、容器侧栏（显示本机已删）、删除统计栏（真机总清理空间/当前 App 本机已删）、扫描工作台、目录树（懒加载直接文件、缓存扁平行、Shift 连续多选与批量操作、固定顶层目录不可选、操作加载遮罩）与右击菜单、`InAppPreviewSheet` 内嵌预览与方向键导航、确认弹窗与备份/日志/可删除项 sheet）
- 工程定义：`project.yml`（XcodeGen），生成 `ZTAppClean.xcodeproj`；双端应用图标分别位于 `ZTAppClean/Resources/Assets.xcassets/AppIcon.appiconset`（iOS 1024 全出血）与 `ZTAppCleanMac/Resources/Assets.xcassets/AppIcon.appiconset`（macOS 16–1024），由 `ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon` 编译
- 免 Xcode 安装器：`tools/ztappclean-install/`（Go 标准库 CLI；`main.go` 命令与流程、`platform_darwin.go` macOS 稳定平台规格、`platform_windows.go` Windows 实验性平台规格、`platform_other.go` 非支持平台占位、`main_test.go`）；`skills/ztappclean-install/SKILL.md`（AI 安装流程与凭据约束）；`docs/install-without-xcode.md`（macOS/Windows 使用说明与限制）；`.github/workflows/release-unsigned-ipa.yml`（无签名 IPA 与三平台 CLI 构建，tag 上传 Release，手动触发保留 artifacts）

## 核心类/函数
- `BridgeProtocol`：`makeRequest`、`makeResponse`、`decodeObject`、`parseRequest`、类型读取与 `formatBytes`
- `CommandServer`：监听 `NWListener`（端口 `18787` 被占用时回退随机端口）、Bonjour `_ztappclean._tcp`（服务名 `ZTAppClean-设备名`）、连接计数、按行解析请求回调 `handler`、响应回写；用代际计数隔离旧 listener 状态回调，失败自动退避重试最多 3 次（随后 `canRetry` 暴露“重试监听”），等待本地网络权限时保留手动重试，App 回前台 `retryIfNeeded` 自动恢复
- `CleanerViewModel`：
  - 本地：启动后 `startAutomaticSetup` 自动连接并枚举 App 容器（最多 3 次，失败后 `autoSetupFailed` 才展示手动按钮，回前台自动重试）；`selectContainer` 自动授权并扫描；后台加载 `containerSizes`、扫描、目录树多选、批量删除、导出、确认与导出分享；“可删除项”弹窗页展示规则与可展开目录/文件树，勾选子项后底部批量删除选中项（固定沙盒目录本身不可选），主界面目录树共享同一选择状态与清理选中项入口（`CleanerViewModel` 与 `ContentView`）
  - 目录树与预览：`directoryTreeRows` 在扫描或展开/加载状态变化时缓存并重建，列表直接按行懒加载渲染；`toggleTreeDirectory` / `loadTreeEntriesIfNeeded` 按需授权并调用 `HDCleanListDirectory` 懒加载直接文件（带代际计数防止旧结果回填，文件行显示创建时间与修改时间）；`toggleTreeSelection` / `toggleSelectAllTreeCandidates` / `deleteSelectedTreeItems` 维护目录与文件多选并调用 `HDCleanDeleteItems` 批量删除；`previewFile` 按 4 MB 分块读取到 `tmp/ZTAppClean/Previews/<UUID>/<文件名>`（上限 512 MB）并通过 `FilePreviewSheet`（标题栏关闭按钮 + `QuickLookPreview`）查看，`cleanupPreviewCache` 关闭时清理
  - 清理统计：`performDelete` 与远程 `delete` 成功后通过 `DeletionStatsAggregator` 按容器路径累计 `deletionStatsByContainer` 并持久化（`totalDeletionStats` 汇总总清理空间，`deletionStats(for:)` 取各 App 已删空间与次数/文件/目录）；主界面“清理统计”展示累计清理空间与当前 App 已清理，应用选择页展示各容器“本机已删”
  - 性能隔离：日志写入独立的 `LogStore`（0.3 秒批量合并刷新，仅日志区观察变化），容器大小写入独立的 `ContainerSizeStore`（批量合并更新，仅应用选择页观察变化），避免高频发布导致主界面目录树重复刷新
  - 远程：`handleRemoteCommand(command:params:)` 支持 `ping`、`status`、`identity`、`connect`、`discover`、`scan`、`delete`、`list`、`read`、`write`、`size`；`grantForPath` 按容器重新执行 `hd_photos_grant`
- `DirectoryTreeBuilder` / `TreeSelectionPolicy` / `TreeDeleteSelection` / `FilePreviewSupport` / `AutomaticRetryPolicy`：扫描目录构建占用倒序目录树、展开后输出子目录与直接文件（含空目录/加载中/读取失败占位）；目录树选择保持祖先与后代互斥、按 `QuickDeletePolicy` 过滤固定沙盒目录与扫描范围外目标并归并删除清单；预览临时文件名清理与上限、自动重试最多 3 次及退避间隔
- `MacCleanerModel`：Bonjour `NWBrowser` 发现设备、手动/自动连接、连接错误提示、`request(command:params:timeout:)` 请求响应匹配、枚举仅保留 App 容器并异步调用 `size` 加载 `containerSizes`、连接后自动扫描与待扫描排队、切换容器清理旧状态、扫描/清理、目录树快捷删除 `quickDeleteDirectory` / `quickDeleteFile` / `deleteTreeSelection` / `deleteTreeDirectories`、`TreeSelectionRange` 连续选择计算 / `backupDirectory` / `backupDirectories` / `restoreBackup` / `reloadBackups`、目录树按需 `loadTreeEntriesIfNeeded` / `resetTreeEntryCache`、App 内预览分类 `previewKind(forPath:)` 与 `previewEntry` / `previewEntries` / `previewSelectedRemoteEntry` / `previewPrevious` / `previewNext` / `clearPreview` / `cleanupDefaultPreviewCache`（16 MB 内内存、超出/视频/Quick Look 落 `/tmp/ZTAppCleanMac/Previews`）、批量读取 `downloadRemoteFiles`、备份清单 `DirectoryBackupManifest`、远程目录浏览、读取保存到 Mac、上传本地文件到真机、扫描报告导出
- `HDCleanPolicy`：
  - `HDCleanPolicyNormalizePath`：词法标准化并映射 `/var/...` 到 `/private/var/...`
  - `HDCleanPolicyAllowedContainerRoots`：`Data/Application`、`Shared/AppGroup`、`Data/PluginKitPlugin`
  - `HDCleanPolicyMatchedRoot`：返回路径所属容器根目录
  - `HDCleanPolicyIsFixedSandboxDirectory`：固定沙盒目录保护（Documents/Library/tmp/SystemData，仅一级目录名本身）
  - `HDCleanPolicyIsProtectedFile`：数据库及相关 sidecar 文件名的元数据标记（不再阻止删除/写入）
  - `HDCleanPolicyEvaluateRelativeDirectoryPath`：相对路径安全检查（拒绝 `..`/空路径/绝对路径与固定沙盒目录本身，允许任意嵌套子目录）
- `HDCleaner`：
  - `HDCleanScanTree`：`lstat` 递归扫描（不跟随符号链接），统计总占用、目录明细；候选列表按目录名白名单（`HDCleanPolicyIsCleanupCandidateName`，大小写不敏感：caches/cache/tmp/temp/logs/log/.cache/.tmp）筛选并折叠嵌套，支持深度/数量上限与截断标记
  - `HDCleanDeleteItems`：任意子目录删除（含数据库与特殊文件），拒绝固定沙盒目录本身、容器根与符号链接路径
  - `HDCleanExportReport`：扫描结果 JSON 导出到 `Documents/Exports`
  - `HDCleanExportItem`：候选目录复制导出到 `Documents/Exports`
  - `HDCleanListDirectory` / `HDCleanReadFileChunk` / `HDCleanWriteFileChunk` / `HDCleanCreateDirectory` / `HDCleanCreateSymlink`：远程沙盒列目录（含符号链接目标及 `createdAt`/`modifiedAt` 时间戳）、分块读写（允许数据库文件、默认 32 MB/次）、创建目录与符号链接；容器根路径与符号链接防护
  - `HDCleanDiscoverContainers` / `HDCleanInstalledAppInfo`：仅枚举 `Data/Application` 的 App 容器，读取容器 metadata plist 并尝试 `LSApplicationWorkspace`（CoreServices 路径）补充本地化名称；失败时通过 `HDCleanInferIdentifierFromContainer` 从 `Saved Application State`、`Preferences`、`SplashBoard/Snapshots`、`HTTPStorages`、`Caches`、`Application Support` 打分推断 Bundle ID，过滤 Apple/统计/SDK 噪音域
  - `HDCleanInferIdentifierFromContainer`：容器目录结构推断 Bundle ID（Saved Application State 100、SplashBoard 70、Preferences 60/40/30、HTTPStorages 55、Caches 45、Application Support 35，可疑 token 降权）
  - `HDCleanMetadataIdentifierFromData` / `HDCleanPreferredDisplayName`：metadata 标识解析与显示名选择（本地化名 > 已知 Bundle ID 中文名映射表 > Bundle ID > UUID > 未知容器）；新增 `HDBundleToken` 与 `HDLocalizedDisplayName`，已知显示名、“未知容器”与兜底分支均通过 `NSLocalizedStringFromTableInBundle` 查找词条表，其中 `com.apple.tips`/`com.apple.tv` 使用独立 key `应用名.提示`/`应用名.视频` 避免与 UI key“提示”“视频”冲突
  - `HDCleanDirectoryUsage`：不跟随符号链接统计目录占用字节数/文件数/目录数/错误数
  - `HDCleanDeleteItemsWithRoots` / `HDCleanExportItemWithRoots` / `HDCleanListDirectoryWithRoots` / `HDCleanReadFileWithRoots` / `HDCleanWriteFileWithRoots` / `HDCleanDirectoryUsageWithRoots` / `HDCleanInferIdentifierFromPreferences` / `HDCleanInferIdentifierFromContainer`：测试目标使用的辅助/暴露入口
- `Hotd0gShim`：`hd_connect`、`hd_photos_grant`、`hd_fid_grant`、`hd_status`、`hd_list`、`hd_read` 等上游接口；`FPCarrierFromBookmark`/`FPCarrierFromPath`/`FPCarrier` 依次尝试自身 `Documents` 书签与 CloudDocs 书签以提供 FileProvider carrier；成功授权路径按目录前缀缓存，后续同一路径及子路径直接复用，避免重复 `resolveBookmarkData` 累积消耗 `siriactionsd` 沙盒扩展容量
- `ztappclean-install`（Go）：`Execute` 子命令分发（`doctor`、`setup`、`login`、`team`、`trust`、`install`、`refresh`、`status`、`version`、`help`）；`ensureCider`/`download`/`isValidSHA256` 固定版本 `cider v0.1.6` 下载与 SHA256 校验；`loginArgs`/`trustArgs`/`signArgs`/`refreshArgs` 封装 cider 调用且不提供密码参数；`resolveIPA` 本地 IPA 或 `--ipa-url` 下载校验；`resolveUDID` 解析 `cider device list` 输出；`installState` 保存最近一次安装与预计 7 天到期记录；`deviceFailureHint` 按平台给出设备/驱动提示；`defaultSpec` 按 GOOS 隔离平台配置与资源哈希（Windows 标注 experimental）

## 关键业务流程
1. 启动自动连接 `com.apple.siri.VoiceShortcuts.xpc`（`hd_connect`），失败自动重试最多 3 次；3 次失败后才显示手动连接/枚举按钮
2. 枚举容器：对 `Data/Application` 调用 `hd_photos_grant` 获取 scope -> `HDCleanDiscoverContainers`（仅输出 App 容器）-> 后台逐个计算占用大小；默认优先选中微信并自动扫描
3. 扫描：选择或切换目标容器后自动调用 `hd_photos_grant(目标容器)` -> `HDCleanScanTree` -> 展示概览/候选/目录树；目录树展开按需 `HDCleanListDirectory` 加载直接文件，点击文件分块读取到临时目录并 Quick Look 快速预览
4. 清理：界面勾选候选 -> 二次确认 -> `HDCleanDeleteItems()` -> 重新扫描
5. 导出：`HDCleanExportReport` 或 `HDCleanExportItem` 写入本应用 `Documents/Exports` -> 系统分享面板
6. Mac 远程管理：Mac `NWBrowser`（Bonjour）或手动主机/端口 -> `NWConnection` 连接 iOS `CommandServer` -> `ping` -> `connect` -> `discover` -> `size` -> 自动 `scan` -> `delete` / `list` / `read` / `write` -> iOS `handleRemoteCommand` 校验路径并调用 `HDCleaner`/`hd_photos_grant`
7. 目录树右击或行内垃圾桶：目录和文件（含符号链接）快速删除均走远程 `delete` 并重新扫描，仅固定一级目录禁用；备份通过远程 `list`/分块 `read` 递归下载（含目录列表与符号链接目标）到本地备份目录并原子移动；恢复按清单校验 payload 大小，通过远程 `mkdir`、分块 `write`、`symlink` 写回全部文件（含数据库）、空目录与符号链接，完成后重新扫描
8. iOS 后台保活：`ZTAppCleanApp` 启动 `BackgroundAudioKeeper`，使用 `AVAudioSession` `.playback` + `.mixWithOthers` 循环播放静音 WAV，并在 `scenePhase` 变化时重新激活
9. 免 Xcode 安装：用户从 Release/CI 获取未签名 IPA 与 CLI -> `setup` 下载校验 `cider v0.1.6` -> 用户本人在可交互终端执行 `login` 输入 Apple ID 密码与 2FA（CLI 不接收密码参数）-> `doctor` 检查账号与 USB 设备 -> `install` 调用 `cider device trust` 与 `cider sign --apple-id --install --refresh` 完成签名安装并保存 `state.json` -> 到期前 `refresh` 调用 `cider refresh run` 续签覆盖安装（保留 App 数据）

## 安全边界（长期约束）
- 删除仅限固定容器根目录内、非固定沙盒目录本身（Documents/Library/tmp/SystemData）、路径中无符号链接组件
- 数据库文件仅作为扫描/列表元数据标记提示，不再阻止删除或恢复覆盖
- 扫描/导出不跟随符号链接；导出只复制不修改源文件
- 远程 `list/read/write` 路径必须在允许容器根目录内、无符号链接组件，单文件默认 32 MB 上限；`write` 拒绝受保护数据库文件名（仍可能覆盖允许路径下的普通文件，需界面确认）
- Mac 目录备份记录普通文件、数据库、目录与符号链接目标（仅跳过无法读取目标的符号链接与特殊文件）；恢复写回全部内容并校验安全相对路径、当前容器归属与 payload 大小
- 通信为明文 TCP/NDJSON，无 TLS/认证，仅用于可信局域网；iOS 端通过后台音频保活，但系统仍可能回收进程
- 上游 `Hotd0gShim.[hm]` 不修改，保持与上游一致的漏洞利用边界（mobile 权限、Containers 根范围）

## 关键依赖
- 系统框架：SwiftUI、Combine、Foundation、Network、AVFoundation、UniformTypeIdentifiers、XCTest
- 私有/系统运行时（通过上游 shim 按需 dlopen/动态调用）：VoiceShortcuts、LinkServices、LinkMetadata、WorkflowKit、FileProvider、MobileCoreServices（可选）
- 工具链：macOS + Xcode 27.x + XcodeGen；真机需要开发者签名；免 Xcode 安装器使用 Go 1.22+ 标准库（无第三方 Go 依赖），运行时依赖预编译 `cider v0.1.6`（MIT，固定 SHA256），Windows 另需 Apple 设备驱动

## 测试
- `ZTAppCleanTests/HDCleanPolicyTests.m`、`ZTAppCleanTests/HDCleanerTests.m`：测试目标独立编译 `HDCleanPolicy.m`/`HDCleaner.m` 并定义 `ZTAPPCLEAN_TESTING=1`，在 iOS 模拟器运行 XCTest（覆盖固定目录策略、任意子目录/数据库删除、分块读写、创建目录/符号链接）
- `ZTAppCleanTests/DirectoryTreeTests.swift`：目录树构建排序与嵌套、展开懒加载直接文件、空目录/加载/错误占位、自动重试 3 次策略、预览文件命名清理
- `ZTAppCleanTests/LocalizationTests.swift`、`ZTAppCleanMacTests/LocalizationTests.swift`：中英文词条表 key 集合一致、英文值不含中文且占位符类型/顺序一致、关键文案与格式化结果校验
- `ZTAppCleanMacTests/MacClientTests.swift`：内置 Mock TCP Bridge Server，验证 Mac `MacCleanerModel` 连接、ping、connect、状态与断开、`discover`/`size`、自动扫描目录树、目录树懒加载直接文件与缓存清理、预览格式分类与 App 内预览（内存/临时文件/Quick Look 回退/方向键切换）、多选预览、批量读取/备份/删除（目录与文件混合）、单文件/符号链接快速删除、目录备份/恢复（含数据库、目录、符号链接、大文件分块与 payload 校验失败）、快速删除、按磁盘大小排序
- `tools/ztappclean-install/main_test.go`：Go 单元测试覆盖平台资源哈希与平台级别、cider 参数不含密码、设备 UDID 解析、下载与 SHA256（含 HTTP 错误）、tar.gz/zip 解压、cider 下载/强制更新、doctor/login/install/refresh/status/team/trust 流程、状态持久化与退出码；已执行 `go test ./...`、`go vet`，并交叉编译 darwin arm64/amd64 与 windows amd64（含测试二进制编译检查）；macOS 实际验证未签名 IPA 构建、`setup` 下载校验 `cider v0.1.6`、dylib 自包含运行、真实设备枚举与 `login` 非交互拒绝；完整 Apple ID 登录签名安装与 Windows 真机端到端未验收
- 最近验证：Xcode 27.1，iOS 模拟器 45 个测试（含本地化 5 个）与 macOS 管理端 25 个测试（含本地化 5 个）全部通过，双端构建成功；iOS 模拟器与 Mac 管理端中英文界面核对通过；iOS 真机（iPhone 13，iOS 27.2.1）目录树右击备份/恢复/快速删除端到端验证通过；`discover` 返回 334 个 App 容器并识别 150 个应用标识
