<div align="center">

**简体中文** | [繁體中文 (香港)](./README.zh-HK.md) | [English](./README.en.md)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg">
  <img alt="成蹊 CairnOS" src="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg" height="48">
</picture>

# CairnOS Apps — 成蹊网关官方应用市场与插件生态

[![Registry](https://img.shields.io/badge/Registry-v1.0-2563eb)](registry.json)
[![Schema](https://img.shields.io/badge/Docs-Registry%20Schema-0ea5e9)](docs/REGISTRY_SCHEMA.md)
[![CairnOS](https://img.shields.io/badge/Ecosystem-CairnOS-10b981)](https://github.com/getcairnos)

[索引文件 (registry.json)](registry.json) · [索引规范 (REGISTRY_SCHEMA.md)](docs/REGISTRY_SCHEMA.md) · [系统与固件主仓 (router)](https://github.com/getcairnos/router) · [提交插件 / 需求](https://github.com/getcairnos/apps/issues/new/choose)

</div>

---

## 设计理念：精简核心 + 插件独立沙箱 + AI 一键开发定制插件

**CairnOS Apps** 是面向 **成蹊网关（CairnOS）AI 路由器系统** 的官方纯白应用市场与开放插件生态仓库，彻底告别传统路由器插件互相冲突、一装就崩网的顽疾：

- **精简核心 + 插件独立沙箱，不污染主系统**：所有插件与核心网络底座完全解耦、独立运行，告别插件冲突；应用市场与成蹊 AI 助手作为默认核心插件出厂启用、支持免刷固件热更新，也可随时按需停用。
- **支持让 AI 一键开发专属定制插件**：基于成蹊开放插件规范与标准接口，有个性化需求时无需苦等官方更新，**直接让 AI 一键为你开发专属定制插件**，独立运行、热更新、不改主系统。
- **卸载即净零残留**：不再需要的插件一键卸载，宿主框架自动回收专属配置、临时文件与后台服务，确保路由器长期干净稳定、零孤儿进程。

## 应用市场工作原理

成蹊网关 WebUI 中的 **应用市场 / 插件中心** 通过以下标准化机制拉取与校验官方插件：

1. **拉取官方索引**：设备直接从本仓库获取 [`registry.json`](registry.json)（1.0 规范），解析可用插件列表、版本信息与目标架构兼容性（`arm64` / `amd64` / `noarch`）。
2. **强制 SHA-256 完整性校验**：每个插件安装包下载完成后都会由系统执行本地 **SHA-256** 校验，哈希值与索引不一致时自动拒绝安装，杜绝传输损坏或篡改风险。
3. **镜像加速与容灾回退**：索引内置 `mirrors` 字段，支持在网络受限或主源较慢时自动切换镜像源，并在异常时无缝回退至官方主下载地址。

## 仓库目录

| 路径 | 说明 |
| --- | --- |
| [`registry.json`](registry.json) | 成蹊官方应用市场主索引文件（1.0 格式，供路由器端直接拉取） |
| [`docs/REGISTRY_SCHEMA.md`](docs/REGISTRY_SCHEMA.md) | 索引文件与插件条目的完整字段规范、纯白示例及校验 / 镜像回退指南 |
| [`.github/ISSUE_TEMPLATE/plugin_submission.md`](.github/ISSUE_TEMPLATE/plugin_submission.md) | 官方插件收录申请与扩展需求提交模板 |

## 提交插件或需求建议

欢迎社区开发者与用户提交 100% 合规中立的通用工具、主题包或官方扩展需求：

- **提交新插件收录 / 提出扩展需求**：前往 **[GitHub Issues](https://github.com/getcairnos/apps/issues/new/choose)** 选择"插件收录与扩展需求"模板。
- **反馈成蹊网关系统与固件问题**：请前往系统主仓 **[`getcairnos/router`](https://github.com/getcairnos/router)**。
