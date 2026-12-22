---
name: cairn-relay-ops
description: Agent-agnostic, multi-cloud end-to-end SOP for selecting, provisioning, firewalling, deploying, and verifying CairnOS EasyTier private relay servers, fixed egress VPS gateways, and EasyTier encrypted exit tunnel gradual upgrades (Alibaba Cloud, Tencent Cloud, Huawei Cloud, or any global Linux VPS) using setup.sh / setup-cairn-relay.sh, with dual-path selection (--mode tunnel vs --mode egress), safe --retire-legacy-443, strict payment/compliance redlines, zero-disturb autonomy policy, 3-tier execution fast lanes, and MCP closed-loop verification.
---

# CairnOS 私有中继、出口 VPS 与 EasyTier 隧道闭环运维 Skill（跨 AI 工具 · 多云通用版）

本 Skill 适用于任意具备浏览器自动化或终端执行能力的 AI 编程/办公助手（包括但不限于 Antigravity、Claude Code、WorkBuddy、Cursor、OpenClaw、Codex 等），完整覆盖 **私有中继服部署** 与 **出口 VPS 部署 / EasyTier 隧道灰度升级** 两大场景。按本 SOP 顺序执行：**Phase 0 浏览器接管与登录引导 → Phase 0.5 小白极简开场问询 → Phase 1 云主机选型与规格填报（支付前强制停步）→ 三档提速通道执行（防火墙 + Phase 2 极短一行命令标准化部署）→ Phase 3 成蹊 CairnOS 路由器 MCP 接入与双端验收 → Phase 4 出口 VPS 双路径部署与 EasyTier 隧道灰度升级闭环**。

> **双源地址（GitHub 主源 + 腾讯云 COS 国内自有备选源，第一个打不开自动访问第二个）**：
> - **Skill 文档**：
>   1. GitHub：`https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md`
>   2. 腾讯云 COS 国内备选：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md`
> - **统一总控脚本（支持 `relay` / `egress` / `tunnel` / `all` / `residential-node` / `check`）**：
>   1. GitHub Raw：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`
>   2. 腾讯云 COS 国内备选：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh`
> - **独立中继一键部署脚本**：
>   1. GitHub Raw：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh`
>   2. 腾讯云 COS 国内备选：`https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh`
> - **脚本 SHA-256 指纹校验（免重复通读 937 行源码）**：
>   - `setup-cairn-relay.sh` 官方校验值：`55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338`
>   - AI 下载后可一行校验 `sha256sum /tmp/s.sh`，指纹一致即可直接放行执行，无需耗时重审全文。

---

## 前置检查：路由器 MCP 通道自检与一键接入（MCP 第一 → 严禁点路由器网页）

- **铁律（MCP 第一 → API 第二 → 严禁点路由器网页）**：操作成蹊 CairnOS 路由器（读取组网名称、回填 EasyTier 私有中继地址、关闭公共中转池、查看运行诊断与节点验活）时，**一律优先直接调用已挂载的 MCP 工具**，严禁打开浏览器用图像识别或模拟点击去操作路由器管理后台网页（仅在最终向用户展示结果时可附带白盒回执中的管理页跳页链接）。
- **未挂载 MCP 时的一键接入（10 秒）**：先检测当前会话是否已挂载 `cairn` / `airouter-*` MCP 工具；若尚未挂载，引导用户在路由器 **「AI 管家 → 外部 AI 接入」** 下载并运行一次 WorkBuddy 自动连接器（自动写入 `~/.workbuddy/mcp.json` 与热技能），重启会话后即可全自动直调 MCP。

---

## 安全、支付与合规硬红线（最高优先级，严禁触碰）

1. **绝不替用户点击最终支付 / 扣款按钮**：涉及云厂商下单购买时，AI 完成地域、规格、镜像与协议勾选后，**必须停留在最终下单 / 支付确认页**，向用户清晰汇报地域、配置、镜像与应付金额，由用户本人核对并扫码完成付款。
2. **绝不裸跑 EasyTier 公共转发**：EasyTier 默认会对所有虚拟网开放转发。部署脚本**强制**要求传入 `--whitelist 'YOUR_NETWORK_NAME'`（推荐，云主机零密钥留存）或 `--private-network` + `--private-secret`（`--private-mode true`）；未传访问控制参数或传入 `--whitelist '*'` 时脚本会直接报错退出。
3. **境内节点绝不挂域名开公网网页 / API**：纯 IP 仅跑 EasyTier 中继端口即可；一旦在中继机绑定域名对外提供 Web 页面或公开 API，将触发 ICP 备案与 30 日内公安联网备案义务。
4. **3389 / 22 等管理口严禁直接暴露公网 + 日志留痕**：内网机器的远程桌面（3389）与 SSH（22）严禁直接做公网端口映射，应仅允许通过组网私网网段访问；中继机本机 SSH 配合 Fail2Ban（脚本已自动配置）或安全组来源限制；涉及企业/客户资料的远控场景应开启 MFA 与操作日志留存。
5. **国内业务中继优先部署在境内就近地域**：国内多机管理与远程桌面中继优先选境内云厂商就近地域，降低延迟并避免不必要的跨境绕路。

---

## 零打扰自动执行原则（Zero-Disturb Autonomy Policy · 仅 3 类高风险红线才暂停确认）

> **核心铁律**：整个部署闭环以「最小打扰、端到端自动推进」为第一原则。**严禁**在每一步常规操作前反复弹窗确认或抛出「三选一」选择题拖慢进度。

### 仅以下 3 类高风险红线必须暂停向用户确认

1. **不可逆资产与账单操作**：花钱、付费下单、删除服务器、重装系统（如 `ResetSystem`）等涉及计费或不可逆清除数据的操作，必须停步向用户汇报详情并等待本人确认/操作。
2. **修改路由器核心上网配置（有断网风险）**：修改路由器 LAN / WAN / DHCP / Wi-Fi / 主 DNS 或清空现有防火墙规则等可能中断网络的操作，必须先征得用户确认（仅修改「异地组网」中继地址、关闭公共中转池/热更、填入组网密钥属于业务增量配置，不触碰核心上网链路，无需暂停）。
3. **身份与授权验证**：云平台扫码登录、一次性 MFA 安全核身弹窗、短信验证码，以及需要用户提供的已有密码/密钥。

