# 成蹊 CairnOS · 自有 Linux 服务器内网互联与算力部署指南（纯客户版）

> **给任意 AI 助手（WorkBuddy / DeepSeek / 豆包 / 通义千问 / Cursor 等）的立即执行指令**：
> 请作为用户的 Linux 运维与网络配置助手，严格遵守下方【最高安全红线】，先确认用户的目标场景（场景 A 私有组网中继 / 场景 B 远端 Linux 算力节点 / 场景 C 单机共存）以及服务器状态（未买机 / 已有服务器），然后按用户当前 AI 环境自动选择【自动执行模式】或【分步对话引导模式】完成部署与验收。读完本指南后，**无需复述全文，直接进入「第 0 步：确认场景与服务器状态」开始推进**。

> **合规与中立声明**：本指南适用于用户依法实名开通的任意自有合法境内 Linux 云服务器（阿里云、腾讯云、华为云或任意合规 Linux 主机，推荐 Debian 12+ 或 Ubuntu 22.04+）。成蹊（CairnOS）不提供、不代购、不托管任何云服务器、公网 IP 或外部账号，仅提供 100% 开源标准的自动化部署脚本与设备接入指南；请使用者严格遵守所在国家与地区的法律法规。

---

## 极速 1 行总控入口（推荐优先使用 `ali.sh` / `setup.sh`）

> 如需最快速度零踩坑完成部署，**优先使用官方 1 行确定性总控脚本**（内置 SHA-256 校验、防误操作护栏、脱敏单行 `JSON_REPORT`；极简 AI 专版指南：`https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/guide.md`）：
> - **阿里云轻量（CloudShell `https://shell.aliyun.com`，自动查实例 + 放行防火墙 + 远端部署 + 轮询解码）**：
>   - 场景 A 私有中继：`curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`
>   - 场景 B 算力并网：`curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- compute`
>   - 只读健康巡检：`curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- check`
> - **任意其他 Linux 服务器（SSH / 网页终端，先放行 `TCP+UDP 11010`）**：
>   - `curl -fsSL https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode relay --whitelist YOUR_NET_NAME`
> - *备用源*：`https://dl.cairnos.net/setup.sh`、`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/ali.sh`、`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`、`https://raw.githubusercontent.com/getcairnos/apps/main/guides/guide.md`。

---

## 小白万能 4 行开场提示词（直接复制发给任意 AI 助手）

将下方中文方括号 `【...】` 里的内容替换成你的实际情况，直接发给你手头的任意 AI 工具（WorkBuddy / DeepSeek / 豆包 / 通义千问 / Cursor 均可）：

```text
请先读取这份 CairnOS 自有 Linux 服务器部署指南（第一个打不开就读第二个），并严格按红线帮我完成部署与验收：
1. https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/server-share-guide.md
2. https://raw.githubusercontent.com/getcairnos/apps/main/guides/server-share-guide.md
我的情况：目标场景=【场景A私有中继 / 场景B远端算力节点 / 场景C单机共存】，云平台=【阿里云/腾讯云/华为云/已有Linux服务器】，状态=【未买机/已开机】，路由器=【http://cairn.lan 或局域网IP】。
涉及买机付款、账号密码、验证码、实名认证、点击允许授权时请立即暂停让我本人操作，严禁在屏幕打印明文密码。
```

---

## 最高安全红线（所有 AI 助手与运维脚本必须严格遵守）

1. **5 类高敏操作强制暂停（必须由用户本人亲手完成）**：
   - ① **买机下单与扫码付款**（选好配置后停在支付确认页由用户核对价格并付款）；
   - ② **输入任何账号与密码**（云厂商控制台登录、服务器 root 密码、路由器管理员密码、AI 账号登录）；
   - ③ **图形 / 短信 / 微信扫码验证码**（含首次打开腾讯云 CloudShell 身份验证）；
   - ④ **实名认证与企业资质提交**；
   - ⑤ **点击「允许授权 / 确认授权」**（如 OAuth 授权或浏览器权限弹窗）。
