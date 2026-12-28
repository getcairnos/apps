---
name: cairn-relay-ops
description: Agent-agnostic, multi-cloud end-to-end SOP for selecting, provisioning, firewalling, deploying, and verifying CairnOS EasyTier private relay servers on domestic Linux cloud instances (Alibaba Cloud, Tencent Cloud, Huawei Cloud, or any self-hosted Linux server) using setup.sh / setup-relay.sh, with strict payment/compliance redlines, zero-disturb autonomy policy, 3-tier execution fast lanes, and MCP closed-loop verification.
---

# CairnOS 私有组网中继闭环运维 Skill（跨 AI 工具 · 多云通用版）

本 Skill 适用于任意具备浏览器自动化或终端执行能力的 AI 编程/办公助手（包括但不限于 Antigravity、WorkBuddy、Cursor、OpenClaw 等），完整覆盖 **企业/家庭内网互联私有中继服部署与双端验收**。按本 SOP 顺序执行：**Phase 0 浏览器接管与登录引导 → Phase 0.5 小白极简开场问询 → Phase 1 云主机选型与规格填报（支付前强制停步）→ 三档提速通道执行（防火墙 + Phase 2 极短一行命令标准化部署）→ Phase 3 成蹊 CairnOS 路由器 MCP 接入与双端验收**。

> **双源地址（GitHub 主源 + 腾讯云 COS / R2 备选源，第一个打不开自动访问下一个）**：
> - **Skill 文档**：
>   1. GitHub：`https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md`
>   2. 腾讯云 COS 国内源：`https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md`
> - **统一总控脚本（支持 `relay` / `compute` / `check`）**：
>   1. GitHub Raw：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`
>   2. 腾讯云 COS 国内源：`https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh`
>   3. R2 备选源：`https://dl.cairnos.net/setup.sh`
> - **独立中继一键部署脚本**：
>   1. GitHub Raw：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh`
>   2. 腾讯云 COS 国内源：`https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts/setup-relay.sh`
> - **脚本 SHA-256 指纹校验（免重复通读源码）**：
>   - `setup-relay.sh`（及兼容副本 `setup-cairn-relay.sh`）官方校验值：`9377a9c89801eb3f0400cba343ad26f25928aeca6abfbb1607f94f6c7987b0fc`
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
5. **国内业务中继部署在境内就近地域**：国内多机管理与远程桌面中继选择境内云厂商就近地域，降低延迟并保持内网传输稳定。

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
  - 自动下发中继部署标准化命令并等待 `JSON_REPORT`；
  - 路由器侧自动填入自建 `peer_uris`、**自动关闭公共中转池及自动热更**；
  - 新建组网或需配置私有密钥时，**自动生成高强度随机组网密钥并填入**（严禁为起密码反复打断用户）；
  - 自动执行只读健康巡检与双端验活（`JSON_REPORT` 6 项绿灯 + `easytier-cli peer` 连通与延迟核查）。
- **单行进度播报直奔下一步**：每完成一个阶段，仅输出**一行简洁进度播报**，随后直接进入下一阶段，无需等用户回复“继续”。

---

## Phase 0.5：小白极简开场问询（最多 2~3 个大白话问题）

若用户开场未一次性给全信息，**严禁抛出冗长表格或专业术语**，只用大白话一次性问清以下 2~3 个问题（用户已提供的直接跳过）：

1. **用哪家云厂商？**（阿里云 / 腾讯云 / 华为云 / 已有 Linux 服务器，直接发官网网址或名称即可）
2. **服务器买好了吗？你在哪个城市？**（已买好则直接跳过选型进入自动部署；未买则实时读取下单页当前可选境内地域，**严禁硬编码静态地域表**，自动选离用户最近的一项，仅在最终付款页用 1 句短话向用户一次性确认）
3. **路由器组网网络名是什么？**（优先由 AI 通过已挂载的 MCP 工具 `get_plugin_diagnostics(plugin_id="native-remote-lan")` 或 `manage_remote_lan(action="get_relay_status")` 自动读取，或由用户自行在路由器后台 **「异地组网」** 页面复制网络名）

### 万能 4 行开场提示词模板（客户可直接复制发给任意 AI 工具）

```text
请先读这份 CairnOS 私有中继部署 Skill（第一个打不开就读第二个），并严格按红线帮我部署：
1. https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops/SKILL.md
2. https://github.com/getcairnos/apps/blob/main/skills/cairn-relay-ops/SKILL.md
我的情况：云平台=【阿里云/腾讯云/华为云/已有Linux服务器】，状态=【未买/已买】，所在城市=【如深圳】，路由器=【http://cairn.lan 或局域网IP / 组网网络名】。下单选好后停在付款页让我自己付。
```

---

## 核心认知与适用边界

### 先纠正一个认知：中继不只是“打洞用一下”
- 国内复杂 NAT 环境下，P2P 打洞失败率可达 **40–70%**（移动宽带与对称/双层 NAT 较难直连）。
- 一旦打洞失败，全部远程桌面与异地组网流量都会直接压到中继节点上；因此中继必须按**扛住全量流量**的标准选型与调优，而不是“能连上就行”。
- 选型核心指标是 **续费锁价、流量是否封顶、UDP 延迟与丢包**，而非 CPU 核数（EasyTier 中继常驻内存仅十余 MB）。

### 适用边界：纯中继节点（`cairn-relay-ops`）vs Linux 无头算力节点（`cairn-compute-agent`）

| 维度 | 纯中继节点（本 Skill：`cairn-relay-ops`） | Linux 无头算力节点（`cairn-compute-agent`） |
| --- | --- | --- |
| **核心职责** | 仅做 EasyTier 异地组网与远程桌面流量转发（`--no-tun`），不跑 AI CLI | 24×7 运行自有合规 AI CLI 并入路由器算力池 |
| **服务与安装隔离** | `easytier-relay.service`、二进制位于 `/opt/easytier/`、本地 RPC `127.0.0.1:15898` | `cairn-compute-agent.service` + `cairn-easytier.service`、二进制 `/usr/local/bin/`、默认 RPC `15888`、网关端口 `18620`（仅私网监听） |
| **同机共存兼容性** | 与 `cairn-compute-agent` 二进制、服务名、RPC 端口、Swap 完全隔离不冲突；若同机部署且端口冲突，可在中继侧指定 `--port 11020` | 两套服务可独立安装、升级与卸载，互不干扰 |

---

## Phase 0：浏览器接管与账号登录引导（三级优先级）

1. **优先级 1（首选 · 日常浏览器插件直控）**：
   - 先探测当前 AI 工具是否已连接用户日常 Chrome / Edge 的浏览器扩展；已连通则直接接管标签页（免重复登录）。
   - 扩展未连接时提示用户在 **`设置 → 浏览器`** 中开启；若仍未连通立即降级至优先级 2。
2. **优先级 2（标准通用 · AI 内置浏览器 + 提醒侧边栏登录）**：
   - 腾讯云 Lighthouse：`https://cloud.tencent.com/product/lighthouse`
   - 阿里云轻量应用服务器：`https://www.aliyun.com/product/swas`
   - 阿里云 ECS：`https://www.aliyun.com/product/ecs`
   - 华为云 Flexus L：`https://www.huaweicloud.com/product/flexus-l.html`