### 其余常规操作一律自动静默推进（严禁反复三选一打断用户）

- **已登录直通 CloudShell，严禁三选一反问**：浏览器已登录阿里云/腾讯云控制台时，直接按 **Tier 1（阿里云 Tier 1A / 腾讯云 Tier 1B）CloudShell** 自动执行，**严禁**停下来询问用户「网页终端手贴 / SSH / CloudShell」三选一。
- **全链路常规动作静默自动完成**：
  - 自动查询目标实例并放行 **`TCP+UDP 11010`** 防火墙规则；
  - 自动下发中继部署（或同机算力并网）标准化命令并等待 `JSON_REPORT`；
  - 路由器侧自动填入自建 `peer_uris`、**自动关闭公共中转池及自动热更**；
  - 新建组网或需配置私有密钥时，**自动生成高强度随机组网密钥并填入**（严禁为起密码反复打断用户）；
  - 自动执行只读健康巡检与双端验活（`JSON_REPORT` 6 项绿灯 + `easytier-cli peer` 连通与延迟核查）。
- **单行进度播报直奔下一步**：每完成一个阶段，仅输出**一行简洁进度播报**（如 `[Phase 2 完成] 已放行 TCP+UDP 11010 并完成中继部署（BBR/Fail2Ban/Watchdog 全绿），正在自动接入路由器...`），随后直接进入下一阶段，无需等用户回复“继续”。

---

## Phase 0.5：小白极简开场问询（最多 2~3 个大白话问题）

若用户开场未一次性给全信息，**严禁抛出冗长表格或专业术语**，只用大白话一次性问清以下 2~3 个问题（用户已提供的直接跳过）：

1. **用哪家云厂商？**（阿里云 / 腾讯云 / 华为云 / 已有 Linux 服务器，直接发官网网址或名称即可）
2. **服务器买好了吗？你在哪个城市？**（已买好则直接跳过选型进入自动部署；未买则实时读取下单页当前可选地域，**严禁硬编码静态地域表**，自动选离用户最近的一项，仅在最终付款页用 1 句短话向用户一次性确认）
3. **路由器组网网络名是什么？**（优先由 AI 通过已挂载的 MCP 工具 `get_plugin_diagnostics(plugin_id="native-remote-lan")` 或 `manage_remote_lan(action="get_relay_status")` 自动读取，或由用户自行在路由器后台 **「异地组网」** 页面复制网络名）

### 万能 4 行开场提示词模板（客户可直接复制发给任意 AI 工具）

```text
请先读这份 CairnOS 私有中继部署 Skill（第一个打不开就读第二个），并严格按红线帮我部署：
1. https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md
2. https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md
我的情况：云平台=【阿里云/腾讯云/华为云/已有VPS】，状态=【未买/已买】，所在城市=【如深圳】，路由器=【http://cairn.lan 或局域网IP / 组网网络名】。下单选好后停在付款页让我自己付。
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

## Phase 0：浏览器接管与账号登录引导（三级优先级）

> **防呆背景**：客户常在日常 Chrome/Edge 登录云账号，但未装扩展、未开浏览器操控开关或客户端未更新会导致 AI 接管不到页面。进入云控制台前，必须按以下三级优先级对齐浏览器接管方式（已有 VPS 走纯 SSH 时跳过本阶段）。

1. **优先级 1（首选 · 日常浏览器插件直控）**：
   - 先探测当前 AI 工具是否已连接用户日常 Chrome / Edge 的浏览器扩展；已连通则直接接管标签页（免重复登录）。
   - **扩展显示 `未连接` 时的 2 行快速兜底**：提示用户在 AI 工具的 **`设置 → 浏览器`** 中打开「浏览器插件 / 浏览器操控」开关并刷新扩展图标；若用户不想配置或仍未连通，立即降级到下方优先级 2（内置浏览器），不要反复折腾。
2. **优先级 2（标准通用 · AI 内置浏览器 + 提醒侧边栏登录）**：
   - 由 AI 在内置浏览器直接打开目标云平台官方网址：
     - 腾讯云 Lighthouse：`https://cloud.tencent.com/product/lighthouse`
     - 阿里云轻量应用服务器：`https://www.aliyun.com/product/swas`
     - 阿里云 ECS：`https://www.aliyun.com/product/ecs`
     - 华为云 Flexus L：`https://www.huaweicloud.com/product/flexus-l.html`
   - 打开后明确提醒用户：
     > 「我已在内置浏览器中为你打开了云平台页面，**请打开侧边栏查看内置浏览器页面，在里面扫码登录你的云账号，登录完成后告诉我一声**。」
3. **优先级 3（最后兜底 · 电脑控制 / 零接管纯指引）**：
   - 仅当前两者均不可用且已开电脑控制时才使用（同样严格遵守支付前停步红线）；若用户不愿授权浏览器控制，直接切为「人工点击 + AI 提供极短一行命令」辅助模式。

> **【硬指令】严禁留在控制台手点防火墙/命令助手，也严禁弹出三选一询问！** 即使你刚接管的浏览器标签页正停留在阿里云轻量控制台或腾讯云控制台，只要浏览器已登录，**第一步必须直接静默打开 CloudShell 自动推进**（阿里云直接导航到 `https://shell.aliyun.com`，自动复用当前登录态、免扫码；腾讯云点右上角 `工具 → CloudShell`），**严禁**反问用户「网页终端手贴 / SSH / CloudShell」三选一，15 秒用 CLI 一次性搞定防火墙（`TCP+UDP 11010`）和部署。只有当 CloudShell 确实打不开/不可用时，才自动降级到 SSH 或 Tier 3 控制台 WebUI！

---

## Phase 1：多云平台选型与采购规范（支付前强制停步）

### 1.1 云主机选型决策矩阵

