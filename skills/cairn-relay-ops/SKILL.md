---
name: cairn-relay-ops
description: Agent-agnostic, multi-cloud end-to-end SOP for selecting, provisioning, firewalling, deploying, and verifying a CairnOS EasyTier private relay server (Alibaba Cloud, Tencent Cloud, Huawei Cloud, or any global Linux VPS) using the unified setup-cairn-relay.sh script, with strict payment/compliance redlines and P2P ratio verification.
---

# CairnOS EasyTier 私有中继端到端运维与部署 Skill（跨 AI 工具 · 多云通用版）

本 Skill 适用于任意具备浏览器自动化或终端执行能力的 AI 编程/办公助手（包括但不限于 Antigravity、Claude Code、WorkBuddy、Cursor、Codex 等）。按本 SOP 顺序执行：**Phase 0 浏览器接管与账号登录引导 → Phase 1 云主机选型与规格填报（支付前强制停步）与防火墙放行 → Phase 2 极短一行命令标准化部署 → Phase 3 成蹊 CairnOS 路由器接入与双端验收**。

> **双源地址（GitHub 主源 + 腾讯云 COS 国内自有备选源，第一个打不开自动访问第二个）**：
> - **Skill 文档**：
>   1. GitHub：`https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md`
>   2. 腾讯云 COS 国内备选：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md`
> - **一键部署脚本**：
>   1. GitHub Raw：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh`
>   2. 腾讯云 COS 国内备选：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh`

---

## 安全、支付与合规硬红线（最高优先级，严禁触碰）

1. **绝不替用户点击最终支付 / 扣款按钮**：涉及云厂商下单购买时，AI 完成地域、规格、镜像与协议勾选后，**必须停留在最终下单 / 支付确认页**，向用户清晰汇报地域、配置、镜像与应付金额，由用户本人核对并扫码完成付款。
2. **绝不裸跑 EasyTier 公共转发**：EasyTier 默认会对所有虚拟网开放转发。部署脚本**强制**要求传入 `--whitelist '<your-network-name>'`（推荐，云主机零密钥留存）或 `--private-network` + `--private-secret`（`--private-mode true`）；未传访问控制参数或传入 `--whitelist '*'` 时脚本会直接报错退出。
3. **境内节点绝不挂域名开公网网页 / API**：纯 IP 仅跑 EasyTier 中继端口即可；一旦在中继机绑定域名对外提供 Web 页面或公开 API，将触发 ICP 备案与 30 日内公安联网备案义务。
4. **3389 / 22 等管理口严禁直接暴露公网 + 日志留痕**：内网机器的远程桌面（3389）与 SSH（22）严禁直接做公网端口映射，应仅允许通过组网私网网段访问；中继机本机 SSH 配合 Fail2Ban（脚本已自动配置）或安全组来源限制；涉及企业/客户资料的远控场景应开启 MFA 与操作日志留存。
5. **国内业务中继优先部署在境内就近地域**：国内多机管理与远程桌面中继优先选境内云厂商就近地域（如华南深圳/广州、华东上海/杭州、华北北京），降低延迟并避免不必要的跨境绕路。

---

## 标准开场输入契约（用户只需提供 2~3 个信息）

启动本流程前，向用户确认以下 2~3 项信息（若用户已在开场消息中给出，直接进入执行，不重复追问）：

1. **目标云平台（可直接附购买页 / 控制台网址）**：`阿里云` / `腾讯云` / `华为云` / `其他已有 Linux VPS（提供 SSH 信息）`；若尚未在可被 AI 接管的浏览器登录，直接给平台名或网址即可，由 AI 按 Phase 0 引导登录；
2. **目标场景与最近地域**：
   - `日常远程办公（1~2 人）` → 推荐 **腾讯云 Lighthouse 2核2G4M**（¥99/年，两年锁价）或 **阿里云 ECS 经济型 e 2核2G3M 不限流量**（¥99/年长期同价）；
   - `远程视频剪辑 / 多人大带宽突发` → 推荐 **阿里云轻量应用服务器 200M 峰值不限流量**（首年 ¥38–68）；
   - 最近地域：如 `华南（深圳/广州）`、`华东（上海/杭州）`、`华北（北京）`；
3. **成蹊 CairnOS 路由器管理地址或组网网络名**：
   - 路由器局域网管理地址（如 `http://192.168.101.1`）**或** 组网网络名 `<your-network-name>`；
   - **最佳实践**：若用户提供路由器管理地址，AI 应优先使用浏览器自动化打开路由器后台 → **「异地组网」** 自动读取真实的组网网络名，避免用户手抄出错。

