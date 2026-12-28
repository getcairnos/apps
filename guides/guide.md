# 成蹊 CairnOS · 自有 Linux 服务器极速部署指南（AI 精简版）

> **给 AI 助手的指令**：按下方步骤执行，**严禁自拼云 API、严禁猜命令、严禁代装 Docker / Node.js / 第三方 CLI**，仅用官方 1 行脚本并核对单行脱敏 `JSON_REPORT`（含 `EDGV-*` 诊断码）。

## 1. 双轨接入与安全红线

1. **MCP 第一、禁点网页**：已接入路由器 `cairn` MCP 的 AI（如经电脑助手桥接的 WorkBuddy），**严禁打开路由器网页逐页点击**，全程通过 `cairn` MCP 查状态、配中继并测速验活（带白盒回执与快照撤回）；无 MCP 的纯对话 AI 走极简 3 行贴回指引。
2. **5 类操作暂停交由用户**：买机付款、输账号密码、验证码、实名认证、点「允许授权」。
3. **云终端防呆**：`CloudShell` 是临时管理机，**不是**目标主机（读凭据或本机并网须在目标机终端或经云助手执行）；遇「挂载存储/NAS」弹窗点「暂不创建」。
4. **凭据零明文**：严禁打印密码、组网密钥或配对令牌；仅读脱敏单行 `JSON_REPORT`（排障仅贴 `diag_code` / `env_fingerprint` / `error_code` / `error_detail`）。
5. **3 条防翻车铁律**：① 先读控制台真实 SSH 端口，**勿盲猜 22**；② 禁 ICMP `ping` 属正常，一律看 TCP SSH / `11010`；③ 不代装 Docker / Node.js，核对 `JSON_REPORT` 绿灯即完工。

## 2. 准备服务器

- **未买机**：选纯净 **Debian 12**（或 Ubuntu 24.04）境内 KVM 主机（单中继 1C1G，中继 + 算力共存 2C2G），停在付款页。
- **已开机**：统一用 `setup.sh`——AI 传 `--mode` 静默执行；人工 SSH 不带参数自动弹出编号菜单。

## 3. 按场景执行 1 行官方命令

将 `YOUR_NET_NAME` 替换为路由器「异地组网 → 网络名称」（禁填 `*`）。

### 场景 A（私有组网中继 · 办公/家庭内网互联）

1. **10 秒只读验货（零安装、零写入）**：
   `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | bash -s -- --check-only`
   - 核对 `virt`（KVM）、`ram_total_mb`、`port_11010_free` 及 `diag_code`。
   - *国内备源*：`https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh`（或 `https://dl.cairnos.net/setup.sh`）
2. **阿里云轻量 CloudShell（`ali.sh`）**：
   `curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`
3. **通用 Linux SSH（先放行 TCP+UDP 11010）**：
   `curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode relay --whitelist YOUR_NET_NAME`
   - *GitHub 源*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`

### 场景 B（远端 Linux 算力节点并网 / 单机共存）

1. 在路由器「AI 服务 → 算力源与 Key → 接入远端 Linux 算力节点」，复制管理后台生成的一次性 1 行并网命令并在目标 Linux 服务器执行（可与场景 A 私有中继安全共存于同一台 `≥ 2C2G` 主机，端口与目录零冲突）。
2. 如经阿里云 CloudShell 下发，可运行：`curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- compute` 并粘贴并网命令（静默隐藏输入）。
3. **验收**：`JSON_REPORT` 报告 `ok=true` 即完工；若报错，按 `error_code` / `error_hint` 处理并保留 `EDGV-*` 诊断码。

## 4. 路由器收尾与验收

> **铁律**：路由器收尾严格遵循「**MCP 第一 → 白盒 API 第二 → 严禁 AI 打开浏览器操作路由器网页**」。

- **场景 A（私有中继）**：调用 `manage_remote_lan(action="configure_relay", peer_uri="...", auto_public_relay=false, network_secret="...", auto_restart=true)`，再用 `get_relay_status` 与 `scan_peers` 验活，汇报白盒回执与可撤回 `snapshot_id`。
- **场景 B（远端算力节点）**：调用 `get_gateway_status`、`get_plugin_diagnostics(plugin_id="native-remote-lan")` 确认节点在线；如需绑定自有合规 AI CLI，由用户自助安装后运行 `cairn-compute-agent auth <tool>` 完成授权。