| 服务商 / 产品 | 配置与带宽 / 流量 | 参考价格与续费口径 | 适用场景与核心避坑提示 |
| --- | --- | --- | --- |
| **腾讯云 Lighthouse（日常稳妥首选）** | 2核2G / 4M 峰值 / 300GB 月 | **¥99/年**（可同价续费 1 次 = 两年锁价） | 成本可预期，日常 RDP（1–2Mbps，月用 20 小时约 10–20GB）完全够用；选离用户最近的实时可选地域 |
| **阿里云 ECS 经济型 e（长期兜底首选）** | 2核2G / 3M 固定 / **不限流量** | **¥99/年**（长期同价续费） | 长期不涨价且不限流量，打洞失败全量流量压过来也不怕超额账单；适合长期异地备用中继 |
| **阿里云轻量应用服务器 200M（大带宽突发首选）** | 2核2G / **200M 峰值 / 不限流量** | **¥38–68 首年**（新客），到期回原价 | 适合**远程视频剪辑、高帧率远程桌面、大文件突发传输**；手机热点远程桌面流畅拉满 |
| **华为云 Flexus L** | 2核2G / 3M / 400GB 月 | ¥98/年（按官网价续费） | **强制避坑**：必须在控制台网卡设置中手动关闭 **「源/目的地址检查」**，否则隧道能握手但业务转发不通 |
| **任意已有 / 海外 Linux VPS** | 30M~1Gbps | 按需 | 出海团队或已有闲置 Linux 主机；脚本自动识别为 `global` 走 GitHub 直连 |

### 1.2 下单通用动作（所有云厂商一致）
1. **实时读取可选地区（静默选定，不中途停步）**：在购买页读取当前有货地域，自动选择离用户所在城市最近的一项，无需中途停顿确认，直接配齐规格与镜像并在最终付款页一次性向用户确认。
2. **镜像统一选 Debian 12**：切换到「系统镜像」→ 选择纯净 **Debian 12**（原生内核支持 TCP BBR，轻量无冗余包）。
3. **核对价格并强制停步**：确认规格、带宽、流量上限与结算价后勾选协议，**停留在下单 / 支付确认页**，汇报配置与金额，等待用户本人付款完成并确认实例进入 `运行中`。

---

## 三档提速通道选择（强制优先级：CloudShell 15s 极速 > SSH > 网页点点点）

> **【硬指令】严禁留在控制台手点防火墙/命令助手，也严禁弹出三选一询问！** 即使你刚接管的浏览器标签页正停留在阿里云轻量控制台或腾讯云控制台，只要浏览器已登录，**第一步必须直接静默打开 CloudShell 自动推进**（阿里云直接导航到 `https://shell.aliyun.com`，自动复用当前登录态、免扫码；腾讯云点右上角 `工具 → CloudShell`），**严禁**反问用户「网页终端手贴 / SSH / CloudShell」三选一，15 秒用 CLI 一次性搞定防火墙（`TCP+UDP 11010`）和部署。只有当 CloudShell 确实打不开/不可用时，才自动降级到 SSH 或 Tier 3 控制台 WebUI！

实例就绪后（或用户已买好服务器），**严格按以下三档顺序选择防火墙放行与脚本执行通道**，彻底告别低效的控制台逐页点击：

### Tier 1（首选 · 15 秒极速通道）：CloudShell 零 AK/SK 一键编排（阿里云 / 腾讯云优先）

> **核心优势**：直接复用浏览器已有登录态，**无需用户创建或粘贴任何 AK/SK**，一条会话内同时完成「查实例 → 放行 TCP+UDP 11010 防火墙 → 云助手/TAT 远程执行 `setup-cairn-relay.sh` → 拉回 `JSON_REPORT`」。

#### 通道 1A：阿里云 CloudShell（实机已验证 · 零 MFA）