### 发给客户 / WorkBuddy / 任意 AI 助手的一键开场模板（双源防失联）

```text
请先完整阅读这份私有中继部署 Skill（第一个打不开就访问第二个国内备用源），并严格按里面的红线和步骤（从 Phase 0 浏览器接管与登录引导开始）帮我操作：
1. GitHub：https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md
2. 国内备用（腾讯云 COS）：https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md

我的信息：
- 目标云平台或购买页/控制台网址：腾讯云 / 阿里云 / 华为云 / 已有 VPS（可直接粘贴网址，如 https://cloud.tencent.com/product/lighthouse）
- 场景与地域：日常远程办公（或远程视频剪辑），离我最近的是 华南（广州/深圳）
- 路由器管理地址或组网网络名：http://192.168.101.1（或直接填写组网网络名）

执行要求：
1. 先探测你能否通过浏览器插件直控我的日常 Chrome/Edge；若无法控制，请直接用你的内置浏览器打开上面的云平台网址，并提醒我打开侧边栏扫码登录，等我登录完成后再继续（如我不便使用内置浏览器或电脑控制，则切换为纯指引 + 一行命令模式）。
2. 下单选好配置后必须停在支付确认页让我自己付款，严禁代点支付。
```

---

## 核心认知与适用边界

### 先纠正一个认知：中继不只是“打洞用一下”
- 国内网络环境下，P2P 打洞失败率高达 **40–70%**（成功率仅 30–60%，移动宽带与对称/双层 NAT 基本打不通）。
- 一旦打洞失败，全部远程桌面与异地组网流量都会直接压到中继节点上；因此中继必须按**扛住全量流量**的标准选型与调优，而不是“能连上就行”。
- 选型核心指标是 **续费锁价、流量是否封顶、UDP 延迟与丢包**，而非 CPU 核数（EasyTier 中继常驻内存仅十余 MB）。

### 适用边界：纯中继节点（`cairn-relay-ops`）vs Linux 无头算力节点（`cairn-compute-agent`）

| 维度 | 纯中继节点（本 Skill：`cairn-relay-ops`） | Linux 无头算力节点（`cairn-compute-agent`） |
| --- | --- | --- |
| **核心职责** | 仅做 EasyTier 异地组网与远程桌面流量转发（`--no-tun`），不跑 AI CLI | 24×7 运行官方 AI CLI（`claude` / `gemini` / `codex`）并入路由器算力池 |
| **服务与安装隔离** | `easytier-relay.service`、二进制位于 `/opt/easytier/`、本地 RPC `127.0.0.1:15898` | `cairn-compute-agent.service` + `cairn-easytier.service`、二进制 `/usr/local/bin/`、默认 RPC `15888`、网关端口 `18620`（仅私网监听） |
| **同机共存兼容性** | 与 `cairn-compute-agent` 二进制、服务名、RPC 端口、`/swapfile-cairn`（幂等共享）完全隔离不冲突；若同机部署且 `cairn-easytier` 需占 `11010`，可在中继侧指定 `--port 11020` | 两套服务可独立安装、升级与卸载，互不干扰 |

---

## Phase 0：浏览器接管与账号登录引导（三级优先级，防客户在普通 Chrome 登录后 AI 接管不到）

