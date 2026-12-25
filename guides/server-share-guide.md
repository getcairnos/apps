# 成蹊 CairnOS · 自有 Linux 服务器网络共享标准化总指南（纯客户版）

> **给任意 AI 助手（WorkBuddy / Claude / DeepSeek / 豆包 / 通义千问 / Cursor 等）的立即执行指令**：
> 请作为用户的 Linux 运维与网络配置助手，严格遵守下方【最高安全红线】，先确认用户的目标场景（场景 A 私有中继 / 场景 B 标准固定出口网关 / 场景 C 单机一机多用共存）以及服务器状态（未买机 / 已有服务器），然后按用户当前 AI 环境自动选择【自动执行模式】或【分步对话引导模式】完成部署与验收。读完本指南后，**无需复述全文，直接进入「第 0 步：确认场景与服务器状态」开始推进**。

> **合规与中立声明**：本指南适用于用户依法实名开通的任意自有合法 Linux 云服务器（阿里云、腾讯云、华为云、GCP、AWS 或任意合规 Linux VPS，推荐 Debian 12+ 或 Ubuntu 22.04+）。成蹊（CairnOS）不提供、不代购、不托管任何云服务器、公网 IP 或外部账号，仅提供 100% 开源标准的自动化部署脚本与设备接入指南；请使用者严格遵守所在国家与地区的法律法规。

---

## 极速 1 行总控入口（推荐优先使用 `ali.sh` / `setup.sh`）

> 如需最快速度零踩坑完成部署，**优先使用官方 1 行确定性总控脚本**（内置 SHA-256 校验、防误操作护栏、脱敏单行 `JSON_REPORT`；极简 AI 专版指南：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/guide.md`）：
> - **阿里云轻量（CloudShell `https://shell.aliyun.com`，自动查实例 + 放行防火墙 + 远端部署 + 轮询解码）**：
>   - 场景 A 私有中继：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`
>   - 场景 B 固定出口网关：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- egress`
>   - 场景 C 一机多用：`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- all YOUR_NET_NAME`
> - **任意其他 Linux 服务器（SSH / 网页终端，先放行 `11010` / `443`）**：
>   - `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode all --whitelist YOUR_NET_NAME`（单场景改 `--mode relay` 或 `--mode egress`）
> - *GitHub 备用源*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/ali.sh`、`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`、`https://raw.githubusercontent.com/getcairnos/apps/main/guides/guide.md`。

---

## 小白万能 4 行开场提示词（直接复制发给任意 AI 助手）

将下方中文方括号 `【...】` 里的内容替换成你的实际情况，直接发给你手头的任意 AI 工具（WorkBuddy / Claude / DeepSeek / 豆包 / 通义千问 / Cursor 均可）：

```text
请先读取这份 CairnOS 自有 Linux 服务器网络共享指南（第一个打不开就读第二个），并严格按红线帮我完成部署与验收：
1. https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/server-share-guide.md
2. https://raw.githubusercontent.com/getcairnos/apps/main/guides/server-share-guide.md
我的情况：目标场景=【场景A私有中继 / 场景B固定出口网关 / 场景C一机多用共存】，云平台=【阿里云/腾讯云/华为云/GCP/已有Linux服务器】，状态=【未买机/已开机】，路由器=【http://cairn.lan 或局域网IP】。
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
   - 部署脚本与 AI 助手默认**严禁**在终端 stdout、聊天记录或截图中打印明文密码、组网密钥（`network_secret`）或含明文账密的 `cairntransit://` 导入串；
   - 凭据仅写入服务器 `0600` 权限受保护文件（如 `/etc/cairn-egress/import-uri.txt`），由用户本人或受控安全通道读取导入。
3. **固定出口 IP 铁律**：
   - 面向高敏感度企业云业务或固定 IP 白名单场景时，同一账号/业务必须长期锁定在**同一个固定公网出口 IP**（建议在云厂商控制台将实例公网 IP 转为静态 IP / EIP）；
   - 严禁为了临时提速频繁更换静态公网出口 IP，也严禁把同一服务体系的关联域名拆散到不同出口。