1. **直达地址（零询问静默自动推进）**：在已登录阿里云的浏览器直接导航到 `https://shell.aliyun.com`（自动鉴权、零 AK/SK、零 MFA，约 10–15 秒就绪），**不要停下来问用户选哪种执行方式**，就绪后直接依次自动执行查实例、放行防火墙与部署命令，完成后单行播报进度并直奔 Phase 3。
2. **终端交互与防误点避坑（必读）**：
   - **挂载存储空间（按量付费 NAS）弹窗防误点双保险**：首次打开阿里云 CloudShell 时若弹出「挂载存储空间（按量付费 NAS）」弹窗，**严禁点击蓝色「创建并绑定」或「立即开通」**；若界面可直接点击灰色「暂不创建」或右上角 `×`（0 费用拒绝付费），AI 直接点掉继续；若因协议勾选等原因需暂停请用户操作，AI **必须明确告知用户“不要点蓝色付费按钮，请点灰色「暂不创建」”**（通用规则：凡云控制台非必选付费弹窗暂停时，均须指明禁点哪个付费按钮 + 应点哪个免费/取消按钮）。
   - **严禁开启 `ALIBABA_CLOUD_CLI_AI_MODE=1`**：实测开启该环境变量会污染 `aliyun` CLI 返回的 JSON 结构，导致 `jq` / `python3` 解析失败，**严禁设置或导出 `ALIBABA_CLOUD_CLI_AI_MODE=1`**。
   - **严禁肉眼抄写 32 位 ID 与反斜杠正则（统一用 `jq -r` 或 `python3 -c`）**：**严禁靠截屏肉眼抄写 32 位 `InstanceId` / `CommandId` / `InvokeId`**，也**严禁使用 `grep -oP` 或带反斜杠 `\` 的复杂正则**（CloudShell 网页终端会吞掉反斜杠导致提取为空）；统一使用预装的 **`jq -r`**（如 `IID=$(aliyun swas-open ListInstances --region "$REGION" --RegionId "$REGION" | jq -r '.Instances[0].InstanceId')`）或 `python3 -c` 自动提取变量串联。
   - **CloudShell 只打 1~2 枪瞬切本地真 SSH（防吞回车）**：当本机已有 SSH 客户端时，**严禁在 CloudShell 里来回 20 次等截屏**——在 1 条命令内直接完成 `jq -r` 取 `$IID` → 放行防火墙端口 → `RunCommand` 注入本机公钥（注意：网页终端偶发吞掉一次回车，输入后若未执行补敲一次回车），30 秒内切回本地真 SSH 执行后续全部部署与验活，彻底摆脱 Canvas OCR 与 1 小时会话超时。
   - **固化阿里云轻量 `swas-open` 6 个实测精确 API（严禁 AI 现猜或跑 `--help`）**：
     - `ListInstances`（查实例）
     - `CreateFirewallRule`（放行防火墙）
     - `ListFirewallRules --InstanceId "$IID"`（单数，查已有防火墙规则）
     - `DeleteFirewallRule --InstanceId "$IID" --RuleId "$RID"`（单数，删防火墙规则）
     - `RunCommand`（一步到位执行命令，勿拆 `CreateCommand` + `InvokeCommand`）
     - `DescribeInvocationResult`（查执行结果）
   - CloudShell 终端位于同源 `./term` iframe 内，采用 xterm.js Canvas 渲染（`.xterm-rows` DOM 无文本 → **必须通过单张清晰截图读取终端输出**，因此务必保持打印输出简短精炼）。
   - 页面右上角默认地域为上海，**所有 `aliyun` 命令必须同时显式传入 `--region YOUR_REGION_ID --RegionId YOUR_REGION_ID`**（例如 `cn-shenzhen`、`cn-hangzhou`、`cn-beijing`）。
   - 执行安装脚本时**务必将冗长安装日志重定向到 `/tmp/cairn-setup.log 2>&1`**，仅打印单行 `JSON_REPORT`（约 220–280 字节；失败时仅打最后 15 行错误），避免触发云助手 24 KB API 截断或 WebUI ~400 字符弹窗截断。
3. **阿里云轻量应用服务器（`aliyun swas-open` 已验证命令）**：
   > **提示**：执行前请先将命令中的 `YOUR_REGION_ID`、`YOUR_NETWORK_NAME`、`YOUR_HOSTNAME` 替换为用户提供的实际值（`YOUR_*` 均为纯大写占位符；单台实例时自动用 `$IID` 变量提取，**严禁肉眼抄写 32 位 ID**）。
   ```bash
   set +H                         # 关闭交互式 Bash 历史扩展，防止 CMD 内的 '!/' 触发 event not found
   # 严禁开启 ALIBABA_CLOUD_CLI_AI_MODE=1（实测会污染 aliyun CLI 返回的 JSON 结构导致解析失败）
   REGION="YOUR_REGION_ID"        # 替换为实际地域 ID，例如 cn-shenzhen
   NET_NAME="YOUR_NETWORK_NAME"   # 替换为真实组网网络名
   RELAY_HOST="YOUR_HOSTNAME"     # 按地域命名，例如 cairn-relay-sz

   # 1. 自动提取轻量实例 ID（统一使用 jq -r，严禁 grep -oP / 反斜杠正则或肉眼抄写 32 位 ID）
   IID=$(aliyun swas-open ListInstances --region "$REGION" --RegionId "$REGION" | jq -r '.Instances[0].InstanceId')
   echo "IID=$IID"

   # 2. 1 次调用同时放行 TCP+UDP 11010（参数名是 --Port，不是 --PortRange；单端口必须写 "11010"，严禁写 "11010/11010"，否则 SWAS 返回 InvalidPort.ValueNotSupported）
   aliyun swas-open CreateFirewallRule \
     --region "$REGION" --RegionId "$REGION" \
     --InstanceId "$IID" \
     --RuleProtocol "TCP+UDP" --Port "11010" \
     --Remark "CairnOS EasyTier Relay"
   # 按需查询 / 删除防火墙规则（均为单数参数）：
   # aliyun swas-open ListFirewallRules --region "$REGION" --RegionId "$REGION" --InstanceId "$IID"
   # aliyun swas-open DeleteFirewallRule --region "$REGION" --RegionId "$REGION" --InstanceId "$IID" --RuleId "$RID"

   # 3. 通过 RunCommand 一步到位执行（勿拆 CreateCommand+InvokeCommand；本机有 SSH 时建议此处直接注入本机公钥并 30 秒内切本地真 SSH 执行后续部署与验活）
   CMD="G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh; for U in \"\$G\" https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh \"https://gh-proxy.org/\$G\" \"https://cdn.gh-proxy.com/\$G\"; do curl -fsSL --connect-timeout 5 -m 15 \"\$U\" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && bash /tmp/s.sh --whitelist '${NET_NAME}' --hostname '${RELAY_HOST}' > /tmp/cairn-setup.log 2>&1; RC=\$?; grep -E '^JSON_REPORT=' /tmp/cairn-setup.log || tail -n 15 /tmp/cairn-setup.log; exit \$RC"
   INVOKE_ID=$(aliyun swas-open RunCommand \
     --region "$REGION" --RegionId "$REGION" \
     --InstanceId "$IID" \
     --Name "cairn-relay-setup" --Type RunShellScript \
     --Timeout 300 --WorkingDir /root \
     --CommandContent "$CMD" \
     | jq -r '.InvokeId')
   echo "INVOKE_ID=$INVOKE_ID"

   # 4. 轮询结果（自动兼容 Base64 与纯文本 Output）
   aliyun swas-open DescribeInvocationResult \
     --region "$REGION" --RegionId "$REGION" \
     --InstanceId "$IID" --InvokeId "$INVOKE_ID" \
     | python3 -c '
   import sys, json, base64
   r = json.load(sys.stdin)["InvocationResult"]
   o = r.get("Output", "")
   print("Status:", r.get("InvocationStatus"))
   try:
       d = base64.b64decode(o, validate=True).decode("utf-8")
       print(d if "JSON_REPORT=" in d or "CairnOS" in d else o)
   except Exception:
       print(o)
   '
   ```
4. **阿里云 ECS 等价命令（`aliyun ecs`）**：
   - 查实例与安全组：`aliyun ecs DescribeInstances --region "$REGION" --RegionId "$REGION"`
   - 放行防火墙（TCP 与 UDP 各 1 条）：
     ```bash
     aliyun ecs AuthorizeSecurityGroup --region "$REGION" --RegionId "$REGION" --SecurityGroupId "$SG_ID" --IpProtocol tcp --PortRange 11010/11010 --SourceCidrIp 0.0.0.0/0 --Description "CairnOS EasyTier Relay TCP"
     aliyun ecs AuthorizeSecurityGroup --region "$REGION" --RegionId "$REGION" --SecurityGroupId "$SG_ID" --IpProtocol udp --PortRange 11010/11010 --SourceCidrIp 0.0.0.0/0 --Description "CairnOS EasyTier Relay UDP"
     ```
   - 远程执行与查结果（注意 `--InstanceId.1` 与 `--ContentEncoding PlainText`）：
     ```bash
     INVOKE_ID=$(aliyun ecs RunCommand --region "$REGION" --RegionId "$REGION" --InstanceId.1 "$INST_ID" --Name "cairn-relay-setup" --Type RunShellScript --Timeout 300 --WorkingDir /root --CommandContent "$CMD" | python3 -c 'import sys,json; print(json.load(sys.stdin)["InvokeId"])')
     aliyun ecs DescribeInvocationResults --region "$REGION" --RegionId "$REGION" --InvokeId "$INVOKE_ID" --ContentEncoding PlainText
     ```

#### 通道 1B：腾讯云 CloudShell（实机已验证 · 避开 `tccli` 损坏坑）

1. **正确入口（关键 URL 避坑）**：
   - **严禁直接访问 `https://console.cloud.tencent.com/cloudshell`**（该地址返回 **404**）！
   - 正确路径：先打开 `https://console.cloud.tencent.com/` → 鼠标悬停顶部导航栏 **`工具`** → 点击 **`CloudShell`**，会在页面底部弹出约 260px 高的终端抽屉（可点右上角最大化图标展开）。