> **为什么必须先对齐浏览器（防呆背景）**：
> 客户习惯在自己日常的 Chrome / Edge 里先登录云账号，但实际落地时经常遇到：① 日常浏览器未安装 WorkBuddy / AI 浏览器插件；② WorkBuddy 或 AI 工具版本未更新；③ 未开启「电脑控制（Computer Use）」功能。结果 AI 根本看不到也操作不了用户自己打开的页面。因此**在进入 Phase 1 采购与控制台操作前，必须先按以下三级优先级确认浏览器接管方式**（已有 VPS 走纯 SSH 时可跳过本阶段）。

### 三级优先级决策（严格优先前两种，兼顾成功率与用户安全顾虑）

1. **优先级 1（首选 · 日常浏览器插件直控）**：
   - 先探测当前 AI 工具是否已连接用户日常 Chrome / Edge 的浏览器插件（如 WorkBuddy 浏览器扩展）；
   - 若已连通，直接接管用户日常浏览器标签页操作（免重复登录，且对担心内置浏览器安全的用户最友好）。
2. **优先级 2（标准通用 · AI 内置浏览器 + 提醒打开侧边栏登录）**：
   - 若日常浏览器未装插件或无法接管，**请用户将目标云平台购买页或控制台网址发给 AI（或由 AI 按所选平台直接打开下方官方网址）**，由 AI 在**内置浏览器**中打开该页面：
     - 腾讯云 Lighthouse：`https://cloud.tencent.com/product/lighthouse`
     - 阿里云轻量应用服务器：`https://www.aliyun.com/product/swas`
     - 阿里云 ECS：`https://www.aliyun.com/product/ecs`
     - 华为云 Flexus L：`https://www.huaweicloud.com/product/flexus-l.html`
   - 打开页面后，**必须明确提醒用户**（参考话术）：
     > 「我已在内置浏览器中为你打开了云平台页面，**请打开侧边栏查看内置浏览器页面，在里面扫码登录你的云账号，登录完成后告诉我一声**。」
   - 确认用户登录成功、页面已进入控制台登录态后，再继续 Phase 1 选型配单、停步支付与后续部署。
3. **优先级 3（最后兜底 · 电脑控制 / 零接管纯指引辅助）**：
   - 仅当以上两种方式均不可用、且用户已开启「电脑控制（Computer Use）」功能时，才使用电脑控制操作桌面浏览器（同样严格遵守支付前停步红线）；
   - 若用户出于安全考虑不愿使用内置浏览器或电脑控制，则直接切换为 **「人工点击 + AI 提供 400 字节一行命令」的零接管辅助模式**：AI 逐步给出选型规格、Debian 12 镜像与防火墙 11010 放行清单由用户点击，随后提供 Phase 2 的一行部署命令并协助核验结果。

---

## Phase 1：多云平台选型矩阵与差异化采购 / 防火墙 / 执行 SOP

### 1.1 云主机选型决策矩阵

| 服务商 / 产品 | 配置与带宽 / 流量 | 参考价格与续费口径 | 适用场景与核心避坑提示 |
| --- | --- | --- | --- |
| **腾讯云 Lighthouse（日常稳妥首选）** | 2核2G / 4M 峰值 / 300GB 月 | **¥99/年**（可同价续费 1 次 = 两年锁价） | 成本可预期，日常 RDP（1–2Mbps，月用 20 小时约 10–20GB）完全够用；选最近地域（广州/上海/北京） |
| **阿里云 ECS 经济型 e（长期兜底首选）** | 2核2G / 3M 固定 / **不限流量** | **¥99/年**（长期同价续费） | 长期不涨价且不限流量，打洞失败全量流量压过来也不怕超额账单；适合长期异地备用中继（3M≈375KB/s，不适合高码率视频剪辑） |
| **阿里云轻量应用服务器 200M（大带宽突发首选）** | 2核2G / **200M 峰值 / 不限流量** | **¥38–68 首年**（新客），到期回原价 | 适合**远程视频剪辑、高帧率远程桌面、大文件突发传输**；实测华南 1（深圳）手机热点远程桌面流畅拉满 |
| **华为云 Flexus L** | 2核2G / 3M / 400GB 月 | ¥98/年（按官网价续费） | **强制避坑**：必须在控制台网卡设置中手动关闭 **「源/目的地址检查」**，否则隧道能握手但业务转发不通 |
| **任意已有 / 海外 Linux VPS** | 30M~1Gbps | 按需 | 出海团队或已有闲置 Linux 主机；脚本自动识别为 `global` 走 GitHub 直连 |