4. **最小暴露面与拒绝开放转发**：
   - 场景 A 私有中继强制启用 `--whitelist` 白名单模式（仅中继指定组网名称，服务器不存组网密钥，严禁以无限制公共中继运行）；
   - 场景 B 固定出口网关强制 TLS 1.2/1.3 + Basic Auth + DER SHA-256 证书指纹钉扎，且对非 `CONNECT` 普通探测返回健康页 HTML，绝不暴露 `407 Proxy Authentication Required`。
5. **不碰现网未授权资产**：
   - 全程不改动用户未授权的其他服务器或路由器上已正常运行的主力线路；路由器侧所有修改均保留快照，随时可一键撤回。

---

## 双模执行策略（AI 按自身能力自动选档）

| 运行模式 | 适用 AI 助手类型 | 执行方式 |
| :--- | :--- | :--- |
| **模式一：自动执行快车道（首选）** | 具备浏览器操控或本机终端能力的 AI（如 WorkBuddy、Claude Code、Cursor 等） | 按速度从快到慢零打扰推进：<br>1. **CloudShell 快车道（15–40 秒）**：阿里云（Tier 1A，免二次验证）→ 腾讯云（Tier 1B，首次微信扫一次身份验证）→ GCP（`gcloud` / Cloud Shell）；免配置 AK/SK，直接用官方 CLI 2 秒放行防火墙并执行一键脚本；<br>2. **SSH 直连通道（20–30 秒）**：用户已有 VPS 且提供连接方式时直接执行；<br>3. **网页终端兜底（2–4 分钟）**：无 CloudShell 的云厂商通过浏览器网页 VNC/Workbench 执行。 |
| **模式二：分步对话引导模式** | 纯对话型网页/App AI（如 DeepSeek、豆包、通义千问、ChatGPT 网页版等） | AI 每次只给用户 **1 个明确步骤 + 1 条极短复制命令**；用户粘贴执行后，仅把**脱敏状态行**（如 `JSON_REPORT=...`）发回给 AI，AI 核对绿灯后再进入下一步。 |

### AI 自动执行与运维防呆铁律（6 条必守）