2. **一次性 MFA 门禁（唯一暂停点）**：
   - 即使控制台已登录，首次打开 CloudShell 仍会弹出一次性 **「身份验证」** 弹窗（微信扫码 / 安全手机 / 人脸核身）。此时按高风险红线 3 **暂停操作并请用户扫码验证一次**；验证通过后，后续查实例、放行防火墙与 TAT 部署全部自动静默完成，不再打断用户。
3. **终端渲染与 `tccli` 损坏避坑（核心铁律）**：
   - 终端同样采用 xterm.js Canvas（`.xterm-rows` 为 0 → 通过单张截图读取输出）。
   - **实机已验证致命坑**：腾讯云 CloudShell 预装的 `tccli`（`3.0.961.1`）与预装的 `tencentcloud-sdk-python`（`3.0.1429`）不兼容，执行直接报错 `module 'tccli.options_define' has no attribute 'RequestClient'` 且**退出码仍返回 `0`**！
   - **零安装标准解法（强制首选）**：**不要默认依赖 `tccli`**，直接使用 **`python3` + 预装的 `tencentcloud-sdk-python`**，自动读取 CloudShell 注入的环境变量 `TENCENTCLOUD_SECRET_ID`、`TENCENTCLOUD_SECRET_KEY`、`TENCENTCLOUD_TOKEN`（仅当确需 CLI 时才可选 `pip install -U tccli` 兜底）。
4. **腾讯云 Lighthouse + TAT 完整零安装 Python 编排（实机语法已校验）**：
   > **提示**：执行前请将代码中的 `YOUR_REGION_ID`、`YOUR_NETWORK_NAME`、`YOUR_HOSTNAME` 替换为用户提供的实际值。
   ```bash
   python3 - <<'PY'
   import base64, json, os, time
   from tencentcloud.common import credential
   from tencentcloud.lighthouse.v20200324 import lighthouse_client, models as lh_models
   from tencentcloud.tat.v20201028 import tat_client, models as tat_models

   REGION = "YOUR_REGION_ID"        # 替换为实际地域（如 ap-guangzhou / ap-shanghai / ap-beijing）
   NET_NAME = "YOUR_NETWORK_NAME"   # 替换为真实组网网络名
   RELAY_HOST = "YOUR_HOSTNAME"     # 按地域命名（如 cairn-relay-gz）

   cred = credential.Credential(
       os.environ["TENCENTCLOUD_SECRET_ID"],
       os.environ["TENCENTCLOUD_SECRET_KEY"],
       os.environ.get("TENCENTCLOUD_TOKEN"),
   )

   # 1. 查询轻量实例（单台时直接自动选中，无需翻页找 IP）
   lh = lighthouse_client.LighthouseClient(cred, REGION)
   insts = json.loads(lh.DescribeInstances(lh_models.DescribeInstancesRequest()).to_json_string()).get("InstanceSet", [])
   for i in insts:
       print("INST:", i["InstanceId"], i.get("InstanceName"), i.get("PublicAddresses", []))
   INSTANCE_ID = insts[0]["InstanceId"]  # 多台时改为目标实例 ID

   # 2. 1 次调用批量放行 TCP+UDP 11010
   fw_req = lh_models.CreateFirewallRulesRequest()
   fw_req.from_json_string(json.dumps({
       "InstanceId": INSTANCE_ID,
       "FirewallRules": [
           {"Protocol": "TCP", "Port": "11010", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "CairnOS EasyTier Relay TCP"},
           {"Protocol": "UDP", "Port": "11010", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "CairnOS EasyTier Relay UDP"},
       ],
   }))
   lh.CreateFirewallRules(fw_req)

   # 3. 通过 TAT 执行部署脚本（Base64 编码 + 日志重定向仅打 JSON_REPORT，防 24KB/400 字符截断）
   cmd = (
       "G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh; "
       "for U in \"$G\" https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh "
       "\"https://gh-proxy.org/$G\" \"https://cdn.gh-proxy.com/$G\"; do "
       "curl -fsSL --connect-timeout 5 -m 15 \"$U\" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && "
       f"bash /tmp/s.sh --whitelist '{NET_NAME}' --hostname '{RELAY_HOST}' > /tmp/cairn-setup.log 2>&1; "
       "RC=$?; grep -E '^JSON_REPORT=' /tmp/cairn-setup.log || tail -n 15 /tmp/cairn-setup.log; exit $RC"
   )
   tat = tat_client.TatClient(cred, REGION)
   run_req = tat_models.RunCommandRequest()
   run_req.from_json_string(json.dumps({
       "Content": base64.b64encode(cmd.encode()).decode(),
       "InstanceIds": [INSTANCE_ID],
       "CommandName": "cairn-relay-setup",
       "CommandType": "SHELL",
       "WorkingDirectory": "/root",
       "Timeout": 300,
   }))
   inv_id = json.loads(tat.RunCommand(run_req).to_json_string())["InvocationId"]
   print("InvocationId:", inv_id)

   # 4. 轮询 TAT 执行结果（HideOutput=False 并解码 Base64 Output）
   for _ in range(36):
       time.sleep(5)
       t_req = tat_models.DescribeInvocationTasksRequest()
       t_req.from_json_string(json.dumps({
           "Filters": [{"Name": "invocation-id", "Values": [inv_id]}],
           "HideOutput": False,
       }))
       tasks = json.loads(tat.DescribeInvocationTasks(t_req).to_json_string()).get("InvocationTaskSet", [])
       if tasks and tasks[0]["TaskStatus"] not in ("PENDING", "DELIVERING", "RUNNING"):
           out_b64 = tasks[0].get("TaskResult", {}).get("Output", "")
           print("TaskStatus:", tasks[0]["TaskStatus"])
           print(base64.b64decode(out_b64).decode("utf-8", "replace"))
           break
   PY
   ```
   - **腾讯云 CVM 对应模块**：若实例为 CVM 而非 Lighthouse，查实例改用 `tencentcloud.cvm.v20170312`（`DescribeInstances`），放行安全组改用 `tencentcloud.vpc.v20170312`（`CreateSecurityGroupPolicies`），远程执行依然直接复用上述 `tat_client` 代码。