> **推荐组合**：日常稳妥以 **腾讯云 Lighthouse 99 元机**（或突发大带宽选 **阿里云 200M 轻量**）做主力，预算允许再配一台 **阿里云 ECS 经济型 e 99 元机** 做异地备用双中继。

---

### 1.2 平台 A：阿里云（SWAS 轻量 200M / ECS 99 元）

1. **采购操作（完成 Phase 0 浏览器接管与登录后操作阿里云控制台）**：
   - 轻量 200M 入口：`https://www.aliyun.com/product/swas`（定位 200M 峰值不限流量套餐卡片）；ECS 99 元入口：阿里云官网 99 元活动页（2核2G / 3M 固定带宽 / 不限流量）。
   - 选择离主力路由器最近的国内地域（如 **华南 1（深圳）**、华东 1（杭州）、华北 2（北京））。
   - 点击 **「立即购买」** 打开右侧配置抽屉。
   - 逐项核对规格：确认带宽、流量上限及右侧结算金额符合预期（如 ¥38 / ¥68 / ¥99）。
   - **切换系统镜像**：在镜像区切换到 **「系统镜像」** 标签页，选择 **Debian 12**（原生内核支持 TCP BBR，轻量无冗余包）。
   - 勾选底部服务协议。
   - **强制停步支付**：停留在下单 / 支付确认页，向用户汇报核对好的地域、规格、镜像与价格，请用户本人完成支付。
2. **防火墙放行（已验证控制台避坑）**：
   - 实例创建并运行后，进入轻量控制台 → 实例详情 → **「防火墙」** → 添加两条规则：
     - 第 1 行：应用类型 `自定义` / 协议 **`TCP`** / 端口 **`11010`** / 源 IP **`0.0.0.0/0`**；
     - 第 2 行：应用类型 `自定义` / 协议 **`UDP`** / 端口 **`11010`** / 源 IP **`0.0.0.0/0`**。
   - **阿里云高频避坑**：点击 **`+ 新增规则`** 添加第 2 行时，第 2 行的「源 IP / 限制来源」输入框**不会自动带入 `0.0.0.0/0`**，必须手动补填 `0.0.0.0/0`，否则底部「确定」按钮会保持灰显禁用无法提交！
3. **脚本执行方式（首选「命令助手」）**：
   - 路径：实例详情 → **「命令助手」** → **「创建/执行命令」**（免配 SSH 密钥或密码，默认以 `root` 执行）。
   - **严禁直接粘贴完整脚本或超长 Base64**：阿里云命令助手使用 Monaco 编辑器，粘贴 12 KB+ 超长单行 Base64 会被静默截断，粘贴含 `cat <<'EOF'` 的多行脚本会被自动缩进破坏 `EOF`，且存在 18/24 KB 体积上限。
   - **唯一标准解法**：直接粘贴 Phase 2 中的 **约 400 字节极短单行 `curl` 命令**执行。

---

### 1.3 平台 B：腾讯云（Lighthouse 2核2G4M 99 元两年锁价）

1. **采购操作（完成 Phase 0 浏览器接管与登录后操作腾讯云控制台）**：
   - 打开 `https://cloud.tencent.com/product/lighthouse`（或腾讯云轻量应用服务器秒杀/特惠页），选择 **2核2G / 4M 峰值 / 300GB 月流量（¥99/年，可同价续费 1 次）**。
   - 选择离主力路由器最近的地域（如广州 / 上海 / 北京）。
   - 镜像区切换为 **「系统镜像」** → 选择纯净 **Debian 12**。
   - 核对配置与价格后，**强制停步在订单支付确认页**，由用户亲自核对并扫码付款。