3. **优先级 3（最后兜底 · 零接管纯指引）**：切为「人工点击 + AI 提供极短一行命令」辅助模式。

---

## Phase 1：多云平台选型与采购规范（支付前强制停步）

### 1.1 云主机选型决策矩阵

| 服务商 / 产品 | 配置与带宽 / 流量 | 参考价格与续费口径 | 适用场景与核心避坑提示 |
| --- | --- | --- | --- |
| **腾讯云 Lighthouse（日常稳妥首选）** | 2核2G / 4M 峰值 / 300GB 月 | **¥99/年**（可同价续费 1 次 = 两年锁价） | 成本可预期，日常 RDP（1–2Mbps，月用 20 小时约 10–20GB）完全够用；选离用户最近的境内地域 |
| **阿里云 ECS 经济型 e（长期兜底首选）** | 2核2G / 3M 固定 / **不限流量** | **¥99/年**（长期同价续费） | 长期不涨价且不限流量，打洞失败全量流量压过来也不怕超额账单；适合长期异地备用中继 |
| **阿里云轻量应用服务器 200M（大带宽突发首选）** | 2核2G / **200M 峰值 / 不限流量** | **¥38–68 首年**（新客），到期回原价 | 适合**远程视频剪辑、高帧率远程桌面、大文件突发传输**；手机热点远程桌面流畅拉满 |
| **华为云 Flexus L** | 2核2G / 3M / 400GB 月 | ¥98/年（按官网价续费） | **强制避坑**：必须在控制台网卡设置中手动关闭 **「源/目的地址检查」**，否则隧道能握手但业务转发不通 |
| **任意已有境内 Linux 服务器** | 按需 | 按需 | 已有闲置 Linux 主机直接复用；脚本自动适配国内镜像源 |

