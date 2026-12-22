# 成蹊 CairnOS · 自有服务器极速部署指南（AI 精简版）

> **给 AI 助手的指令**：按下方步骤执行，**严禁自拼云 API、严禁猜命令、严禁代装 Docker / Node.js / 第三方 CLI**，仅用官方 1 行脚本并核对单行脱敏 `JSON_REPORT`（含 `CRNV-*` 诊断码）。

## 1. 双轨接入与安全红线

1. **MCP 第一、禁点网页**：已接入路由器 `cairn` MCP 的 AI（如经电脑助手桥接的 WorkBuddy），**严禁打开路由器网页逐页点击**，全程通过 `cairn` MCP 查状态、配中继、导出口节点并测速验活（带白盒回执与快照撤回）；无 MCP 的纯对话 AI 走极简 3 行贴回指引。
2. **5 类操作暂停交由用户**：买机付款、输账号密码、验证码、实名认证、点「允许授权」。
3. **云终端防呆**：`CloudShell` 是临时管理机，**不是**目标主机（读凭据或本机并网须在目标机终端或经云助手执行）；遇「挂载存储/NAS」弹窗点「暂不创建」。
4. **凭据零明文**：严禁打印密码、密钥或 `cairntransit://` 串；仅读脱敏单行 `JSON_REPORT`（排障仅贴 `diag_code` / `env_fingerprint` / `error_code` / `error_detail`）。
5. **3 条防翻车铁律**：① 先读控制台真实 SSH 端口，**勿盲猜 22**；② 禁 ICMP `ping` 属正常，一律看 TCP SSH / `443`；③ 不代装 Docker / Node.js，核对 `JSON_REPORT` 绿灯即完工。

## 2. 准备服务器

- **未买机**：选纯净 **Debian 12**（或 Ubuntu 24.04）KVM 主机（单场景 1C1G，一机多用 2C2G），停在付款页。
- **已开机**：统一用 `setup.sh`——AI 传 `--mode` 静默执行；人工 SSH 不带参数自动弹出编号菜单。

## 3. 按场景执行 1 行官方命令

将 `YOUR_NET_NAME` 替换为路由器「异地组网 → 网络名称」（禁填 `*`）。

### 场景 D（推荐 · 海外固定出口 + 算力并网一体机）

1. **10 秒只读验货（零安装、零写入）**：
   `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | bash -s -- --check-only`
   - 核对 `virt`（KVM）、`ram_total_mb`、`port_443_free`、`ai_endpoints`（`openai`/`anthropic`/`xai` 无 403）及 `diag_code`。
   - *国内备源*：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh`
2. **1 行全自动部署**：在路由器「AI 服务 → 算力源与 Key → 接入远端 Linux 算力节点」勾选「同时部署固定出口网关」，复制 `setup.sh --mode residential-node` 命令执行。
3. **验收**：`JSON_REPORT` 三项 `ok=true` 即完工；若报错，按 `error_code` / `error_hint` 处理并保留 `CRNV-*` 诊断码。

### 场景 A / B / C / 隧道直连（私有中继 / 出口双路径）

- **出口双路径（按需二选一）**：
  - **无前置加速（直连）**：`--mode tunnel --network-name YOUR_NET_NAME --network-secret YOUR_SECRET`（EasyTier KCP/UDP + `--compression none` + BBR，`11010` TCP+UDP；达标后可加 `--retire-legacy-443` 停旧 443）。
  - **已有前置中转**：保留 `--mode egress`（标准 443 固定出口，直挂现有前置中转、落地 IP 不变）。
- **轻量云网页终端（`ali.sh`）**：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`（单出口改 `egress`，共存改 `all YOUR_NET_NAME`）。
- **通用 Linux SSH（先放行 TCP+UDP 11010 / TCP 443）**：
  `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode all --whitelist YOUR_NET_NAME`
  - 单场景改 `--mode relay` / `egress` / `tunnel`；*GitHub 源*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`

## 4. 路由器收尾与最后 1 公里

> **铁律**：路由器收尾严格遵循「**MCP 第一 → 白盒 API 第二 → 严禁 AI 打开浏览器操作路由器网页**」。

- **场景 D**：出口槽位与算力节点自动亮绿；会员 CLI 由用户自助安装后运行 `cairn-compute-agent auth claude` / `gemini` / `codex` 授权。
- **场景 A**：调用 `manage_remote_lan(action="configure_relay", peer_uri="...", auto_public_relay=false, network_secret="...", auto_restart=true)`，再用 `get_relay_status` 与 `scan_peers` 验活。
- **场景 B**：用户运行 `sudo cat /etc/cairn-egress/import-uri.txt` 读取导入串后，调用 `import_transit_node(uri="cairntransit://v1/...", auto_test=true, auto_enable=false)` → `test_transit_node`（4 段体检）→ `set_transit_proxy_mode(enabled=true, active_node_id="...", pool_mode="failover")`，汇报白盒回执与可撤回 `snapshot_id`。
- **最后 1 公里（2 选 1）**：
  - **主力单号**：在成蹊电脑助手一键启动对应出口的 **原生 Chrome「AI 安全舱」**（联动原生时区 + 浏览器护盾）。
  - **多账号隔离**：复制该槽位局域网 `20001–29999` 1:1 隔离端口，填入指纹浏览器（如 AdsPower）。
