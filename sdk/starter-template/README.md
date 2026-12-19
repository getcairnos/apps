# CairnOS Go Plugin Starter Template (`hello-cairn-plugin`)

Zero-dependency minimal Go starter template conforming to **CairnOS Plugin SDK v1 (`host_api: 1`)**.

## Features

- Pure Go standard library (`go 1.22`), zero external dependencies.
- Loopback-only HTTP server (`127.0.0.1:19190`, configurable via `PLUGIN_UI_PORT`).
- `GET /health` JSON probe returning status, plugin ID, version, and uptime.
- `GET /ui` minimal Light/Dark dual-theme page consuming `/assets/app_tokens.css` (zero raw colors, zero inline styles).
- Atomic `$PLUGIN_STATUS_FILE` (`status.json`) write and graceful `SIGINT`/`SIGTERM` shutdown.

## Build & Cross-Compile

```sh
# Static check and local build
go vet ./...
go build ./...

# Cross-compile static Linux ARM64 binary for CairnOS routers
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o bin/hello-cairn-plugin .
```

## Package for CairnOS

```sh
mkdir -p dist/bin
cp bin/hello-cairn-plugin dist/bin/
cp manifest.json schema.json README.md dist/
tar --sort=name --mtime='UTC 1970-01-01' --owner=0 --group=0 --numeric-owner \
    -C dist -czf hello-cairn-plugin-1.0.0-arm64.tar.gz .
sha256sum hello-cairn-plugin-1.0.0-arm64.tar.gz
```
