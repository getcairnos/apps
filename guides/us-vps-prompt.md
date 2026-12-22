# 海外家宽 VPS · WorkBuddy 1 句话开场模板

复制发给已接入成蹊 `cairn` MCP 的 WorkBuddy（替换 `YOUR_VPS_IP` / `YOUR_SSH_PORT`，如丽萨主机 Debian 12）：

> **前置检查（重要）**：先确认当前会话已加载正式 `cairn` MCP 工具。若未加载，请立即暂停并提示我去 WorkBuddy 右上角「自定义连接器」信任并启用 `cairn` 后重启会话——**严禁**绕路多轮试探、打开浏览器点路由器网页或手工拼 curl。
>
> 请把这台海外家宽 VPS（IP：YOUR_VPS_IP，SSH 端口：YOUR_SSH_PORT，用户：root；需输入密码请暂停交给我）配成成蹊 CairnOS 固定住宅出口，严格按以下 **2 轮极速闭环（约 60 秒）** 执行（禁装 Docker/Node.js，禁逐行阅读 2900+ 行脚本源码，禁回显密码与凭据明文）：
>
> 1. **第 1 轮 · 1 次 SSH 合并验货与免 Docker 部署（仅校验脚本 SHA-256，不读源码）**：
>    - 下载 `https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh` 并核对官方 SHA-256 后，在 **同 1 次 SSH 会话** 内连续完成 `--check-only` 验货（核对 KVM、内存、`port_443_free=true`、AI 站点无 403）与免 Docker 部署（双路径按需二选一）：
>      - **新手独享美国家宽直连（默认首选）**：运行 `sudo bash setup.sh --mode egress`（标准 443 固定住宅出口，约 50~60 秒；若需 EasyTier 加密直连隧道，改为 `--mode tunnel --network-name YOUR_NET_NAME --network-secret YOUR_SECRET`，启用 KCP/UDP + `--compression none` + BBR，测速达标后按需加 `--retire-legacy-443`）。
>      - **已有香港/前置中转加速**：同样使用 `--mode egress`（或一体化 `--mode residential-node`），保持最终落地 IP 不变。
> 2. **第 2 轮 · 路由器 `cairn` MCP 自动接入、探活与锁槽**：
>    - 读取凭据文件（当前版本位于 `/etc/cairn-egress/import-uri.txt`，后续中性版见脚本输出路径，全程不回显明文），按实际拓扑调用对应 MCP 工具：
>      - **纯新手独享家宽固定出口（无前跳中转）**：必须调用 `import_proxies`（导入为独立固定住宅出口槽位）→ `test_proxies`（4 段/连通探活）→ `bind_device`（将本机设备绑定至该固定住宅槽位），并核验 `/api/ext/exit-profile` 亮绿 **`fixed_residential: true`**。
>      - **仅当存在“香港/中转前跳”架构时**：才调用 `import_transit_node` → `test_transit_node`（4 段体检）→ `set_transit_proxy_mode` 锁固定出口。
>    - 回报白盒变更回执与 `snapshot_id`，指导我在电脑助手一键启动「原生 Chrome AI 安全舱」；无论成败均输出脱敏 `CRNV-*` 诊断码（`diag_code`/`env_fingerprint`/`error_code`）便于排障。