2. **防火墙放行**：
   - 进入轻量应用服务器控制台 → 目标实例 → **「防火墙」** → 添加规则：
     - 规则 1：来源 `0.0.0.0/0` / 协议 **`TCP`** / 端口 **`11010`** / 策略 `允许`；
     - 规则 2：来源 `0.0.0.0/0` / 协议 **`UDP`** / 端口 **`11010`** / 策略 `允许`。
3. **脚本执行方式**：
   - 首选通过腾讯云 **TAT 自动化助手**（轻量控制台「运维工具 / 执行命令」，免配 SSH 密钥、默认 `root`）或点击实例 **「登录（OrcaTerm 网页终端）」**，直接粘贴运行 Phase 2 的同一行极短 `curl` 命令。

---

### 1.4 平台 C：华为云（Flexus 应用服务器 L 实例 2核2G3M）

1. **采购操作（完成 Phase 0 浏览器接管与登录后操作华为云控制台）**：
   - 打开华为云 Flexus 应用服务器 L 实例购买页，选择 **2核2G / 3M / 400GB 月** 套餐与最近地域（如华南-广州、华东-上海）。
   - 系统镜像选择纯净 **Debian 12**。
   - 核对价格与规格后，**强制停步在订单支付确认页**，由用户亲自完成付款。
2. **防火墙与网卡避坑（缺一不可）**：
   - 防火墙 / 安全组入方向放行 **`TCP 11010`** 与 **`UDP 11010`**（源地址 `0.0.0.0/0`）。
   - **华为云强制必做避坑项**：进入实例关联的弹性云服务器（ECS）→ **「网卡」** 详情页，手动**关闭「源/目的地址检查」**（Source/Destination Check）。若未关闭，EasyTier 隧道虽能与中继握手，但实际跨机转发流量会被云底层丢弃导致业务不通！
3. **脚本执行方式**：
   - 通过华为云网页终端（CloudShell / VNC）或 SSH 执行 Phase 2 的同一行极短 `curl` 命令。

---

### 1.5 平台 D：任意已有 / 海外 Linux VPS（SSH 直连）

1. 确认目标主机运行主流 Linux（Debian / Ubuntu / Rocky / Alma / CentOS），且云商安全组与本机防火墙（`ufw` / `firewalld`）已放行 **`TCP 11010`** 与 **`UDP 11010`**（切勿开放公网 80/443 或 3389）。
2. 通过本地终端 / SSH 直接连接目标主机，执行 Phase 2 的同一行极短 `curl` 命令：
   - 若为非 `root` 用户登录，将命令末尾的 `bash /tmp/s.sh` 改为 `sudo bash /tmp/s.sh`；
   - 脚本会自动检测网络环境：海外主机自动直连 GitHub 官方源，国内主机自动切换国内加速镜像。

---

## Phase 2：一键标准化部署（全平台通用 400 字节极短命令 · 双源自动回退）

公开脚本双源（内容 100% 一致，第一个打不开自动切下一个）：
1. GitHub：`https://github.com/getcairnos/apps/blob/main/scripts/setup-cairn-relay.sh`
2. 腾讯云 COS 国内自有备选源：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh`
（幂等可重复执行；自动识别国内外下载源；自动配置 TCP BBR、16 MiB UDP 缓冲、`ip_forward=1`、`nf_conntrack_max`、低内存 2 GiB `/swapfile-cairn`、Debian 12 兼容 Fail2Ban 以及每 2 分钟巡检的 Watchdog）。

### 标准部署命令（推荐：白名单模式，云主机零密钥留存）

将 `<your-network-name>` 替换为成蹊 CairnOS 路由器「异地组网」中的真实网络名，`<relay-hostname>` 按地域命名（如 `cairn-relay-sz`、`cairn-relay-gz`、`cairn-relay-sh`）：

```bash
G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh; for U in "$G" https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh "https://gh-proxy.org/$G" "https://cdn.gh-proxy.com/$G"; do curl -fsSL --connect-timeout 5 -m 15 "$U" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && bash /tmp/s.sh --whitelist '<your-network-name>' --hostname 'cairn-relay-sz'
```

- 命令内置 **GitHub Raw → 腾讯云 COS 国内自有源 → `gh-proxy.org` → `cdn.gh-proxy.com`** 四级自动回退（连接超时 5s 自动切下一源）与 `^#!/` Shebang 校验（防止错误页被误执行）。
- **常用可选参数**（追加在 `bash /tmp/s.sh` 末尾）：
  - 单网络私有模式（密钥写入 `0600` 权限环境文件，不暴露在命令行）：`--private-network '<your-network-name>' --private-secret '<your-network-secret>'`
  - 自定义监听端口（如与同机算力节点共存避开 `11010`）：`--port 11020`
  - 额外开启 WebSocket 端口（需同步在防火墙放行对应 TCP 端口）：`--ws-port 11011`
  - 只探测不改系统（演练模式）：`--dry-run`