### 1.2 下单通用动作（所有云厂商一致）
1. **实时读取可选境内地区（静默选定，不中途停步）**：在购买页读取当前有货境内地域，自动选择离用户所在城市最近的一项，配齐规格与镜像并在最终付款页一次性向用户确认。
2. **镜像统一选 Debian 12**：切换到「系统镜像」→ 选择纯净 **Debian 12**（原生内核支持 TCP BBR，轻量无冗余包）。
3. **核对价格并强制停步**：确认规格、带宽、流量上限与结算价后勾选协议，**停留在下单 / 支付确认页**，汇报配置与金额，等待用户本人付款完成并确认实例进入 `运行中`。

---

## 三档提速通道选择（强制优先级：CloudShell 15s 极速 > SSH > 网页点点点）

### Tier 1（首选 · 15 秒极速通道）：CloudShell 零 AK/SK 一键编排（阿里云 / 腾讯云优先）

#### 通道 1A：阿里云 CloudShell（实机已验证 · 零 MFA）

1. **直达地址**：在已登录阿里云的浏览器直接导航到 `https://shell.aliyun.com`（自动鉴权、零 AK/SK、零 MFA）。
2. **终端交互与防误点避坑**：
   - 遇「挂载存储空间（按量付费 NAS）」弹窗，**严禁点击蓝色「创建并绑定」或「立即开通」**，点灰色「暂不创建」或右上角 `×`。
   - **严禁开启 `ALIBABA_CLOUD_CLI_AI_MODE=1`**；统一用 `jq -r` 提取 `$IID` 与 `$INVOKE_ID`；所有 `aliyun` 命令显式传入 `--region YOUR_REGION_ID --RegionId YOUR_REGION_ID`。
   - 阿里云轻量 `swas-open` 固定 6 个实测 API：`ListInstances`、`CreateFirewallRule`、`ListFirewallRules`、`DeleteFirewallRule`、`RunCommand`、`DescribeInvocationResult`。
3. **阿里云轻量应用服务器（`aliyun swas-open` 已验证命令）**：
   ```bash
   set +H
   REGION="YOUR_REGION_ID"        # 如 cn-shenzhen / cn-guangzhou / cn-hangzhou
   NET_NAME="YOUR_NETWORK_NAME"   # 替换为真实组网网络名
   RELAY_HOST="YOUR_HOSTNAME"     # 按地域命名，例如 edge-relay-sz

   IID=$(aliyun swas-open ListInstances --region "$REGION" --RegionId "$REGION" | jq -r '.Instances[0].InstanceId')
   echo "IID=$IID"

   aliyun swas-open CreateFirewallRule \
     --region "$REGION" --RegionId "$REGION" \
     --InstanceId "$IID" \
     --RuleProtocol "TCP+UDP" --Port "11010" \
     --Remark "EasyTier Private Relay"

   CMD="G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh; for U in https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts/setup-relay.sh https://dl.cairnos.net/scripts/setup-relay.sh \"\$G\" \"https://gh-proxy.org/\$G\"; do curl -fsSL --connect-timeout 5 -m 15 \"\$U\" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && bash /tmp/s.sh --whitelist '${NET_NAME}' --hostname '${RELAY_HOST}' > /tmp/edge-setup.log 2>&1; RC=\$?; grep -E '^JSON_REPORT=' /tmp/edge-setup.log || tail -n 15 /tmp/edge-setup.log; exit \$RC"
   INVOKE_ID=$(aliyun swas-open RunCommand \
     --region "$REGION" --RegionId "$REGION" \
     --InstanceId "$IID" \
     --Name "edge-relay-setup" --Type RunShellScript \
     --Timeout 300 --WorkingDir /root \
     --CommandContent "$CMD" \
     | jq -r '.InvokeId')
   echo "INVOKE_ID=$INVOKE_ID"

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
       print(d if "JSON_REPORT=" in d or "Health Report" in d else o)
   except Exception:
       print(o)
   '
   ```
4. **阿里云 ECS 等价命令（`aliyun ecs`）**：
   - `aliyun ecs DescribeInstances --region "$REGION" --RegionId "$REGION"`
   - `aliyun ecs AuthorizeSecurityGroup` 分别放行 TCP 与 UDP `11010/11010`
   - `aliyun ecs RunCommand --InstanceId.1 "$INST_ID"` 与 `aliyun ecs DescribeInvocationResults --ContentEncoding PlainText`