---

### Tier 2（次选 · 20–30 秒极速通道）：SSH 直连

适用于用户已提供公网 IP + `root` 凭据（或密钥）以及海外 Linux VPS：
1. 确认云商安全组与本机防火墙（`ufw` / `firewalld`）已放行 **`TCP 11010`** 与 **`UDP 11010`**（切勿开放公网 80/443 或 3389）。
2. 直接通过 SSH 执行 Phase 2 的 400 字节一行命令（非 `root` 用户将 `bash /tmp/s.sh` 改为 `sudo bash /tmp/s.sh`）。

---

### Tier 3（兜底 · 2–4 分钟）：浏览器控制台 UI 操作

适用于华为云（或其他无 CloudShell / 无法走 Tier 1/2 的云平台）：

- **三项 UI 防低效铁律（强制遵守）**：
  1. **宽视口优先（Wide-Viewport First）**：若发现控制台表格列或按钮被截断，先最大化/拉宽浏览器窗口再操作，严禁在窄分屏窗口里反复横向滚动截屏。
  2. **DOM 文本优先（DOM Text First）**：优先读取页面 `innerText` / DOM 快照定位元素与文案，减少无意义截屏（仅 xterm.js Canvas 终端如 CloudShell 例外，必须截屏读取）。
  3. **禁止为找公网 IP 反复滚屏**：若目标地域只有 1 台实例，直接进入防火墙放行与脚本执行，无需为了核对公网 IP 反复滚动列表——`setup-cairn-relay.sh` 末尾的 `JSON_REPORT` 会自动回报 `public_ip`。
- **各云平台控制台特有避坑**：
  - **阿里云轻量防火墙**：点 **`+ 新增规则`** 添加第 2 行（UDP 11010）时，「源 IP / 限制来源」输入框**不会自动带入 `0.0.0.0/0`**，必须手动补填，否则底部「确定」按钮灰显禁用。
  - **阿里云命令助手（Monaco 编辑器 + 400 字符截断避坑）**：
    - 许多云控制台脚本编辑器默认预填了 `#!/bin/bash\n`，粘贴/输入命令前**务必先 `Ctrl+A` → `Backspace/Delete` 清空编辑器**，防止残留字符拼接到命令末尾（如 `'cairn-relay-sz'#!/bin/bash`）。
    - **严禁粘贴完整脚本或 12 KB+ 超长 Base64**（会静默截断或破坏 `EOF` 缩进），且命令助手 WebUI 结果弹窗仅展示前 **~400 字符** stdout——必须直接执行 Phase 2 中已自带 `> /tmp/cairn-setup.log 2>&1; RC=$?; grep -E '^JSON_REPORT=' /tmp/cairn-setup.log || tail -n 15 /tmp/cairn-setup.log; exit $RC` 重定向的极短单行命令，让 stdout 仅输出约 250 字符的 `JSON_REPORT`，一步验收免二次下发命令。
    - **阿里云 `ResetSystem` 云端历史残留提示**：阿里云轻量 `ResetSystem` 重装系统会彻底清空磁盘，但**不会清空云端「命令助手」的历史执行记录**；看到旧记录不要误判为非纯净系统，直接按用户要求执行幂等部署即可。
  - **华为云 Flexus L 必做避坑**：放行 TCP/UDP `11010` 后，必须进入关联 ECS 的 **「网卡」** 详情页手动**关闭「源/目的地址检查」**（Source/Destination Check），否则隧道能握手但跨机业务转发会被云底层丢弃！

---

## Phase 2：一键标准化部署（全平台通用极短命令 · 四级自动回退）

- **官方脚本 SHA-256 指纹**：`55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338`
- **脚本能力**：幂等可重复执行；自动识别国内外下载源；自动配置 TCP BBR、16 MiB UDP 缓冲、`ip_forward=1`、`nf_conntrack_max`、低内存（≤ 2.2 GiB）自动创建 2 GiB `/swapfile-cairn`、Debian 12 兼容 Fail2Ban 以及每 2 分钟巡检的 Watchdog。