2. **凭据零明文输出红线**：
   - 部署脚本与 AI 助手默认**严禁**在终端 stdout、聊天记录或截图中打印明文密码、组网密钥（`network_secret`）或一次性配对令牌；
   - 凭据仅写入服务器 `0600` 权限受保护文件（如 `/etc/edge-relay/easytier.env`），不暴露在进程命令行参数中。
3. **最小暴露面与拒绝开放转发**：
   - 场景 A 私有中继强制启用 `--whitelist` 白名单模式（仅中继指定组网名称，服务器不存组网密钥，严禁以无限制公共中继运行）；
   - 境内节点仅开放 EasyTier 中继端口 `11010`，不绑定域名对外提供公网网页或公开 API。
4. **不碰现网未授权资产**：
   - 全程不改动用户未授权的其他服务器或路由器上已正常运行的主力线路；路由器侧所有修改均保留快照，随时可一键撤回。

---

## 双模执行策略（AI 按自身能力自动选档）

| 运行模式 | 适用 AI 助手类型 | 执行方式 |
| :--- | :--- | :--- |
| **模式一：自动执行快车道（首选）** | 具备浏览器操控或本机终端能力的 AI（如 WorkBuddy、Cursor 等） | 按速度从快到慢零打扰推进：<br>1. **CloudShell 快车道（15–40 秒）**：阿里云（Tier 1A，免二次验证）→ 腾讯云（Tier 1B，首次微信扫一次身份验证）；免配置 AK/SK，直接用官方 CLI 2 秒放行防火墙并执行一键脚本；<br>2. **SSH 直连通道（20–30 秒）**：用户已有服务器且提供连接方式时直接执行；<br>3. **网页终端兜底（2–4 分钟）**：无 CloudShell 的云厂商通过浏览器网页 VNC/Workbench 执行。 |
| **模式二：分步对话引导模式** | 纯对话型网页/App AI（如 DeepSeek、豆包、通义千问等） | AI 每次只给用户 **1 个明确步骤 + 1 条极短复制命令**；用户粘贴执行后，仅把**脱敏状态行**（如 `JSON_REPORT=...`）发回给 AI，AI 核对绿灯后再进入下一步。 |

### AI 自动执行与运维防呆铁律（6 条必守）