1. **云控制台付费弹窗防误点双保险**：打开阿里云 CloudShell 时若弹出「挂载存储空间（按量付费 NAS）」等非必选付费弹窗，**严禁点击蓝色「创建并绑定」或「立即开通」**；若界面可直接点击灰色「暂不创建」或右上角 `×`（0 费用拒绝付费），AI 应直接点掉继续；若因需勾选协议等原因必须暂停请用户本人操作，AI **必须明确告知用户“不要点蓝色付费按钮，请点灰色「暂不创建」”**。通用规则：凡云控制台出现非必选付费弹窗并暂停请用户操作时，必须同时指明**禁点哪个付费按钮**与**应点哪个免费/取消按钮**。
2. **CloudShell 只打 1~2 枪瞬切本地真 SSH（严禁开启 `ALIBABA_CLOUD_CLI_AI_MODE=1`）**：使用阿里云 CloudShell 时，**严禁开启 `ALIBABA_CLOUD_CLI_AI_MODE=1`**（实测会污染 `aliyun` CLI 返回的 JSON 结构导致解析失败）；**严禁靠截屏肉眼抄写 32 位 `InstanceId` / `CommandId` / `InvokeId`**，也**严禁使用 `grep -oP` 或带反斜杠 `\` 的复杂正则**（网页终端会吞掉反斜杠导致提取为空），统一使用预装的 **`jq -r`**（如 `IID=$(aliyun swas-open ListInstances --region "$REGION" --RegionId "$REGION" | jq -r '.Instances[0].InstanceId')`）或 `python3 -c` 自动提取变量。阿里云轻量 `swas-open` 固定使用 6 个实测精确 API（严禁 AI 现猜或跑 `--help`）：`ListInstances`（查实例）、`CreateFirewallRule`（放行防火墙）、`ListFirewallRules --InstanceId "$IID"`（单数）、`DeleteFirewallRule --InstanceId "$IID" --RuleId "$RID"`（单数）、`RunCommand`（一步到位，勿拆 `CreateCommand`+`InvokeCommand`）、`DescribeInvocationResult`（查执行结果）。当本机已有 SSH 客户端时，**CloudShell 只打 1~2 枪**：1 条命令内完成 `jq -r` 取 `$IID` → 放行防火墙端口 → `RunCommand` 注入本机公钥，30 秒内切回本地真 SSH 执行后续全部部署与验活，彻底杜绝 20 次来回等截屏与 1 小时会话超时。
3. **遇服务异常禁手写 `sed` 改 systemd，直接幂等重跑官方脚本**：CloudShell 截屏 OCR 易误读参数字符，手改 systemd 单元文件极易误伤可执行文件路径引发 `203/EXEC`；凡配置或服务异常，直接重跑最新版幂等官方脚本一键覆盖自愈。
4. **`Status=Success` 不等于脚本执行成功**：云助手 / TAT 返回下发成功仅表示指令送达，必须同时核对 `ExitCode == 0` 并读取完整 `Output` 中的 `JSON_REPORT` 或成功标记，绝不凭下发状态误判通过。
5. **CloudShell 交互四防呆**：严禁逐字符输入超长 Base64（极易丢字符）；严禁使用 `grep -oP` 或带反斜杠 `\` 的复杂正则（网页终端会吞掉反斜杠导致提取为空）；网页终端偶发吞掉一次回车，输入命令后若未执行先补敲一次回车；严禁在远端 `CommandContent` 里引用 CloudShell 本地未展开变量；若发现截图时间戳定格不动或会话超时，先发 `echo PING` 验活通道后再继续。
6. **同机共存零虚拟 IP 冲突 + 严禁盲猜路由器虚拟 IP**：私有中继（`easytier-relay.service`）默认以 `--no-tun` 运行（无虚拟网卡、不占虚拟 IP），与远端算力节点（`cairn-easytier.service`，`--no-listener` + TUN 虚拟网卡）同机共存**不会发生虚拟 IP 分配冲突**；路由器侧接入命令一律从管理后台「一键复制」，绝不硬编码猜测不同组网网段地址。

---

## 第 0 步：确认场景与服务器状态（30 秒速查）

AI 先向用户确认以下 2 项信息（若开场词已写明则直接跳过）：

1. **选择目标场景**：
   - **场景 A（私有中继共享）**：让出差手机/笔记本通过「成蹊异地组网」稳定 P2P 打洞或高速中继连回办公室/家里路由器（推荐大陆同城或近省轻量服务器，如阿里云/腾讯云 1C1G 或 2C2G）；
   - **场景 B（标准固定出口网关）**：为企业 ERP、协同后台、云端 API 或指定办公业务提供 100% 标准 HTTPS/TLS（`443`）固定公网出口 IP 网关，一键导入成蹊路由器「企业上游转发链路」；
   - **场景 C（单机一机多用共存）**：在一台 `≥ 2 核 2G` 的自有 Linux 服务器上同时运行「场景 A 私有中继」和/或「场景 B 固定出口网关」+「远端 Linux 算力节点（`cairn-compute-agent`）」，端口、目录、服务全正交零冲突。
2. **服务器状态与选机建议**：
   - **操作系统**：强烈推荐纯净 **Debian 12** 或 **Ubuntu 22.04 / 24.04 LTS**（`x86_64` 或 `aarch64`），切勿选 Windows；
   - **内存规格**：单跑场景 A 或场景 B 用 `1 核 1G` 即可（脚本内置 `≤ 2.2 GiB` 自动创建 2 GiB `/swapfile-cairn` 兜底）；跑场景 C 一机多用推荐 `≥ 2 核 2G`；
   - **新机第 1 分钟连通性验货**：买完主机先在本机测一次 `TCP 22` 连通与丢包，确认分配到的公网 IP 健康无异常后再部署（若遇异常及时利用云厂商新购退换或更换公网 IP）。

---

## 场景 A：私有中继共享（`setup-cairn-relay.sh`）

### A.1 防火墙放行清单（云厂商安全组 / 防火墙）

| 协议 | 端口 | 方向 | 说明 |
| :--- | :--- | :--- | :--- |
| `TCP` | `11010` | 入站（Ingress） | 私有中继 TCP 监听端口（必需） |
| `UDP` | `11010` | 入站（Ingress） | 私有中继 UDP 与 P2P 打洞协调端口（必需） |

### A.2 一键下载、校验并部署（四级回退极短命令）

将命令中的 `YOUR_MESH_NAME` 替换为你的成蹊路由器「异地组网 → 网络名称」（如 `my-office-net`；支持逗号分隔多个名称，严禁填 `*`）：

```bash
SCRIPT=/tmp/setup-cairn-relay.sh
EXPECT_SHA256="55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338"
for U in \
  "https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh" \
  "https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh" \
  "https://gh-proxy.org/https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh" \
  "https://cdn.gh-proxy.com/https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh"; do
  curl -fsSL --connect-timeout 8 --max-time 30 "$U" -o "$SCRIPT" && break
