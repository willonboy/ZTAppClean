# 安全清理规则

本目录存放按 Bundle ID 划分的安全清理规则。iOS 客户端根据当前容器 Bundle ID 匹配规则；没有匹配规则、网络失败或规则校验不通过时，回退到 App 内置通用规则。

## 目录与命名

```text
rules/
├── README.md
├── schema.json                  # 单 App 规则文件 JSON Schema
├── all.json                     # 预留聚合文件，当前客户端不请求
└── <bundle-id>.json             # 单 App 规则，Bundle ID 小写
```

- 单 App 文件必须命名为 `<bundle-id>.json`，例如 `com.tencent.xin.json`。
- Bundle ID 统一使用小写。
- 文件名不得包含 `/`、空格或其他路径分隔符。
- 当前客户端不使用 `all.json`；后续如启用聚合，应由脚本从单 App 文件生成并提交，不直接手写。

## 获取地址

当前仓库：`https://github.com/willonboy/SodaClean`，分支 `master`。

客户端支持用户额外添加在线规则源。添加页面的规则地址输入栏默认填入下面的内置地址，用户可以直接删除并替换为自己找到的 HTTPS 规则 URL：

```text
https://raw.githubusercontent.com/willonboy/SodaClean/master/rules/{bundleId}.json
```

地址包含 `{bundleId}` 时按当前应用的 Bundle ID 请求；不包含时，该 URL 必须直接返回当前应用的单应用规则文件。用户自定义源仅保存在本机，删除源不会影响内置规则。

- 客户端内置请求（按当前 Bundle ID）：
  `https://raw.githubusercontent.com/willonboy/SodaClean/master/rules/<bundle-id>.json`
- 镜像（内置源失败时尝试）：
  `https://cdn.jsdelivr.net/gh/willonboy/SodaClean@master/rules/<bundle-id>.json`
- 聚合文件（可选，供人工查看或后续工具使用，当前客户端不请求）：
  `https://raw.githubusercontent.com/willonboy/SodaClean/master/rules/all.json`

客户端按当前应用 Bundle ID 逐个请求单 App 文件，不请求 `all.json`。这样会向规则服务器暴露当前请求的 Bundle ID；用户添加自定义源时，页面会提示这一隐私影响。规则请求失败或校验不通过时回退内置通用规则，不阻断扫描和清理。

## 单 App 文件格式

```json
{
  "schemaVersion": 1,
  "bundleId": "com.tencent.xin",
  "updatedAt": "2026-12-21",
  "source": "https://github.com/willonboy/SodaClean/blob/master/rules/com.tencent.xin.json",
  "rules": [
    {
      "id": "wechat.cache",
      "path": "Library/Caches",
      "match": "prefix",
      "action": "allow",
      "category": "cache",
      "confidence": 0.9,
      "verifiedAt": "2026-12-01",
      "expiresAt": "2027-06-01",
      "source": "人工核验"
    },
    {
      "id": "wechat.offline-media",
      "path": "Library/Caches/OfflineMedia",
      "match": "prefix",
      "action": "deny",
      "category": "media",
      "confidence": 0.95,
      "verifiedAt": "2026-12-01",
      "expiresAt": "2027-06-01"
    },
    {
      "id": "wechat.video-cache",
      "path": "Library/Caches/.*\\.mp4",
      "match": "regex",
      "action": "allow",
      "category": "media",
      "confidence": 0.9,
      "verifiedAt": "2026-12-01",
      "expiresAt": "2027-06-01"
    }
  ]
}
```

## 规则字段

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `schemaVersion` | 是 | 当前固定为 `1`；不匹配时整份规则忽略 |
| `bundleId` | 是 | 必须与文件名一致，小写 |
| `updatedAt` | 是 | 文件更新时间，`yyyy-MM-dd` |
| `source` | 否 | 文件来源或维护说明 |
| `rules` | 是 | 规则数组，1 到 512 条 |
| `rules[].id` | 是 | 文件内唯一，小写字母、数字、点、下划线、连字符 |
| `rules[].path` | 是 | 相对容器根的路径，禁止绝对路径、`..` 和空组件 |
| `rules[].match` | 是 | `exact`、`prefix`、`glob`、`regex` |
| `rules[].action` | 是 | `allow`、`deny`、`review` |
| `rules[].category` | 否 | `cache`、`temp`、`log`、`thumbnail`、`media`、`database`、`other` |
| `rules[].confidence` | 否 | `0` 到 `1`，默认 `0.5` |
| `rules[].verifiedAt` | 否 | 最近核验日期 |
| `rules[].expiresAt` | 否 | 过期日期；过期后 `allow` 自动降级为 `review` |
| `rules[].source` | 否 | 证据链接或核验说明 |

### 匹配语义

规则匹配的是**文件和目录的相对路径**，不是目录名。