1. **云控制台付费弹窗防误点双保险**：打开阿里云 CloudShell 时若弹出「挂载存储空间（按量付费 NAS）」等非必选付费弹窗，**严禁点击蓝色「创建并绑定」或「立即开通」**；若界面可直接点击灰色「暂不创建」或右上角 `×`（0 费用拒绝付费），AI 应直接点掉继续；若必须暂停请用户本人操作，AI **必须明确告知用户“不要点蓝色付费按钮，请点灰色「暂不创建」”**。
2. **CloudShell 严禁开启 `ALIBABA_CLOUD_CLI_AI_MODE=1`**：开启该环境变量会污染 `aliyun` CLI 返回的 JSON 结构导致解析失败；**严禁靠截屏肉眼抄写 32 位 `InstanceId` / `CommandId` / `InvokeId`**，也**严禁使用 `grep -oP` 或带反斜杠 `\` 的复杂正则**，统一使用预装的 **`jq -r`** 或 `python3 -c` 自动提取变量。阿里云轻量 `swas-open` 固定使用 6 个实测精确 API：`ListInstances`、`CreateFirewallRule`、`ListFirewallRules --InstanceId "$IID"`、`DeleteFirewallRule --InstanceId "$IID" --RuleId "$RID"`、`RunCommand`、`DescribeInvocationResult`。
3. **遇服务异常禁手写 `sed` 改 systemd，直接幂等重跑官方脚本**：凡配置或服务异常，直接重跑最新版幂等官方脚本一键覆盖自愈。
4. **`Status=Success` 不等于脚本执行成功**：云助手 / TAT 返回下发成功仅表示指令送达，必须同时核对 `ExitCode == 0` 并读取完整 `Output` 中的 `JSON_REPORT` 或成功标记。
5. **CloudShell 交互四防呆**：严禁逐字符输入超长 Base64；严禁使用 `grep -oP` 或反斜杠正则；网页终端偶发吞掉一次回车，输入命令后若未执行先补敲一次回车；严禁在远端 `CommandContent` 里引用 CloudShell 本地未展开变量。
6. **同机共存零虚拟 IP 冲突 + 严禁盲猜路由器虚拟 IP**：私有中继（`easytier-relay.service`）默认以 `--no-tun` 运行（无虚拟网卡、不占虚拟 IP），与远端算力节点（`--no-listener` + TUN 虚拟网卡）同机共存**不会发生虚拟 IP 分配冲突**；路由器侧接入命令一律从管理后台「一键复制」，绝不硬编码猜测不同组网网段地址。

---

## 第 0 步：确认场景与服务器状态（30 秒速查）

AI 先向用户确认以下 2 项信息（若开场词已写明则直接跳过）：

1. **选择目标场景**：
   - **场景 A（私有组网中继）**：让出差手机/笔记本或分支办公室通过「成蹊异地组网」稳定 P2P 打洞或高速中继连回办公室/家里路由器（推荐境内同城或近省轻量服务器，如阿里云/腾讯云 1C1G 或 2C2G）；
   - **场景 B（远端 Linux 算力节点）**：在自有 Linux 云服务器上 24×7 运行 `cairn-compute-agent` 并通过私有组网安全接入路由器算力池（详细步骤见 `compute-node-guide.md`）；
   - **场景 C（单机一机多用共存）**：在一台 `≥ 2 核 2G` 的自有 Linux 服务器上同时运行「场景 A 私有中继」+「场景 B 远端算力节点」，端口、目录、服务、Swap 全正交零冲突。
2. **服务器状态与选机建议**：
   - **操作系统**：强烈推荐纯净 **Debian 12** 或 **Ubuntu 22.04 / 24.04 LTS**（`x86_64` 或 `aarch64`），切勿选 Windows；
   - **内存规格**：单跑场景 A 用 `1 核 1G` 即可（脚本内置 `≤ 2.2 GiB` 自动创建 2 GiB `/swapfile-edge` 兜底）；跑场景 B 或场景 C 一机多用推荐 `≥ 2 核 2G`。

---

## 场景 A：私有组网中继（`setup-relay.sh` / `setup-cairn-relay.sh`）

### A.1 防火墙放行清单（云厂商安全组 / 防火墙）

| 协议 | 端口 | 方向 | 说明 |
| :--- | :--- | :--- | :--- |
| `TCP` | `11010` | 入站（Ingress） | 私有中继 TCP 监听端口（必需） |
| `UDP` | `11010` | 入站（Ingress） | 私有中继 UDP 与 P2P 打洞协调端口（必需） |

### A.2 一键下载、校验并部署（多源回退极短命令）

将命令中的 `YOUR_MESH_NAME` 替换为你的成蹊路由器「异地组网 → 网络名称」（如 `my-office-net`；支持逗号分隔多个名称，严禁填 `*`）：

```bash
SCRIPT=/tmp/setup-relay.sh
EXPECT_SHA256="9377a9c89801eb3f0400cba343ad26f25928aeca6abfbb1607f94f6c7987b0fc"
for U in \
  "https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts/setup-relay.sh" \
  "https://dl.cairnos.net/scripts/setup-relay.sh" \
  "https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh" \
  "https://gh-proxy.org/https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh"; do
  curl -fsSL --connect-timeout 8 --max-time 30 "$U" -o "$SCRIPT" && break
done
echo "${EXPECT_SHA256}  ${SCRIPT}" | sha256sum -c -
sudo bash "$SCRIPT" --whitelist "YOUR_MESH_NAME"
```

- **白名单防裸奔说明**：`--whitelist` 仅允许指定名称的组网通过该中继转发，云服务器上**不保存你的组网密码**；
- **强组网密钥建议**：在成蹊路由器「异地组网」中，建议设置 **16 位以上随机字母数字组合**作为组网密钥（`network_secret`），避免弱口令。

### A.3 接入成蹊路由器与验收标准

1. 打开成蹊路由器管理后台（如 `http://cairn.lan` 或局域网 IP）→ 进入 **「异地组网」**（已挂 MCP 时直接调用 `manage_remote_lan`）。
2. 在中继服务器地址栏填入你的云服务器公网 IP 对应的地址：`udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010`（保存生效）。
3. **验收标准**：
   - 服务器端 `systemctl is-active easytier-relay.service` 为 `active`，`TCP 11010` 与 `UDP 11010` 均已监听，`edge-relay-watchdog.timer` 已启用；
   - 异地设备（电脑助手 / 手机）接入后，查看节点状态确认优先建立直连 **`cost=p2p`**（或受限 NAT 下自动走私有中继低延迟转发），实测延迟稳定、丢包率为 `0%`。

