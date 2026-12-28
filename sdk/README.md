# CairnOS Plugin SDK v1 — 成蹊插件协议 v1 开发者快速入门

**中文 / English Bilingual Guide** · Protocol: `host_api: 1` · Minimum Firmware: `CairnOS 0.9.0+`

> **CairnOS（成蹊 OS）** 采用「微内核底座 + 独立沙箱插件」架构：核心网络与安全底座保持极简稳定，所有扩展能力通过标准协议 v1 插件独立安装、隔离运行、一键升级与卸载即净（零残留）。
>
> **CairnOS** follows a clean microkernel + sandboxed plugin architecture: the core network plane stays minimal and stable while all extensions run as isolated `host_api: 1` plugins with deterministic packaging, Ed25519 signature verification, and zero-residue uninstallation.

---

## 目录 / Contents

- [sdk/manifest.schema.json](./manifest.schema.json) — `manifest.json` 严格 JSON Schema（Draft 2020-12）
- [sdk/llms.txt](./llms.txt) — 面向 AI 编程助手的一页纸机器可读规范（喂给任意 AI 即可一次生成合规纯白插件）
- [sdk/starter-template/](./starter-template/) — 零依赖最小可编译纯白 Go 插件脚手架（含 `/health` 与双主题 `/ui`）
- [docs/REGISTRY_SCHEMA.md](../docs/REGISTRY_SCHEMA.md) — 应用市场索引 `registry.json` 规范

---

## 1. 架构与运行时契约 / Architecture & Runtime Contract

- **运行环境 / Supported Runtimes**：仅支持 **POSIX Shell**（`#!/bin/sh`，BusyBox ash，`arch: "any"`）或 **静态链接 Go/C 二进制**（`CGO_ENABLED=0 GOOS=linux GOARCH=arm64`，`arch: "arm64"`）。设备端不预置 Python / Node.js 运行时。
- **事件优先 / Event-First**：优先通过 `manifest.json` 的 `on` 与 `schedule`（`schedule.tick`）响应系统事件，避免在后台 `while true; sleep` 轮询；仅当确实需要常驻服务（例如提供本地控制面板或持久监听）时声明 `run.entry`。
- **前台托管 / Foreground Supervision**：常驻入口必须保持前台运行，**严禁**自行 daemonize、写 PID 文件或自建日志轮转；宿主通过专属 uid + cgroup 托管启停（`SIGTERM` → 3 秒后 `SIGKILL`），并自动采集 stdout/stderr。
- **仅回环监听 / Loopback-Only**：插件 HTTP 服务（如 `/health`、`/ui`）**必须仅绑定 `127.0.0.1:<port>`**，由宿主统一鉴权并同源反代至 `/api/plugins/<id>/ui/`；内核默认丢弃插件对外网/LAN 的入站响应。
- **护盘目录边界 / Storage Boundaries**：
  - `$PLUGIN_DATA_DIR`（Flash 持久目录，`0700`）：仅存放配置与需重启保留的低频数据，禁止定时高频覆写。
  - `$PLUGIN_RUNTIME_DIR`（RAM tmpfs 目录，`0700`）：存放高频状态、计数器与 `$PLUGIN_STATUS_FILE`（`status.json`）。
  - 严禁写入 `/etc/config/*` 或系统路径。

---

## 2. 插件包目录约定 / Package Layout

压缩包根目录直接包含 `manifest.json` 与 `schema.json`（单层顶层目录会在安装时自动剥离）：

```text
my-plugin/
├── manifest.json          # 必填：host_api: 1、元数据、权限白名单、内存上限、on/run
├── schema.json            # 必填：声明式 UI（status_cards / form / table / actions / show_logs）
├── bin/
│   ├── my-plugin          # 常驻静态二进制入口（arch: "arm64"）或 bin/run.sh（arch: "any"）
│   └── on_event.sh        # 可选：事件处理脚本（POSIX sh，LF 换行）
└── README.md              # 推荐：功能与配置说明
```

### 2.1 `manifest.json` 必填规范

完整机器校验规则见 [`manifest.schema.json`](./manifest.schema.json)：