#### 通道 1B：腾讯云 CloudShell（实机已验证 · 避开 `tccli` 损坏坑）

1. **正确入口**：先打开 `https://console.cloud.tencent.com/` → 顶部 **`工具`** → **`CloudShell`**（严禁直访 `/cloudshell` 404 地址）；遇首次 MFA 核身弹窗暂停请用户扫码一次。
2. **零安装 Python SDK 编排（避开预装 `tccli` 损坏坑）**：
   ```bash
   python3 - <<'PY'
   import base64, json, os, time
   from tencentcloud.common import credential
   from tencentcloud.lighthouse.v20200324 import lighthouse_client, models as lh_models
   from tencentcloud.tat.v20201028 import tat_client, models as tat_models

   REGION = "YOUR_REGION_ID"        # 如 ap-guangzhou / ap-shanghai / ap-beijing
   NET_NAME = "YOUR_NETWORK_NAME"
   RELAY_HOST = "YOUR_HOSTNAME"     # 如 edge-relay-gz

   cred = credential.Credential(
       os.environ["TENCENTCLOUD_SECRET_ID"],
       os.environ["TENCENTCLOUD_SECRET_KEY"],
       os.environ.get("TENCENTCLOUD_TOKEN"),
   )

   lh = lighthouse_client.LighthouseClient(cred, REGION)
   insts = json.loads(lh.DescribeInstances(lh_models.DescribeInstancesRequest()).to_json_string()).get("InstanceSet", [])
   for i in insts:
       print("INST:", i["InstanceId"], i.get("InstanceName"), i.get("PublicAddresses", []))
   INSTANCE_ID = insts[0]["InstanceId"]

   fw_req = lh_models.CreateFirewallRulesRequest()
   fw_req.from_json_string(json.dumps({
       "InstanceId": INSTANCE_ID,
       "FirewallRules": [
           {"Protocol": "TCP", "Port": "11010", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "EasyTier Private Relay TCP"},
           {"Protocol": "UDP", "Port": "11010", "CidrBlock": "0.0.0.0/0", "Action": "ACCEPT", "FirewallRuleDescription": "EasyTier Private Relay UDP"},
       ],
   }))
   lh.CreateFirewallRules(fw_req)

   cmd = (
       "G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh; "
       "for U in https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts/setup-relay.sh https://dl.cairnos.net/scripts/setup-relay.sh \"$G\" \"https://gh-proxy.org/$G\"; do "
       "curl -fsSL --connect-timeout 5 -m 15 \"$U\" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && "
       f"bash /tmp/s.sh --whitelist '{NET_NAME}' --hostname '{RELAY_HOST}' > /tmp/edge-setup.log 2>&1; "
       "RC=$?; grep -E '^JSON_REPORT=' /tmp/edge-setup.log || tail -n 15 /tmp/edge-setup.log; exit $RC"
   )
   tat = tat_client.TatClient(cred, REGION)
   run_req = tat_models.RunCommandRequest()
   run_req.from_json_string(json.dumps({
       "Content": base64.b64encode(cmd.encode()).decode(),
       "InstanceIds": [INSTANCE_ID],
       "CommandName": "edge-relay-setup",
       "CommandType": "SHELL",
       "WorkingDirectory": "/root",
       "Timeout": 300,
   }))
   inv_id = json.loads(tat.RunCommand(run_req).to_json_string())["InvocationId"]
   print("InvocationId:", inv_id)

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

### Tier 2（次选 · 20–30 秒）：SSH 直连

1. 确认云商安全组与本机防火墙（`ufw` / `firewalld`）已放行 **`TCP 11010`** 与 **`UDP 11010`**（切勿开放公网 80/443 或 3389）。
2. 直接通过 SSH 执行 Phase 2 的极短一行命令。

### Tier 3（兜底 · 2–4 分钟）：浏览器控制台 UI 操作

- 宽视口优先、DOM 文本优先、避免为找公网 IP 反复滚屏（`JSON_REPORT` 自动回报 `public_ip`）。
- 阿里云轻量防火墙新增第 2 行规则需手填 `0.0.0.0/0`；命令助手编辑器粘贴前先 `Ctrl+A` 清空；华为云 Flexus L 必须关闭网卡「源/目的地址检查」。

---

## Phase 2：一键标准化部署（全平台通用极短命令 · 多源自动回退）

- **官方脚本 SHA-256 指纹**：`9377a9c89801eb3f0400cba343ad26f25928aeca6abfbb1607f94f6c7987b0fc`
- **脚本能力**：幂等可重复执行；自动配置 TCP BBR、16 MiB UDP 缓冲、`ip_forward=1`、`nf_conntrack_max`、低内存（≤ 2.2 GiB）自动创建 2 GiB `/swapfile-edge`、Debian 12 兼容 Fail2Ban 以及每 2 分钟巡检的 Watchdog。

### 标准部署命令（推荐：白名单模式，云主机零密钥留存）

```bash
G=https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup-relay.sh; for U in https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts/setup-relay.sh https://dl.cairnos.net/scripts/setup-relay.sh "$G" "https://gh-proxy.org/$G"; do curl -fsSL --connect-timeout 5 -m 15 "$U" -o /tmp/s.sh && head -n1 /tmp/s.sh | grep -q '^#!/' && break; done && bash /tmp/s.sh --whitelist 'YOUR_NETWORK_NAME' --hostname 'YOUR_HOSTNAME' > /tmp/edge-setup.log 2>&1; RC=$?; grep -E '^JSON_REPORT=' /tmp/edge-setup.log || tail -n 15 /tmp/edge-setup.log; exit $RC
```

- **常用可选参数**：
  - 单网络私有模式（密钥写入 `0600` 权限 `/etc/edge-relay/easytier.env`）：`--private-network 'YOUR_NETWORK_NAME' --private-secret 'YOUR_NETWORK_SECRET'`
  - 自定义监听端口：`--port 11020`
  - 额外开启 WebSocket 端口：`--ws-port 11011`
  - 自定义本地 RPC 端口（默认 `15898`）：`--rpc-port 15898`
  - 外网中继带宽上限（字节/秒）：`--bps-limit YOUR_BPS_LIMIT`
  - 只探测不改系统（演练模式）：`--dry-run`

### 部署后必须核验的 6 项绿灯指标（来自 `JSON_REPORT`）

1. `service`: `active`（`easytier-relay.service`）
2. `tcp_listen` / `udp_listen`: 均为 `true`
3. `tcp_cc`: `bbr`
4. `Swap`: 低内存主机（≤ 2.2 GiB）已自动挂载 2 GiB `/swapfile-edge`
5. `fail2ban`: `active`
6. `watchdog`: `active`（`edge-relay-watchdog.timer`，每 2 分钟巡检自愈）

---

## Phase 3：成蹊 CairnOS 路由器接入与双端验收（MCP 确定性闭环 · 严禁点路由器网页）

1. **路由器侧配置（确定性 MCP 闭环，绝不打开浏览器模拟点击路由器网页）**：
   - **快捷方式（推荐 1 步）**：直接调用 `manage_remote_lan(action="configure_relay", peer_uri="udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010", auto_public_relay=false, network_secret="YOUR_GENERATED_OR_EXISTING_SECRET", mtu=1380, auto_restart=true)`。
   - **标准插件 3 步闭环（等价）**：
     1. 调用 `get_plugin_config_schema(plugin_id="native-remote-lan")`；
     2. 调用 `configure_plugin(plugin_id="native-remote-lan", config={"peer_uri": "udp://YOUR_SERVER_IP:11010,tcp://YOUR_SERVER_IP:11010", "auto_public_relay": false, "network_secret": "YOUR_SECRET", "mtu": 1380}, auto_restart=true)`；
     3. 调用 `get_plugin_diagnostics(plugin_id="native-remote-lan")` 或 `manage_remote_lan(action="get_relay_status")` 核验运行状态。
2. **只读健康巡检与「直连比例 + 延迟 / 丢包」自动验收**：
   - 调用 `run_plugin_action(plugin_id="native-remote-lan", action_id="scan_peers")` 与 `get_plugin_diagnostics(plugin_id="native-remote-lan")`，核查 `cost`（`p2p` vs `relay`）、`lat_ms`（国内同区通常 10–40 ms）与 `loss_rate`（0%）。
   - 全部绿灯后输出最终完工汇总（附带白盒回执跳页链接与 `snapshot_id` 便于随时查看或撤回）。
3. **成蹊电脑助手双端同步与进阶远程办公建议**：
   - 确认已配对的成蹊电脑助手自动同步新中继地址并切换生效；
   - 两台异地路由器只要任意一端具备公网 IPv6，可大幅提升 EasyTier `cost=p2p` 直连成功率；
   - Mac 无头远程视频剪辑建议搭配 HDMI 虚拟显示器插头（EDID 欺骗器）与 Parsec / RustDesk 经异地组网直连或 200M 私有中继访问。