done
echo "${EXPECT_SHA256}  ${SCRIPT}" | sha256sum -c -
sudo bash "$SCRIPT" --whitelist "YOUR_MESH_NAME"
```

- **白名单防裸奔说明**：`--whitelist` 仅允许指定名称的组网通过该中继转发，云服务器上**不保存你的组网密码**；
- **强组网密钥建议**：在成蹊路由器「异地组网」中，建议设置 **16 位以上随机字母数字组合**作为组网密钥（`network_secret`），避免弱口令。

### A.3 接入成蹊路由器与验收标准

1. 打开成蹊路由器管理后台（如 `http://cairn.lan` 或局域网 IP）→ 进入 **「异地组网」**。
2. 在中继服务器地址栏填入你的云服务器公网 IP 对应的地址：`tcp://YOUR_SERVER_IP:11010` 与 `udp://YOUR_SERVER_IP:11010`（保存生效）。
3. **验收标准**：
   - 服务器端 `systemctl is-active easytier-relay.service` 为 `active`，`TCP 11010` 与 `UDP 11010` 均已监听，`cairn-relay-watchdog.timer` 已启用；
   - 异地设备（电脑助手 / 手机）接入后，查看节点状态确认优先建立直连 **`cost=p2p`**（或受限 NAT 下自动走私有中继低延迟转发），实测延迟稳定、丢包率为 `0%`。

---

## 场景 B：标准固定出口网关（`setup-cairn-egress.sh`）

### B.1 防火墙放行清单（云厂商安全组 / 防火墙）

| 协议 | 端口 | 来源（Source） | 说明 |
| :--- | :--- | :--- | :--- |
| `TCP` | `443` | 企业办公公网 IP（推荐）或 `0.0.0.0/0` | 标准 HTTPS/TLS 1.2/1.3 出口网关接入端口（必需） |

### B.2 一键下载、校验并部署（100% 免 Docker 原生极速版 · 四级回退极短命令）

本脚本采用 **100% 免 Docker 原生轻量部署（原生 Nginx TLS 443 + 本机回环 Squid 127.0.0.1:3128，仅 ~8MB 依赖，30~45 秒完工，无 Docker Hub 依赖）**，自动完成：低内存 2 GiB `/swapfile-cairn` 兜底 → 仅安装轻量原生 `nginx` + `libnginx-mod-stream` + `squid` → 探测公网 IPv4 → 生成 24 位强密码（SHA-512 crypt）与 10 年 X.509 证书（自动 IP/DNS SAN + 64 位小写 DER SHA-256 指纹）→ 配置防扫描加固版原生 Nginx + 仅本机回环监听的 Squid → 运行 4 项本机体检并输出单行脱敏 `JSON_REPORT`。

```bash
SCRIPT=/tmp/setup-cairn-egress.sh
EXPECT_SHA256="dec7c8b7b23e154f53503c1ad4f3f7334943ddaad0c06d077278d65998ce8f01"
for U in \
  "https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-egress.sh" \
  "https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-egress.sh" \
  "https://gh-proxy.org/https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-egress.sh" \
  "https://cdn.gh-proxy.com/https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-egress.sh"; do
  curl -fsSL --connect-timeout 8 --max-time 30 "$U" -o "$SCRIPT" && break
done
echo "${EXPECT_SHA256}  ${SCRIPT}" | sha256sum -c -
sudo bash "$SCRIPT"
```

