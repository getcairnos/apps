<div align="center">

# 成蹊应用市场 · CairnOS Apps

**成蹊系统（CairnOS）官方纯白应用市场索引与插件生态仓库**

*Official Pure-White App Registry & Plugin Ecosystem for CairnOS*

[![Registry](https://img.shields.io/badge/Registry-v1.0-2563eb)](registry.json)
[![Schema](https://img.shields.io/badge/Docs-Registry%20Schema-0ea5e9)](docs/REGISTRY_SCHEMA.md)
[![CairnOS](https://img.shields.io/badge/Ecosystem-CairnOS-10b981)](https://github.com/getcairnos)

[索引文件 (registry.json)](registry.json) · [索引规范 (REGISTRY_SCHEMA.md)](docs/REGISTRY_SCHEMA.md) · [系统主仓 (router)](https://github.com/getcairnos/router) · [提交插件 / 需求](https://github.com/getcairnos/apps/issues/new/choose)

</div>

---

## 设计理念：微内核底座 + 按需扩展生态

**成蹊系统（CairnOS）** 坚持「出厂极简、按需安装、卸载即净」的微内核架构理念：

- **出厂极简稳定**：主系统固件仅内置最核心的网络数据面、安全防线与标准宿主接口，不预装非必要扩展与冗余驱动。
- **按需拉取安装**：各类垂直工具、网络诊断组件、主题外观与扩展能力均以独立插件形态按需安装，互不耦合。
- **卸载即净零残留**：插件卸载时由宿主框架自动回收专属配置、临时数据与后台服务，确保系统长期干净稳定、零孤儿进程。

## 应用市场工作原理

成蹊路由器的 WebUI **「应用市场 / 插件中心」** 通过以下标准化机制拉取与校验官方插件：

1. **拉取官方索引**：设备直接从本仓库获取 [`registry.json`](registry.json)（Schema v1.0），解析可用插件列表、版本信息与目标架构兼容性（`arm64` / `amd64` / `noarch`）。
2. **强制 SHA-256 完整性校验**：每个插件安装包在下载完成后都会由系统进行本地 **SHA-256** 校验，哈希值与索引不一致时自动拒绝安装，杜绝传输损坏或篡改风险。
3. **镜像加速与容灾回退**：索引内置 `mirrors` 字段，支持在网络受限或主源较慢时自动切换镜像源，并在异常时无缝回退至主下载地址。

## 仓库目录

| 路径 | 说明 |
| --- | --- |
| [`registry.json`](registry.json) | 成蹊官方应用市场主索引文件（v1.0 格式，供路由器端直接拉取） |
| [`docs/REGISTRY_SCHEMA.md`](docs/REGISTRY_SCHEMA.md) | 索引文件与插件条目的完整字段规范、纯白示例及校验 / 镜像回退指南 |
| [`.github/ISSUE_TEMPLATE/plugin_submission.md`](.github/ISSUE_TEMPLATE/plugin_submission.md) | 官方插件收录申请与扩展需求提交模板 |

## 提交插件或需求建议

欢迎社区开发者与用户提交 100% 合规中立的通用工具、主题包或官方扩展需求：

- **提交新插件收录 / 提出扩展需求**：前往 **[GitHub Issues](https://github.com/getcairnos/apps/issues/new/choose)** 选择「插件收录与扩展需求」模板。
- **反馈路由器系统本身问题**：请前往系统主仓 **[`getcairnos/router`](https://github.com/getcairnos/router)**。