- `host_api`: 固定整数 `1`。
- `id`: 小写字母、数字与连字符（3–32 位，`official-` 前缀保留给官方插件）。
- `name`: 字符串或 `{ "zh-CN": "...", "zh-HK": "...", "en": "..." }`（`zh-CN` 必填）。
- `version`: 语义化版本 `MAJOR.MINOR.PATCH`。
- `min_core_version`（可选，兼容别名 `min_host_version`）：路由器宿主运行时在安装/启动阶段强制校验的最低固件版本（SemVer，例如 `"0.9.3"`）。
  - **字段归属注意**：`min_cairnos_version`、`category`、`license` 属于应用市场索引 [`registry.json`](../docs/REGISTRY_SCHEMA.md) 条目元数据，**严禁写入插件包内的 `manifest.json`**（路由器宿主解析器会严格拒绝未知顶层字段）。
- `required_capabilities` / `recommended_capabilities`（可选，最多 16 项）：声明插件运行强依赖或推荐探测的宿主/硬件/内核能力标识（格式 `^[a-z0-9][a-z0-9._:-]{0,63}$`）：
  - 典型硬件/内核能力：`hw.pwm_fan`（PWM 风扇）、`hw.leds`（机身指示灯）、`hw.button`（物理拨杆/按键）、`net_tun`（内核 TUN 设备，如异地组网插件声明 `"recommended_capabilities": ["net_tun"]`）。
  - 注意：`net_tun` 等属于硬件/内核能力声明，填在 `recommended_capabilities` / `required_capabilities`，**不属于** `permissions` 白名单。
- `arch`: 仅接受 `"any"`（纯 POSIX Shell）或 `"arm64"`（静态链接 Linux ARM64 二进制，且 `resources.memory_mb >= 24`）。
- `run.diagnostic_path`（可选）：回环诊断包 HTTP 路径（如 `"/api/diagnostic-bundle"`），仅监听 `127.0.0.1:<run.health.port>`，须为 2–64 字符、以 `/` 开头、不含尾 `/`、`//`、`..` 或 `.` 路径段。
- `notify_sink`（可选布尔值）：设为 `true` 时表示插件作为宿主统一告警接收端，必须在 `permissions` 中同时申请 `notify.sink`。
- `permissions`: 仅限 v1 白名单 **12 项**权限（最多声明 12 项），每项必须附带向用户透明展示的 `reason`：
  - `sys.metrics.read` — 读取系统指标 / 接收 `storage.low`
  - `net.lan.read` — 读取局域网设备档案与流量 / 接收 `device.online`、`device.offline`
  - `net.wan.read` — 读取 WAN 状态 / 接收 `wan.up`、`wan.down`、`wan.ip_changed`
  - `net.upstream.direct` — 安全管理 WAN 物理口无网关直连别名
  - `storage.plugin.rw` — 读写插件专属数据目录 `$PLUGIN_DATA_DIR`
  - `notify.send` — 通过宿主受控通知出口发送通知（仅公网 `https://`，内置 SSRF 拦截）
  - `notify.sink` — 作为统一通知接收端订阅 `notify.sink` 系统告警并转发至外部渠道
  - `license.read` — 只读查询当前设备授权等级与状态 / 接收 `license.changed`
  - `policy.read` — 只读查询当前分流策略摘要
  - `ai.chat` — 调用宿主受控 AI 语义接口
  - `hw.control` — 通过宿主受控白名单接口读写风扇 PWM、机身指示灯并接收 `hw.button` 物理拨杆事件
  - `net.switch` — 通过宿主受控接口执行无线开关、分流模式切换等受限网络动作
- `ui`: 固定为 `"schema.json"`。

### 2.2 `schema.json` 声明式 UI 与自动 AI 工具派生

- 支持 `status_cards`（状态卡片）、`form`（配置表单，`password` 类型只写不回显）、`table`（桌面端单行紧凑表，所有列 `width` 百分比之和**必须严格等于 `100%`**）、`actions`（操作按钮）与 `show_logs`。
- **严禁手写 `ai_tools`**：宿主依据 `schema.json` 自动派生白盒受控 AI 工具（只读 R0、写配置/动作最高 R1，写前自动打快照并支持一键撤回）。

### 2.3 `/health` 探针与嵌入式 `/ui` 双主题规范

