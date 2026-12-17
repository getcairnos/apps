# CairnOS Apps 索引规范（Registry Schema v1.0）

本文档定义成蹊系统（CairnOS）应用市场索引文件 [`registry.json`](../registry.json) 的数据结构、字段约束、完整纯白示例以及客户端校验与镜像回退规范。

---

## 1. 顶层对象字段说明

| 字段名 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `schema_version` | `string` | 是 | 索引协议版本号，当前固定为 `"1.0"` |
| `registry_id` | `string` | 是 | 仓库索引唯一标识（小写字母、数字与连字符，官方索引为 `"cairnos-official"`） |
| `name` | `string` | 是 | 索引展示名称（例如 `"CairnOS Official Apps"`） |
| `homepage` | `string` | 是 | 索引对应的主页或仓库地址（HTTPS URL） |
| `updated_at` | `string` | 是 | 索引最近更新时间，采用 ISO 8601 UTC 格式（例如 `"2026-12-16T00:00:00Z"`） |
| `mirrors` | `string[]` | 是 | 可选镜像根地址列表（可为空数组 `[]`），用于下载加速与容灾回退 |
| `plugins` | `PluginEntry[]` | 是 | 插件条目数组（初始可为空数组 `[]`） |

---

## 2. 插件条目字段说明（`PluginEntry`）

`plugins` 数组中的每个元素代表一个可独立安装、升级与彻底卸载的插件包：

| 字段名 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `id` | `string` | 是 | 插件全局唯一标识，仅允许小写字母、数字和连字符（例如 `"cairn-lan-diag"`） |
| `name` | `string` | 是 | 插件在 WebUI 应用市场中的显示名称 |
| `version` | `string` | 是 | 遵循语义化版本（SemVer）的插件版本号（例如 `"1.0.0"`） |
| `category` | `string` | 是 | 插件分类标识，推荐值：`diagnostics`（网络诊断）、`system`（系统工具）、`theme`（界面主题）、`storage`（局域网存储）、`automation`（自动化协作） |
| `arch` | `string` | 是 | 目标运行架构：`arm64`、`amd64` 或与架构无关的 `noarch` |
| `min_cairnos_version` | `string` | 是 | 运行该插件所需的最低成蹊系统版本（SemVer，例如 `"1.0.0"`） |
| `download_url` | `string` | 是 | 插件安装包的 HTTPS 主下载地址（建议指向 GitHub Releases 资产） |
| `sha256` | `string` | 是 | 插件安装包的 64 位小写十六进制 SHA-256 校验值 |
| `size_bytes` | `integer` | 是 | 插件安装包精确字节大小（用于下载前磁盘空间检查与进度计算） |
| `license` | `string` | 是 | SPDX 开源许可证标识（例如 `"MIT"`、`"Apache-2.0"`、`"BSD-3-Clause"`） |
| `description` | `string` | 是 | 简明中文/双语功能说明，建议不超过 120 字 |
| `homepage` | `string` | 是 | 插件说明页或源码仓库地址（HTTPS URL） |

---

## 3. 纯白插件条目示例

以下为一个通用局域网诊断插件的完整示例（仅用于演示 Schema 格式）：

```json
{
  "schema_version": "1.0",
  "registry_id": "cairnos-official",
  "name": "CairnOS Official Apps",
  "homepage": "https://github.com/getcairnos/apps",
  "updated_at": "2026-12-16T00:00:00Z",
  "mirrors": [
    "https://mirror.example.com/getcairnos/apps"
  ],
  "plugins": [
    {
      "id": "cairn-lan-diag",
      "name": "局域网连通性诊断工具",
      "version": "1.0.0",
      "category": "diagnostics",
      "arch": "noarch",
      "min_cairnos_version": "1.0.0",
      "download_url": "https://github.com/getcairnos/apps/releases/download/cairn-lan-diag-v1.0.0/cairn-lan-diag-1.0.0-noarch.tar.gz",
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "size_bytes": 48128,
      "license": "MIT",
      "description": "提供局域网延迟探测、MTU 检测与端口连通性自检，辅助快速排查内网布线与设备异常。",
      "homepage": "https://github.com/getcairnos/apps"
    }
  ]
}
```

---

## 4. SHA-256 校验与镜像回退规范

### 完整性校验（强约束）

- 成蹊 AI 路由器在安装或升级任何插件前，**必须**对下载到本地临时目录的压缩包计算 SHA-256 摘要，并与 `registry.json` 中的 `sha256` 字段进行逐字节比对。
- 若校验失败或文件大小与 `size_bytes` 不一致，系统必须立即中止安装、删除临时文件并向用户提示校验失败，严禁跳过校验执行解压或安装。
- 仅接受 `https://` 协议的下载地址，拒绝明文 `http://` 远程源。

### 镜像加速与容灾回退

- 当 `mirrors` 非空时，客户端可按配置策略优先从镜像源拉取 `registry.json` 与插件包。
- 若某个镜像源请求超时、返回非 `200` 状态码，或下载后的安装包未通过 SHA-256 校验，客户端应自动尝试下一个镜像源，最终无缝回退至 `download_url` 指向的官方主源。
- 无论经由哪个镜像源下载，最终均以官方索引中的 `sha256` 作为唯一完整性裁决依据。