- `exact`：路径完全相等。
- `prefix`：路径等于规则路径，或以 `规则路径/` 开头。
- `glob`：段级通配，`*` 匹配段内任意字符，`**` 匹配任意数量路径段；例如 `Library/Caches/*.mp4`、`Library/Caches/**`。
- `regex`：受限正则，按完整相对路径匹配；`.` 不匹配 `/`。
- 匹配键为 Bundle ID，区分大小写；客户端会统一转小写。
- AppGroup 容器先尝试容器标识本身，再尝试去掉 `group.` 前缀后的宿主 Bundle ID。
- `deny` 优先于 `allow`；同一路径下更具体的规则优先。
- 父目录命中 `allow`、但子目录命中 `deny` 时，父目录不得默认勾选，应降级为 `review`。
- 目录内含数据库文件时，远程 `allow` 默认降级为 `review`。
- 过期、低置信度、未知 Bundle ID 来源的规则不进入默认勾选。

### 受限正则

`match: "regex"` 使用线性时间引擎，不支持回溯。支持：

- 字面量、`/`
- `.`：任意单字符，不匹配 `/`
- `*`、`+`、`?`
- `[abc]`、`[a-z]`、`[^0-9]`
- `(...)`、`|`
- `^`、`$`（整条路径始终按完整匹配处理）
- 转义元字符

不支持：反向引用、前后查找、命名组、possessive 量词、`{n,m}`、`\d`/`\w`/`\s` 等简写。`allow` 正则还会用危险路径语料校验，命中 `Documents`、`Library`、数据库文件等路径时整条规则拒绝。

## 安全约束

以下约束由客户端运行时强制执行，规则文件不能覆盖：

- 固定沙盒目录 `Documents`、`Library`、`tmp`、`SystemData` 本身不可删除。
- 容器根目录本身不可删除。
- 路径不得为绝对路径，不得包含 `..`、空组件或符号链接组件。
- `allow` 规则不得指向数据库文件或数据库扩展名。
- `allow` 规则不得指向固定沙盒目录本身。
- `com.apple.*` 系统应用不使用远程 `allow` 规则，仅使用内置通用规则和高风险确认。
- 规则文件只是建议来源，删除仍受 `HDCleanPolicy` 硬策略和用户二次确认约束。

## 聚合文件格式（预留）

`all.json` 当前只是预留格式，客户端不会请求。后续如启用聚合读取，再使用下面的结构：

```json
{
  "schemaVersion": 1,
  "updatedAt": "2026-12-21",
  "apps": {
    "com.tencent.xin": {
      "updatedAt": "2026-12-21",
      "rules": []
    }
  }
}
```

## 校验与发布

- 提交前用 `schema.json` 校验单 App 文件。
- CI 需要校验：文件名与 `bundleId` 一致、规则 ID 唯一、路径安全、无重复规则、无危险 `allow`。
- 如后续生成 `all.json`，必须排序并输出去重后的结果。
- `master` 上的规则会直接影响客户端；建议对 `rules/` 目录启用分支保护和强制 review。
- 如果后续需要防篡改，可对 `all.json` 增加 Ed25519 签名，并在 App 内固定公钥；当前版本以运行时校验和硬策略兜底。

## 隐私与可用性

- 当前客户端按 Bundle ID 逐个请求单 App 文件，会把当前请求的 Bundle ID 暴露给 GitHub/CDN；添加自定义源时页面会提示这一隐私影响。后续如改为聚合文件，可减少逐 App 暴露。
- GitHub raw 在部分网络环境可能不可用；客户端设置短超时并回退缓存或内置通用规则。
- 客户端不得把设备标识、容器路径或扫描结果上传到规则服务；请求只包含固定的规则文件 URL。

## 从删除记录生成规则草稿

iOS 应用明细页的“导出删除记录”会导出按相对路径去重后的可规则化删除项，文件本身即一份有效规则文件：

- 目录使用 `prefix`，文件与符号链接使用 `exact`。
- `action` 默认为 `review`，避免把历史删除路径直接提升为自动清理白名单。
- 导出内容不包含删除次数、时间戳、释放空间等统计字段，只保留规则所需路径与匹配方式。
- 核验后可手工将确认安全的缓存/日志路径改为 `allow`，将需要保留的路径改为 `deny`，再按 `<bundle-id>.json` 命名提交。

## 贡献规则

1. 只提交经过实际容器核验的路径，并写明核验日期和证据。
2. 不确定的目录使用 `review`，不要使用 `allow`。
3. 数据库、聊天媒体、账号、支付、离线文件相关路径使用 `deny` 或 `review`。
4. 不要提交针对 `Documents`、`Library`、`tmp`、`SystemData` 本身的 `allow`。
5. 不要提交正则、脚本或任何可执行内容。
