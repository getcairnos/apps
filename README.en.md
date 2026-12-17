<div align="center">

[简体中文](./README.md) | [繁體中文 (香港)](./README.zh-HK.md) | **English**

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg">
  <img alt="CairnOS" src="https://raw.githubusercontent.com/getcairnos/router/main/assets/cairn-logo-horizontal-light.svg" height="48">
</picture>

# CairnOS Apps — Official Plugin Registry & Extensions

[![Registry](https://img.shields.io/badge/Registry-v1.0-2563eb)](registry.json)
[![Schema](https://img.shields.io/badge/Docs-Registry%20Schema-0ea5e9)](docs/REGISTRY_SCHEMA.md)
[![CairnOS](https://img.shields.io/badge/Ecosystem-CairnOS-10b981)](https://github.com/getcairnos)

[Registry Index (registry.json)](registry.json) · [Registry Schema](docs/REGISTRY_SCHEMA.md) · [CairnOS Router OS](https://github.com/getcairnos/router/blob/main/README.en.md) · [Submit a Plugin](https://github.com/getcairnos/apps/issues/new/choose)

</div>

---

## Philosophy: Lean Core + Per-Plugin Sandboxes + One-Click AI Custom Plugins

**CairnOS Apps** is the official pure-white plugin registry and open extension ecosystem for **CairnOS AI Router OS**, eliminating the fragile plugin conflicts that crash traditional routers:

- **Lean Core + Per-Plugin Sandboxes—Never Pollutes the Core OS**: Every plugin runs isolated from the core networking base with zero plugin conflicts. Both the App Store and Cairn AI Assistant ship as decoupled default core plugins—enabled out of the box with firmware-free hot updates, and freely toggleable on demand.
- **One-Click AI Custom Plugin Generation**: Built on CairnOS's open plugin specification and standard interfaces, you can **have AI build custom plugins tailored to your exact needs in one click**—running independently, hot-updatable, and leaving the core OS untouched.
- **Clean Uninstall (Zero Leftovers)**: Removing any plugin automatically cleans up its dedicated configs, temporary files, and background services with zero orphan processes.

## How the CairnOS App Registry Works

The **App Store / Plugin Center** inside CairnOS WebUI fetches and verifies official packages using a transparent workflow:

1. **Fetch Official Index**: Routers pull [`registry.json`](registry.json) (Schema v1.0) directly from this repository to discover available plugins, versions, and target architectures (`arm64` / `amd64` / `noarch`).
2. **Mandatory SHA-256 Verification**: Every downloaded package is verified locally against the `sha256` digest in `registry.json`. Any mismatch aborts installation immediately.
3. **Mirror Acceleration & Fallback**: The `mirrors` array allows faster regional downloads while seamlessly falling back to the canonical HTTPS `download_url` if a mirror is unreachable.

## Repository Structure

| Path | Description |
| --- | --- |
| [`registry.json`](registry.json) | Official CairnOS App Registry index (Schema v1.0, fetched directly by CairnOS routers) |
| [`docs/REGISTRY_SCHEMA.md`](docs/REGISTRY_SCHEMA.md) | Field-by-field specification, pure-white example entry, SHA-256 verification, and mirror fallback rules |
| [`.github/ISSUE_TEMPLATE/plugin_submission.md`](.github/ISSUE_TEMPLATE/plugin_submission.md) | Issue template for submitting pure-white plugins or requesting official extensions |

## Submit a Plugin or Extension Request

Community developers and users are welcome to submit neutral, compliant utilities, themes, or official extension ideas:

- **Submit a plugin / request an extension**: Open an issue via **[GitHub Issues](https://github.com/getcairnos/apps/issues/new/choose)**.
- **Report router OS or firmware issues**: Visit the main firmware repository at **[`getcairnos/router`](https://github.com/getcairnos/router/blob/main/README.en.md)**.
