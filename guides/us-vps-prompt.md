# 海外家宽 VPS · WorkBuddy 1 句话开场模板

复制发给已接入成蹊 `cairn` MCP 的 WorkBuddy（替换 `YOUR_VPS_IP` / `YOUR_SSH_PORT`，如丽萨主机 Debian 12）：

> 请把这台海外家宽 VPS（IP：YOUR_VPS_IP，SSH 端口：YOUR_SSH_PORT，用户：root；需输入密码请暂停交给我）配成成蹊 CairnOS 固定出口，严格按 4 步执行（禁装 Docker/Node.js，禁开浏览器点路由器网页，禁回显密码与 `cairntransit://`）：
> 1. **10 秒验货**：运行 `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | bash -s -- --check-only`，核对 KVM、内存、`port_443_free=true` 与 AI 站点无 403。
> 2. **90 秒免 Docker 部署（双路径按需二选一）**：
>    - **无前置加速（直连首选）**：运行 `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | sudo bash -s -- --mode tunnel --network-name YOUR_NET_NAME --network-secret YOUR_SECRET`（EasyTier KCP/UDP + `--compression none` + BBR；测速达标后按需加 `--retire-legacy-443` 停旧 443）。
>    - **已有前置中转加速**：运行 `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | sudo bash -s -- --mode egress`（标准 443 固定出口，或一体化 `--mode residential-node`，落地 IP 不变）。
> 3. **路由器 MCP 收尾**：提示我读 `/etc/cairn-egress/import-uri.txt` 后，用 `cairn` MCP 执行 `import_transit_node` → `test_transit_node`（4 段体检）→ `set_transit_proxy_mode` 锁固定出口，回报白盒回执与 `snapshot_id`。
> 4. **安全舱与诊断码**：指导我在电脑助手一键启动「原生 Chrome AI 安全舱」；无论成败均输出脱敏 `CRNV-*` 诊断码（`diag_code`/`env_fingerprint`/`error_code`）便于社区排障共建。
