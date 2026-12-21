# 成蹊 CairnOS · 自有服务器极速部署指南（AI 精简版）

> **给任意 AI 助手的一句话指令**：读完直接按下方 2 步执行，**严禁自拼 `aliyun` API、严禁猜命令、严禁安装 Docker**，全程只用官方 1 行封装脚本。

## 1. 最高安全红线与防误点

1. **5 类操作强制暂停由用户本人操作**：买机付款、输入账号密码、验证码、实名认证、点击「允许授权」。
2. **阿里云 CloudShell 弹窗防误点**：弹出「挂载存储空间 / 按量付费 NAS」时，**严禁点蓝色「创建并绑定」**，直接点灰色「暂不创建」或明确提醒用户点灰钮。
3. **凭据零明文**：严禁打印明文密码、密钥或 `cairntransit://` 导入串；仅读脱敏单行 `JSON_REPORT`。

## 2. 第 1 步：准备服务器

- **未买机**：帮用户选纯净 **Debian 12**（或 Ubuntu 24.04）Linux 云主机（单场景 1C1G，一机多用 2C2G），停在付款页由用户付款。
- **已开机**：直接进入第 2 步。

## 3. 第 2 步：只执行 1 行官方封装命令，静等 `JSON_REPORT`

将 `YOUR_NET_NAME` 替换为路由器「异地组网 → 网络名称」（禁填 `*`）。

### 阿里云轻量（CloudShell `https://shell.aliyun.com`）

只敲 **1 行**（未执行则补敲 1 次回车）：

- **场景 A（私有中继）**：
  `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- relay YOUR_NET_NAME`
- **场景 B（免 Docker 固定出口网关）**：
  `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- egress`
- **场景 C（一机多用：中继 + 出口网关）**：
  `curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/ali.sh | bash -s -- all YOUR_NET_NAME`
- *GitHub 备用*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/ali.sh`

### 其他 Linux 服务器（SSH / 网页终端）

先在控制台放行端口（场景 A `TCP+UDP 11010`，场景 B `TCP 443`，场景 C 均放行），只敲 **1 行**：

`curl -fsSL https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh | sudo bash -s -- --mode all --whitelist YOUR_NET_NAME`

- 单场景改 `--mode relay` 或 `--mode egress`（`egress` 可省 `--whitelist`）；*GitHub 备用*：`https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh`

## 4. 第 3 步：接入成蹊 CairnOS 路由器

- **场景 A**：路由器「异地组网」填 `JSON_REPORT` 中的 `peer_uris`，关公共中转池与热更，生成 16+ 位强 `network_secret` 保存验活。
- **场景 B**：用户本人在服务器运行 `sudo cat /etc/cairn-egress/import-uri.txt` 复制导入串（AI 禁明文打印），粘贴到路由器「网络拓扑 / 上游转发链路」测试连通。
- **算力并网（可选，零冲突）**：在路由器「AI 服务 → 算力源与 Key」复制并网命令到服务器执行即可（内置 `--no-listener`，零 `11010` 冲突）。
