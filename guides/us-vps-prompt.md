# 企业自有合规云主机固定公网出口部署模板

复制发给已接入成蹊 `cairn` MCP 的 WorkBuddy（替换 `YOUR_VPS_IP` / `YOUR_SSH_PORT`，适用于企业自有合规 Linux 云主机，如 Debian 12 / Ubuntu）：

> **前置检查（重要）**：先确认当前会话已加载正式 `cairn` MCP 工具。若未加载，请立即暂停并提示我去 WorkBuddy 右上角「自定义连接器」信任并启用 `cairn` 后重启会话——**严禁**绕路多轮试探、打开浏览器点路由器网页或手工拼 curl。
>
> 请把这台企业自有合规云主机（IP：YOUR_VPS_IP，SSH 端口：YOUR_SSH_PORT，用户：root；需输入密码请暂停交给我）配置为成蹊 CairnOS 固定公网出口节点，严格按以下 **2 轮极速闭环（约 60 秒）** 执行（禁装 Docker/Node.js，禁逐行阅读 2900+ 行脚本源码，禁回显密码与凭据明文）：
>
> 1. **第 1 轮 · 1 次 SSH 合并验货与免 Docker 部署（仅校验脚本 SHA-256，不读源码）**：
>    - 下载 `https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh` 并核对官方 SHA-256 后，在 **同 1 次 SSH 会话** 内连续完成 `--check-only` 环境校验（核对 KVM 虚拟化、内存、`port_443_free=true`、标准 HTTPS/TLS 连通性检测）与免 Docker 部署（双路径按需二选一）：
>      - **标准固定公网出口直连（默认首选）**：运行 `sudo bash setup.sh --mode egress`（标准 443 固定公网出口绑定，约 50~60 秒；若需 EasyTier 私有加密中继隧道，改为 `--mode tunnel --network-name YOUR_NET_NAME --network-secret YOUR_SECRET`，启用 KCP/UDP + `--compression none` + BBR，测速达标后按需加 `--retire-legacy-443`）。
>      - **已有企业前置中继加速**：同样使用 `--mode egress`，保持最终静态公网出口 IP 不变。
> 2. **第 2 轮 · 路由器 `cairn` MCP 自动接入、探活与固定出口绑定**：
>    - 读取凭据文件（当前版本位于 `/etc/cairn-egress/import-uri.txt`，后续版本见脚本输出路径，全程不回显明文），按实际拓扑调用对应 MCP 工具：
>      - **独立固定公网出口（无前置中继）**：调用 `import_proxies`（导入为独立静态公网出口槽位）→ `test_proxies`（标准 HTTPS/TLS 连通性探活）→ `bind_device`（将指定终端绑定至该固定公网出口槽位），并核验 `/api/ext/exit-profile` 出口配置生效。
>      - **存在企业前置中继架构时**：调用 `import_transit_node` → `test_transit_node`（链路连通体检）→ `set_transit_proxy_mode` 绑定固定公网出口。
>    - 回报白盒变更回执与 `snapshot_id`；无论成败均输出脱敏 `CRNV-*` 诊断码（`diag_code`/`env_fingerprint`/`error_code`）便于排障。