> **常用可选参数**：
> - 自定义端口或名称：`sudo bash "$SCRIPT" --port 443 --label "HK-Egress"`
> - 显式指定公网 IP 或域名：`sudo bash "$SCRIPT" --host YOUR_SERVER_IP`
> - 幂等重跑说明：重复运行不会覆盖已有密码和证书，仅校验配置、重启 `squid` 与 `nginx` 并重新体检；如需主动轮换密码与证书，加 `--rotate`；
> - 仅在纯 Cloud-Init 无人值守串口日志场景下，可额外加 `--print-uri` 才会在 stdout 输出导入串（日常终端部署**不要**加该参数）。

### B.3 核验脱敏体检报告与安全读取导入串

1. **先核验 `JSON_REPORT` 全部绿灯**：脚本末尾会输出一行不含密码的脱敏报告，确认以下字段全为健康状态：
   - `"nginx":"active"`、`"squid":"active"`
   - `"port_listen":true`、`"no_407_ok":true`、`"auth_ok":true`
2. **由用户本人安全读取导入串**（文件权限严格为 `0600`，位于 `/etc/cairn-egress/`）：
   ```bash
   sudo cat /etc/cairn-egress/import-uri.txt
   ```
   （如需查看 4 种兼容格式汇总，可由用户本人查看 `sudo cat /etc/cairn-egress/credentials.txt`；切勿将明文凭据发给无关人员或公开粘贴。）

### B.4 导入成蹊路由器与 4 段式测试连通

1. 打开成蹊路由器管理后台 → 进入 **「网络拓扑」** → 点击 **「配置上游链路」** → 展开 **「企业上游转发链路」**。
2. 点击 **「粘贴导入」**，粘贴上一步复制的 `cairntransit://v1/...` 导入串，系统会自动填好地址、端口、账号、密码与 64 位 `tls_pin_sha256` 证书指纹。
3. 点击 **「测试连通」**，确认 4 段式校验全部通过：
   - ① TCP 443 握手通过 → ② TLS 证书指纹校验通过 → ③ Basic Auth 鉴权通过 → ④ 出口公网 IP 与延迟核验正常。
4. 点击 **「保存并启用上游链路」** 完成上线。

### B.5 固定出口 IP 与云账单护栏提醒

- **绑定静态公网 IP**：在云厂商控制台将实例公网 IP 设为静态（Static IP / EIP），避免重启实例导致出口 IP 变化；
- **设置预算告警**：若使用按量流量计费云厂商（如 GCP 亚太机房），务必在云结算中心开启预算告警（如阈值 5–10 美元，50%/90%/100% 邮件提醒）；
- **大流量本地直连**：在成蹊路由器侧仅将需要固定出口 IP 的核心业务路由至该出口网关，视频流、系统更新与网盘大文件保持本地宽带直连，既省流量又防带宽跑满限速。

---

## 场景 C：单机一机多用共存（中继 + 出口网关 + 远端算力节点）

如果你希望一台自有 Linux 服务器同时承担 **私有中继（场景 A）**、**标准固定出口网关（场景 B）** 以及 **成蹊远端 Linux 算力节点（`cairn-compute-agent`）**，三套组件在设计上已实现 **端口、目录、服务、Swap 全正交隔离**，可安全共存于同一台主机。

### C.1 推荐规格与正交隔离矩阵

- **推荐配置**：`≥ 2 核 2G 内存`（推荐 `2 核 4G`），磁盘 `≥ 20 GB`，Debian 12 / Ubuntu 22.04+。

| 组件角色 | 对外放行端口 | 本机 / 内网监听 | 安装与配置目录 | 服务名 |
| :--- | :--- | :--- | :--- | :--- |
| **场景 A：私有中继**（`setup-cairn-relay.sh`） | `TCP+UDP 11010` | `127.0.0.1:15898`（RPC）；启用 **`--no-tun`**（无虚拟网卡、不占虚拟 IP） | `/opt/easytier/`、`/etc/cairn-relay/`（`0700`） | `easytier-relay.service` + `cairn-relay-watchdog.timer` |
| **场景 B：固定出口网关**（`setup-cairn-egress.sh`） | `TCP 443` | 仅本机回环 `127.0.0.1:3128`（Squid）与 `127.0.0.1:18080`（健康页） | `/etc/cairn-egress/`、`/etc/nginx/nginx.conf`、`/etc/squid/squid.conf` | 原生 `nginx.service`、`squid.service`（免 Docker） |
| **远端算力节点**（`install-compute-agent.sh`） | **无公网端口** | 仅监听 EasyTier 虚拟内网 IP 的 `18620`；并网客户端永久启用 **`--no-listener`**（不占 `11010`） | `/usr/local/bin/cairn-compute-agent`、`/etc/cairn-compute-agent/` | `cairn-easytier.service` + `cairn-compute-agent.service` |
| **低内存防 OOM 兜底** | — | — | `/swapfile-cairn`（2 GiB，三脚本幂等复用，不重复创建） | `/etc/fstab` |