- 当 `run.health` 声明为 `{"type": "http", "path": "/health", "port": <port>}` 时，插件必须在 `127.0.0.1:<port>/health` 返回 HTTP `200` 与 JSON 健康状态（例如 `{"status":"ok"}`）。
- 若常驻插件提供自定义嵌入式控制台（`/ui`）：
  1. 必须引入宿主令牌表 `<link rel="stylesheet" href="/assets/app_tokens.css">`，通过 `var(--ui-*)` / `var(--sk-text-*)` 消费颜色与字号，**不得硬编码裸色值、内联 `style` 或 `<style>` 标签**。
  2. 必须同时适配浅色（经典浅灰）与深色（极客黑曜）双主题，并监听 `cairn:theme` `postMessage` 与 `prefers-color-scheme` 实时切换，设置 `color-scheme` 确保原生 `<select>` 下拉框在深色模式下不泛白。

---

## 3. 确定性打包与 SHA-256 / Deterministic Packaging

为确保构建可复现与校验一致，推荐使用确定性 `tar.gz` 打包（固定排序、UTC 零时间戳、统一权限、无压缩包内隐藏垃圾文件）：

```sh
# 1. Cross-compile static arm64 binary (Go)
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o dist/bin/hello-cairn-plugin .

# 2. Copy manifest.json, schema.json, README.md into dist/
cp manifest.json schema.json README.md dist/

# 3. Create deterministic tar.gz (GNU tar)
tar --sort=name --mtime='UTC 1970-01-01' --owner=0 --group=0 --numeric-owner \
    -C dist -czf hello-cairn-plugin-1.0.0-arm64.tar.gz .

# 4. Compute 64-char lowercase hex SHA-256
sha256sum hello-cairn-plugin-1.0.0-arm64.tar.gz
```

---

## 4. Ed25519 验签机制与信任等级 / Ed25519 Verification & Trust Tiers

CairnOS 使用基于 Ed25519 的签名集格式（`cairn-sigset:v1`）保护官方应用市场分发链路：

```text
cairn-sigset:v1
<64-char lowercase hex SHA-256 of Ed25519 public key> <128-char lowercase hex Ed25519 signature>
```

- **官方索引签名（`registry.json.sig`）**：生产固件内置官方插件公钥，拉取 `registry.json` 时强制校验同目录 `registry.json.sig` 原始字节；验证通过后，下载的安装包必须与索引内 64 位 `sha256` 逐字节一致。
- **包内可选签名（`manifest.sig`）**：仅签署 `manifest.json` 原始字节；若存在则强制验签，验签失败或密钥已吊销一律拒绝安装。
- **三大信任等级 / Trust Tiers**：
  | 等级 / Tier | 触发条件 / Source | 说明 / Behavior |
  | :--- | :--- | :--- |
  | `verified_official` | 来自经验签官方目录且 SHA-256 逐字节一致 | 标记为官方认证 |
  | `unsigned_dev` | 开发构建（未内置公钥）或第三方 HTTPS 源安装 | 明示未做官方签名校验（仍强制校验 64 位 SHA-256） |
  | `unsigned_local` | 管理员离线上传安装包 | 明示外部离线导入，v1 校验器规则仍全量拦截 |
- **下载出口安全**：所有远程目录、镜像与安装包仅允许公网 `https://`（禁止带凭据 URL，DNS/连接/重定向全程拦截内网与回环 SSRF）。

---

## 5. 快速上手与提交收录 / Quick Start & Submission

1. **体验脚手架 / Try the Starter Template**：
   ```sh
   cd sdk/starter-template
   go vet ./...
   go build ./...
   CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o bin/hello-cairn-plugin .
   ```
2. **用 AI 一键生成插件 / Generate with AI**：将 [`sdk/llms.txt`](./llms.txt) 直接粘贴给任意大模型，并描述你的路由器扩展需求，即可生成可直接导入成蹊后台的纯白 v1 插件包。
3. **提交收录至官方应用市场 / Submit to `getcairnos/apps`**：
   - 确保插件 **100% 纯白中立合规**（无敏感内容、无第三方闭源侵权素材、零残留卸载）。
   - 前往 [GitHub Issues](https://github.com/getcairnos/apps/issues/new/choose) 选择插件收录模板，附上仓库链接、Release 下载地址、SHA-256 摘要、`manifest.json` 与权限说明。
   - 审核通过后由官方维护者合入 `registry.json` 并签发 `registry.json.sig`。