### 标准部署命令（推荐：白名单模式，云主机零密钥留存）

> **提示**：执行前务必将命令中的 `YOUR_NETWORK_NAME`、`YOUR_HOSTNAME`（以及下文可选参数中的 `YOUR_*`）替换为用户提供的实际值（`YOUR_NETWORK_NAME` 为成蹊 CairnOS 路由器「异地组网」中的真实网络名，`YOUR_HOSTNAME` 按地域命名，如 `cairn-relay-sz`、`cairn-relay-gz`、`cairn-relay-sh`）：

```bash
G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-cairn-relay.sh; for U in "$G" https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/setup-cairn-relay.sh "https://gh-proxy.org/$G" "https://cdn.gh-proxy.com/$G"; do curl -fsSL --connect-timeout 5 -m 15 "$U" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && bash /tmp/s.sh --whitelist 'YOUR_NETWORK_NAME' --hostname 'YOUR_HOSTNAME' > /tmp/cairn-setup.log 2>&1; RC=$?; grep -E '^JSON_REPORT=' /tmp/cairn-setup.log || tail -n 15 /tmp/cairn-setup.log; exit $RC
```

- 命令内置 **GitHub Raw → 腾讯云 COS 国内自有源 → `gh-proxy.org` → `cdn.gh-proxy.com`** 四级自动回退（连接超时 5s 自动切下一源）、`^#!/` Shebang 校验（防止错误页被误执行），以及 **日志重定向防截断**（完整日志落盘 `/tmp/cairn-setup.log`，stdout 仅输出约 250 字符的 `JSON_REPORT`，兼容命令助手 WebUI ~400 字符弹窗上限与云 API 24 KB 上限；非 `root` 账号执行时将 `bash /tmp/s.sh` 改为 `sudo bash /tmp/s.sh`）。
- **常用可选参数**（追加在 `bash /tmp/s.sh` 末尾，与脚本源码 100% 一致）：
  - 单网络私有模式（密钥写入 `0600` 权限 `/etc/cairn-relay/easytier.env`，不暴露在命令行；若为新建网络，AI 自动生成高强度随机密钥并同步填入路由器，无需向用户索要）：`--private-network 'YOUR_NETWORK_NAME' --private-secret 'YOUR_NETWORK_SECRET'`
  - 自定义监听端口（如与同机算力节点共存避开 `11010`）：`--port 11020`
  - 额外开启 WebSocket 端口（需同步在防火墙放行对应 TCP 端口）：`--ws-port 11011`
  - 自定义本地 RPC 端口（默认 `15898`）：`--rpc-port 15898`
  - 外网中继带宽上限（字节/秒）：`--bps-limit YOUR_BPS_LIMIT`
  - 指定 EasyTier 版本（默认 `2.6.4`）或镜像区域（默认 `auto`）：`--version 2.6.4 --region auto`
  - 只探测不改系统（演练模式）：`--dry-run`

### 部署后必须核验的 6 项绿灯指标（来自 `JSON_REPORT` / Health Report）

等待命令输出 `JSON_REPORT={"public_ip":...,"tcp_listen":true,"udp_listen":true,"service":"active","tcp_cc":"bbr","fail2ban":"active","watchdog":"active","peer_uris":"udp://...:11010,tcp://...:11010"}`，逐项核对以下 6 项全部达标：

1. `service`: `active`（`easytier-relay.service`）
2. `tcp_listen` / `udp_listen`: 均为 `true`
3. `tcp_cc`: `bbr`
4. `Swap`: 低内存主机（≤ 2.2 GiB）已自动挂载 2 GiB `/swapfile-cairn`
5. `fail2ban`: `active`（Debian 12 自动启用 `backend = systemd`）
6. `watchdog`: `active`（每 2 分钟巡检自愈）

同时记录输出中的 `peer_uris`（将 `YOUR_SERVER_IP` 替换为 `JSON_REPORT` 返回的实际 `public_ip`）：
```text
udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010
```

> **阶段推进**：6 项绿灯全部通过后，仅输出一行简洁进度播报，立即自动进入 Phase 3，无需停顿等待用户确认。

---

## Phase 3：成蹊 CairnOS 路由器接入与双端验收（MCP 确定性闭环 · 严禁点路由器网页）

1. **路由器侧配置（确定性 MCP 闭环，绝不打开浏览器模拟点击路由器网页，绝不触碰核心上网设置）**：
   - **快捷方式（推荐 1 步）**：直接调用 `manage_remote_lan(action="configure_relay", peer_uri="udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010", auto_public_relay=false, network_secret="YOUR_GENERATED_OR_EXISTING_SECRET", mtu=1380, auto_restart=true)`（内部自动委托 `native-remote-lan` 写入并热重启，凭据单向写入不回显，自动保留变更前快照与白盒回执）。
   - **标准插件 3 步闭环（等价）**：
     1. 调用 `get_plugin_config_schema(plugin_id="native-remote-lan")` 核对字段契约与当前脱敏配置；
     2. 调用 `configure_plugin(plugin_id="native-remote-lan", config={"peer_uri": "udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010", "auto_public_relay": false, "network_secret": "YOUR_SECRET", "mtu": 1380}, auto_restart=true)`（若为新建组网或需配置私有密钥，自动生成高强度随机密钥填入，严禁为起密码打断用户；跨运营商分片丢包可将 MTU 设为 `1380–1420`）；
     3. 调用 `get_plugin_diagnostics(plugin_id="native-remote-lan")` 或 `manage_remote_lan(action="get_relay_status")` 核验配置与运行状态（**红线核对**：全程仅改「异地组网」插件配置，**绝不触碰** LAN / WAN / DHCP / Wi-Fi / 主 DNS 或清空防火墙规则，无断网风险，无需中途暂停确认）。