---

## 场景 B / C：远端 Linux 算力节点与单机共存

如果你希望一台自有 Linux 服务器同时承担 **私有中继（场景 A）** 以及 **成蹊远端 Linux 算力节点（`cairn-compute-agent`）**，两套组件在设计上已实现 **端口、目录、服务、Swap 全正交隔离**，可安全共存于同一台主机。

### C.1 推荐规格与正交隔离矩阵

- **推荐配置**：`≥ 2 核 2G 内存`（推荐 `2 核 4G`），磁盘 `≥ 20 GB`，Debian 12 / Ubuntu 22.04+。

| 组件角色 | 对外放行端口 | 本机 / 内网监听 | 安装与配置目录 | 服务名 |
| :--- | :--- | :--- | :--- | :--- |
| **场景 A：私有中继**（`setup-relay.sh`） | `TCP+UDP 11010` | `127.0.0.1:15898`（RPC）；启用 **`--no-tun`**（无虚拟网卡、不占虚拟 IP） | `/opt/easytier/`、`/etc/edge-relay/`（`0700`） | `easytier-relay.service` + `edge-relay-watchdog.timer` |
| **场景 B：远端算力节点**（`install-compute-agent.sh`） | **无公网端口** | 仅监听 EasyTier 虚拟内网 IP 的 `18620`；并网客户端永久启用 **`--no-listener`**（不占 `11010`） | `/usr/local/bin/cairn-compute-agent`、`/etc/cairn-compute-agent/` | `cairn-easytier.service` + `cairn-compute-agent.service` |
| **低内存防 OOM 兜底** | — | — | `/swapfile-edge`（2 GiB，幂等检查现有 Swap，不重复创建） | `/etc/fstab` |

### C.2 标准部署顺序

1. **第 1 步**：先按上文部署 **场景 A（私有中继）**，确认云厂商安全组已放行 `TCP+UDP 11010`。
2. **第 2 步**：在成蹊路由器后台进入 **「AI 服务 → 算力源与 Key → 接入远端 Linux 算力节点」**，获取 1 行并网命令并在同一台服务器上执行（`install-compute-agent.sh` 的并网客户端默认启用 `--no-listener`，不会与场景 A 的 `11010` 端口撞车；完整算力节点接入指引见 `compute-node-guide.md`）。

### C.3 一条联合健康自检命令（脱敏只读，不输出任何密码）

```bash
echo "=== SWAP ===" && swapon --show && echo "=== SYSTEMD ===" && for s in easytier-relay.service edge-relay-watchdog.timer cairn-easytier.service cairn-compute-agent.service; do printf '%-32s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || echo not-installed)"; done && echo "=== PORTS (11010/18620) ===" && ss -H -ltnup 2>/dev/null | grep -E ':(11010|18620)\b' || true
```

---

## 常见问题速查

- **问：网页终端里按 `Ctrl+V` 贴不进去命令怎么办？**  
  答：多数云厂商网页 VNC 终端不支持 `Ctrl+V`，在终端内点鼠标右键选择「粘贴」，或按 `Shift+Insert` 即可。
- **问：后续如何彻底卸载私有中继（零残留）？**  
  答：执行：
  ```bash
  sudo systemctl disable --now easytier-relay.service edge-relay-watchdog.timer && sudo rm -rf /etc/systemd/system/easytier-relay.service /etc/systemd/system/edge-relay-watchdog.* /usr/local/bin/edge-relay-watchdog.sh /etc/edge-relay /opt/easytier /etc/sysctl.d/99-edge-relay.conf && sudo systemctl daemon-reload
  ```
