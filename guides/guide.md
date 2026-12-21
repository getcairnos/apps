# 成蹊 CairnOS · 自有服务器极速部署指南（AI 精简版）

> **给任意 AI 助手的一句话指令**：按下方步骤执行，**严禁自拼云 API、严禁猜命令、严禁代装 Docker / Node.js / 第三方 CLI**，只用官方 1 行封装脚本并核对 `JSON_REPORT`。

## 1. 安全红线与 3 条防 AI 翻车铁律

1. **5 类操作暂停交由用户本人**：买机付款、输账号密码、验证码、实名认证、点「允许授权」。
2. **云网页终端防误点**：遇「挂载按量付费存储/NAS」弹窗，严禁点付费创建，点灰色「暂不创建」。
3. **凭据零明文**：严禁打印密码、密钥或 `cairntransit://` 导入串；仅读脱敏单行 `JSON_REPORT`。
4. **3 条小白防翻车铁律**：
   - **① 读真实 SSH 端口**：先看控制台自定义 SSH 端口，**勿盲猜 22**。
   - **② 禁 ping 属正常**：严禁用 ICMP `ping` 判活，一律看 TCP SSH / `443`。
   - **③ 严禁代装重型组件**：不装 Docker / Node.js / 第三方 CLI，核对 `JSON_REPORT` 三绿灯（`egress.ok` / `compute.ok` / `slot_register.ok`）即完工。

## 2. 准备服务器

- **未买机**：选纯净 **Debian 12**（或 Ubuntu 24.04）KVM 主机（单场景 1C1G，一机多用 2C2G），停在付款页。
- **已开机**：直接执行下方对应场景 1 行命令。

## 3. 按场景执行 1 行官方命令

将 `YOUR_NET_NAME` 替换为路由器「异地组网 → 网络名称」（禁填 `*`）。

### 场景 D（推荐 · 海外独立固定出口 + 算力并网一体机）

1. **1 行只读验货（10 秒，零安装、零写入）**：
   `curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | bash -s -- --check-only`
   - 核对 `virt`（KVM）、`ram_total_mb`、`port_443_free`、`ai_endpoints`（`openai`/`anthropic`/`xai` 无 403）。
   - *国内备源*：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh`
2. **1 行全自动部署**：在路由器「AI 服务 → 算力源与 Key → 接入远端 Linux 算力节点」勾选「同时部署固定出口网关」，复制 `setup.sh --mode residential-node` 命令执行。
3. **验收**：`JSON_REPORT` 三项 `ok=true` 即完工；若报 `ERR_MESH_NO_IP`，按 `error_hint` 检查路由器中继白名单或开启公共中转池。

### 场景 A / B / C（私有中继 / 独立出口网关）

- **轻量云网页终端（`ali.sh`）**：
  - 场景 A：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`
  - 场景 B：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- egress`
  - 场景 C：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- all YOUR_NET_NAME`
- **通用 Linux SSH（先放行 TCP+UDP 11010 / TCP 443）**：
  `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode all --whitelist YOUR_NET_NAME`
  - 单场景改 `--mode relay` 或 `--mode egress`；*GitHub 备用*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`

## 4. 路由器侧收尾

- **场景 D**：出口槽位与算力节点自动亮绿；如需会员 CLI，由用户自助安装官方 CLI 后运行 `cairn-compute-agent auth claude` / `gemini` / `codex` 授权。
- **场景 A**：路由器「异地组网」填 `peer_uris`，关公共中转池与热更，保存验活。
- **场景 B**：用户本人运行 `sudo cat /etc/cairn-egress/import-uri.txt` 复制导入串，粘贴到路由器「我的线路」测试连通。