### 部署后必须核验的 6 项绿灯指标（脚本末尾自动输出）

等待命令输出 `CairnOS EasyTier Private Relay — Health Report` 与 `JSON_REPORT={...}`，逐项核对以下 6 项全部达标：

1. `Service Status`: `active (easytier-relay.service)`
2. `Port 11010 TCP / UDP`: 均为 `true`（若自定义了 `--port`，对应端口 TCP / UDP 均为 `true`）
3. `TCP Congestion`: `bbr`
4. `Swap`: 低内存主机（≤ 2.2 GiB）已自动挂载 2 GiB `/swapfile-cairn`
5. `Fail2Ban`: `active`（Debian 12 自动启用 `backend = systemd`）
6. `Watchdog Timer`: `active (every 2m)`

同时记录脚本输出中的 `CairnOS Peer URIs`：
```text
udp://<SERVER_IP>:11010,tcp://<SERVER_IP>:11010
```

---

## Phase 3：成蹊 CairnOS 路由器接入与双端验收

1. **路由器后台配置（浏览器自动化或引导用户操作）**：
   - 登录成蹊 CairnOS 管理后台 → **「异地组网」**（EasyTier）。
   - **关闭或移除慢速公共中继节点**（避免流量回退到拥堵的公共中转）。
   - 在自定义中继节点（Peers）中填入 Phase 2 输出的 `CairnOS Peer URIs`：
     ```text
     udp://<SERVER_IP>:11010,tcp://<SERVER_IP>:11010
     ```
   - 如遇跨运营商网络分片丢包，可将虚拟网卡 MTU 调至 **1380–1420**（避免默认 1500 分片）。
   - 保存并应用配置，刷新页面确认持久化生效。
2. **以「直连比例 + 延迟 / 丢包」为验收标准（绝不只是“能连上就行”）**：
   - 在路由器或客户端终端执行 `easytier-cli peer`，重点核查：
     - **`cost` 字段**：确认 `p2p`（直连）与 `relay`（中继）的分布比例，统计实际直连比例；
     - **`lat_ms` 与 `loss_rate`**：国内同区中继延迟通常 10–40 ms、丢包率 0%，无频繁断连重连。
3. **成蹊电脑助手双端自动同步与公网实测**：
   - 确认已配对的成蹊电脑助手自动同步新中继地址并切换生效。
   - 使用手机 4G / 5G 热点断开办公 Wi-Fi，实测远程桌面（RDP / VNC / RustDesk / Parsec）及内网设备访问流畅度。
4. **进阶网络与远程视频剪辑最佳实践**：
   - **异地双路由单边公网 IPv6 直连**：两台异地路由器只要**任意一端具备公网 IPv6**，即可大幅提升 EasyTier `cost=p2p` 直连成功率，绕开中继带宽瓶颈，私有中继仅作兜底与信令协调。
   - **Mac 无头远程视频剪辑最佳实践**：Mac 主机（如 Mac mini / Mac Studio）在无物理显示器接入时，系统默认会降级渲染帧率与分辨率；务必插上一枚 **HDMI 虚拟显示器插头（EDID 欺骗器）**，并搭配 **Parsec** 或 **RustDesk** 经 EasyTier 组网直连 / 200M 私有中继访问，即可获得稳定 60fps 低延迟远程剪辑体验。
