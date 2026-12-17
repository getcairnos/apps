<div align="center">

🌐 [简体中文](./README.md) | **繁體中文 (香港)** | [English](./README.en.md)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg">
  <img alt="成蹊 CairnOS" src="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg" height="48">
</picture>

# CairnOS Apps — 成蹊網關官方應用市集與插件生態

[![Registry](https://img.shields.io/badge/Registry-v1.0-2563eb)](registry.json)
[![Schema](https://img.shields.io/badge/Docs-Registry%20Schema-0ea5e9)](docs/REGISTRY_SCHEMA.md)
[![CairnOS](https://img.shields.io/badge/Ecosystem-CairnOS-10b981)](https://github.com/getcairnos)

[索引檔案 (registry.json)](registry.json) · [索引規範 (REGISTRY_SCHEMA.md)](docs/REGISTRY_SCHEMA.md) · [系統與韌體主倉 (router)](https://github.com/getcairnos/router/blob/main/README.zh-HK.md) · [提交插件 / 需求](https://github.com/getcairnos/apps/issues/new/choose)

</div>

---

## 設計理念：微核心純淨底座 + 按需擴充生態

**CairnOS Apps** 是面向 **成蹊網關（CairnOS）AI 路由器系統** 的官方純白應用市集與插件生態索引倉庫：

- **獨立預設插件解耦**：「應用市集」與「成蹊 AI 助手」作為與微核心解耦的獨立預設插件，出廠預設啟用、支援免刷韌體熱更新，亦可隨時按需停用，保持主系統純淨零負擔。
- **按需下載安裝**：其餘網絡排錯工具、系統擴充元件、介面主題包及區域網絡工具均透過官方應用市集按需安裝，互不干擾。
- **卸載即淨零殘留**：卸載插件時由宿主框架自動清理專屬設定檔、暫存檔案及背景服務，確保路由器長期潔淨穩定、零孤兒行程。

## 應用市集運作機制

成蹊網關 WebUI 中的 **「應用市集 / 插件中心」** 透過以下標準流程載入並驗證官方插件：

1. **讀取官方索引**：路由器直接從本倉庫拉取 [`registry.json`](registry.json)（1.0 規範），解析可用插件清單、版本號及目標架構兼容性（`arm64` / `amd64` / `noarch`）。
2. **強制 SHA-256 完整性校驗**：每個插件安裝包下載完成後均由系統進行本地 **SHA-256** 校驗，雜湊值與索引不符時立即拒絕安裝，杜絕傳輸損毀或篡改風險。
3. **鏡像加速與容災回退**：索引內置 `mirrors` 欄位，支援在網絡受限或主源較慢時自動切換鏡像加速源，異常時無縫回退至官方主下載網址。

## 倉庫目錄

| 路徑 | 說明 |
| --- | --- |
| [`registry.json`](registry.json) | 成蹊官方應用市集主索引檔案（1.0 格式，供路由器端直接讀取） |
| [`docs/REGISTRY_SCHEMA.md`](docs/REGISTRY_SCHEMA.md) | 索引檔案與插件條目的完整欄位規範、純白範例及校驗／鏡像回退指引 |
| [`.github/ISSUE_TEMPLATE/plugin_submission.md`](.github/ISSUE_TEMPLATE/plugin_submission.md) | 官方插件收錄申請與擴充需求提交範本 |

## 提交插件或需求建議

歡迎社群開發者及用戶提交 100% 合規中立的通用工具、主題包或官方擴充建議：

- **提交新插件收錄／提出擴充需求**：前往 **[GitHub Issues](https://github.com/getcairnos/apps/issues/new/choose)** 選取「插件收錄與擴充需求」範本。
- **回報成蹊網關系統與韌體問題**：請前往系統主倉 **[`getcairnos/router`](https://github.com/getcairnos/router/blob/main/README.zh-HK.md)**。