2. **只读健康巡检与「直连比例 + 延迟 / 丢包」自动验收（绝不只是“能连上就行”）**：
   - 直接调用 `run_plugin_action(plugin_id="native-remote-lan", action_id="scan_peers")` 与 `get_plugin_diagnostics(plugin_id="native-remote-lan")`（或服务器侧 `easytier-cli peer`），重点核查：
     - **`cost` 字段**：确认 `p2p`（直连）与 `relay`（中继）的分布比例，统计实际直连比例；
     - **`lat_ms` 与 `loss_rate`**：国内同区中继延迟通常 10–40 ms、丢包率 0%，无频繁断连重连。
   - 全部绿灯后输出最终完工汇总（可附带白盒回执中的跳页链接与 `snapshot_id` 便于用户随时查看或撤回）。
3. **成蹊电脑助手双端自动同步与公网实测（不阻塞交付）**：
   - 确认已配对的成蹊电脑助手自动同步新中继地址并切换生效。
   - 完工汇报中提示用户可按需用手机 4G / 5G 热点断开办公 Wi-Fi，实测远程桌面（RDP / VNC / RustDesk / Parsec）及内网设备访问流畅度。
4. **进阶网络与远程视频剪辑最佳实践**：
   - **异地双路由单边公网 IPv6 直连**：两台异地路由器只要**任意一端具备公网 IPv6**，即可大幅提升 EasyTier `cost=p2p` 直连成功率，绕开中继带宽瓶颈，私有中继仅作兜底与信令协调。
   - **Mac 无头远程视频剪辑最佳实践**：Mac 主机（如 Mac mini / Mac Studio）在无物理显示器接入时，系统默认会降级渲染帧率与分辨率；务必插上一枚 **HDMI 虚拟显示器插头（EDID 欺骗器）**，并搭配 **Parsec** 或 **RustDesk** 经 EasyTier 组网直连 / 200M 私有中继访问，即可获得稳定 60fps 低延迟远程剪辑体验。

---

## Phase 4：出口 VPS 双路径部署与 EasyTier 隧道灰度升级闭环

> **核心原则（不强迫二选一 · 固定落地 IP 绝不随意变更）**：两类真实用户网络条件必须无缝兼容；严禁为了提速随意更换最终固定落地出口 IP 或拆散关联域名分流。

### 4.1 双路径选型决策表

| 用户现有条件 | 推荐模式 | 核心特性与适用理由 |
| --- | --- | --- |
| **直连场景（无前置加速通道的新手）** | **`--mode tunnel`**（EasyTier 私有加密隧道出口） | KCP/UDP + `--enable-exit-node` + `--compression none` + 内核 BBR + 最小化防火墙放行 `11010` TCP+UDP；配合运营商匹配线路直连更稳更快 |
| **前置中转场景（已有前置中转 / 海外加速通道的进阶用户）** | **`--mode egress`**（标准 443 HTTPS 固定出口网关） | 免 Docker 原生 Nginx TLS 443 + 回环 Squid + DER 证书固定，可直接挂载现有前置中转加速而无需额外购买中继机，同时保持最终落地 IP 100% 不变 |
| **共存与灰度升级（已有 443 出口想平滑试跑隧道）** | 先跑 `--mode tunnel` 共存测速，达标后再按需追加 `--retire-legacy-443` | 仅当 `cairn-tunnel.service` `active` 且本地/隧道自检通过后，才安全停用 CairnOS 托管的旧 443 `nginx` / `squid`（带 `retired_legacy_443` 报告字段；绝不误杀第三方 443 服务） |

### 4.2 出口 VPS 部署与同 IP 原地灰度升级 6 步标准 SOP

1. **读路由器 `cairn` MCP 现有绑定（严禁点路由器网页）**：
   - 调用 `get_network_topology_and_transit`、`list_proxies` 与 `list_devices`，记录当前目标固定出口槽位的 `slot.ID`、落地 IP、已绑定设备列表与前置中转配置。
2. **VPS 执行 1 行 `setup.sh` 并读取脱敏 `JSON_REPORT`（凭据零明文）**：
   - **直连隧道路径（`--mode tunnel`）**：
     ```bash
     curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | sudo bash -s -- --mode tunnel --network-name 'YOUR_NETWORK_NAME' --network-secret 'YOUR_NETWORK_SECRET'
     ```
     - 若需经指定中继互联，追加 `--peers 'udp://YOUR_RELAY_IP:11010'`；密钥自动写入 `0600` 权限 `/etc/cairn-tunnel/easytier.env`（绝不暴露在命令行、stdout 或日志）。
   - **前置中转路径（`--mode egress`）**：
     ```bash
     curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | sudo bash -s -- --mode egress
     ```
   - 仅核对单行脱敏 `JSON_REPORT`（确认 `ok=true`、`diag_code`、`env_fingerprint`、`tunnel.ok` 或 `egress.ok`；失败时按 `error_code` / `error_hint` 排障）。
3. **路由器 `cairn` MCP 同 IP 原地无感升级**：
   - 通过 `cairn` MCP 原地更新同一出口槽位的传输通道（**严格保留原 `slot.ID` 与所有已绑定设备映射，严禁更换最终落地 IP，严禁拆散关联域名分流**）。
4. **测速验活与升级前后对比**：
   - 调用 `test_proxies` / `test_transit_node` / `verify_proxy_suitability` 核验延迟、丢包与连通性，并与升级前基线对比确认达标。
5. **汇报 `WhiteBoxActionReceipt` 与 `snapshot_id`**：
   - 向用户输出清晰的白盒变更回执（菜单路径、变更前后状态、跳页定位）以及变更前 `snapshot_id`（便于随时一键撤回修改）。
6. **达标后按需安全停用旧 443（`--retire-legacy-443`）**：
   - 仅当新 EasyTier 隧道自检与路由器实测全部达标、且用户确认无需继续保留 443 共存时，在 VPS 执行：
     ```bash
     curl -fsSL https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh | sudo bash -s -- --mode tunnel --network-name 'YOUR_NETWORK_NAME' --network-secret 'YOUR_NETWORK_SECRET' --retire-legacy-443
     ```
   - 核对 `JSON_REPORT` 中 `ok=true` 且 `retired_legacy_443=true`（若主机上 443 为非 CairnOS 托管的第三方服务，脚本会自动跳过保护并回报 `retired_legacy_443=false`）。