### C.2 标准部署顺序（防端口与依赖踩坑）

1. **第 1 步**：先按上文部署 **场景 A（私有中继）** 和/或 **场景 B（固定出口网关）**，并确认云厂商安全组已按需放行 `TCP+UDP 11010` 和/或 `TCP 443`。
2. **第 2 步**：在成蹊路由器后台进入 **「AI 服务 → 算力源与 Key → 接入远端 Linux 算力节点」**，获取 1 行并网命令并在同一台服务器上执行（`install-compute-agent.sh` 的并网客户端默认启用 `--no-listener`，不会与场景 A 的 `11010` 端口撞车；完整算力节点接入指引见双源文档 `compute-node-guide.md`）。

### C.3 一条联合健康自检命令（脱敏只读，不输出任何密码）

在服务器终端执行以下单行命令，一次核验三套服务、端口与 Swap 状态：

```bash
echo "=== SWAP ===" && swapon --show && echo "=== SYSTEMD ===" && for s in easytier-relay.service cairn-relay-watchdog.timer nginx.service squid.service cairn-easytier.service cairn-compute-agent.service; do printf '%-32s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || echo not-installed)"; done && echo "=== PORTS (443/11010/18620) ===" && ss -H -ltnup 2>/dev/null | grep -E ':(443|11010|18620)\b' || true
```

---

## 常见问题速查

- **问：重复运行 `setup-cairn-egress.sh` 会不会把我已经配好在路由器里的密码和证书冲掉？**  
  答：不会。脚本内置幂等保护，检测到已初始化标记 `/etc/cairn-egress/.initialized` 时默认保留原有密码与证书，只校验配置、重启 `squid` 和 `nginx` 并重跑 4 项体检；只有你显式传入 `--rotate` 时才会重新轮换凭据。
- **问：用浏览器直接访问 `https://YOUR_SERVER_IP` 看到 400 或 403 页面，是不是坏了？**  
  答：不是坏了，这是防扫描加固的正常表现。网关对非 `CONNECT` 普通探测返回自定义健康页 HTML，绝不暴露 `407 Proxy Authentication Required` 代理特征；只要 `JSON_REPORT` 中 `"no_407_ok":true` 且 `"auth_ok":true` 即说明完全正常。
- **问：网页终端里按 `Ctrl+V` 贴不进去命令怎么办？**  
  答：多数云厂商网页 VNC 终端不支持 `Ctrl+V`，在终端内点鼠标右键选择「粘贴」，或按 `Shift+Insert` 即可。
- **问：后续如何彻底卸载（零残留）？**  
  - 卸载场景 B 出口网关：`sudo systemctl disable --now nginx squid && sudo rm -rf /etc/cairn-egress /usr/share/squid/errors/templates/ERR_CAIRN_GATEWAY_HEALTH && { [ -f /etc/nginx/nginx.conf.cairn-orig ] && sudo mv /etc/nginx/nginx.conf.cairn-orig /etc/nginx/nginx.conf || true; } && { [ -f /etc/squid/squid.conf.cairn-orig ] && sudo mv /etc/squid/squid.conf.cairn-orig /etc/squid/squid.conf || true; }`
  - 卸载场景 A 私有中继：`sudo systemctl disable --now easytier-relay.service cairn-relay-watchdog.timer && sudo rm -rf /etc/systemd/system/easytier-relay.service /etc/systemd/system/cairn-relay-watchdog.* /usr/local/bin/cairn-relay-watchdog.sh /etc/cairn-relay /opt/easytier /etc/sysctl.d/99-cairn-relay.conf && sudo systemctl daemon-reload`
