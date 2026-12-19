package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"runtime/debug"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	defaultPluginID = "hello-cairn-plugin"
	defaultPort     = 19190
	pluginVersion   = "1.0.0"
	memoryLimitMB   = 24
)

type healthResponse struct {
	Status    string `json:"status"`
	PluginID  string `json:"plugin_id"`
	Version   string `json:"version"`
	UptimeSec int64  `json:"uptime_sec"`
}

type statusDocument struct {
	Cards map[string]any      `json:"cards"`
	Items []map[string]string `json:"items"`
}

func main() {
	debug.SetMemoryLimit(memoryLimitMB << 20)

	pluginID := envOrDefault("PLUGIN_ID", defaultPluginID)
	port := envPort("PLUGIN_UI_PORT", defaultPort)
	statusFile := strings.TrimSpace(os.Getenv("PLUGIN_STATUS_FILE"))
	startedAt := time.Now().UTC()

	if statusFile != "" {
		if err := writeStatusAtomic(statusFile, startedAt); err != nil {
			log.Printf("warn: write initial status failed: %v", err)
		}
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(healthResponse{
			Status:    "ok",
			PluginID:  pluginID,
			Version:   pluginVersion,
			UptimeSec: int64(time.Since(startedAt).Seconds()),
		})
	})

	mux.HandleFunc("/ui", serveUIHTML)
	mux.HandleFunc("/ui/", serveUIHTML)
	mux.HandleFunc("/ui/app.css", serveUICSS)
	mux.HandleFunc("/ui/app.js", serveUIJS)

	addr := fmt.Sprintf("127.0.0.1:%d", port)
	srv := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 2500*time.Millisecond)
		defer cancel()
		_ = srv.Shutdown(shutdownCtx)
	}()

	log.Printf("%s v%s listening on http://%s", pluginID, pluginVersion, addr)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("server error: %v", err)
	}
}

func writeStatusAtomic(path string, startedAt time.Time) error {
	doc := statusDocument{
		Cards: map[string]any{
			"service_state": "running",
			"started_at":    startedAt.Format(time.RFC3339),
		},
		Items: []map[string]string{
			{
				"time":    startedAt.Format("15:04:05"),
				"event":   "startup",
				"status":  "ok",
				"message": "Starter plugin initialized on loopback",
			},
		},
	}
	raw, err := json.MarshalIndent(doc, "", "  ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".status-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(raw); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return os.Rename(tmpName, path)
}

func serveUIHTML(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(uiHTML))
}

func serveUICSS(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/css; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(uiCSS))
}

func serveUIJS(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(uiJS))
}

func envOrDefault(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func envPort(key string, fallback int) int {
	raw := strings.TrimSpace(os.Getenv(key))
	if raw == "" {
		return fallback
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1024 || n > 65535 {
		return fallback
	}
	return n
}

const uiHTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Hello Cairn Plugin</title>
  <link rel="stylesheet" href="/assets/app_tokens.css">
  <link rel="stylesheet" href="app.css">
</head>
<body>
  <main class="starter-shell">
    <header class="starter-header">
      <h1 class="starter-title">Hello Cairn Plugin</h1>
      <span id="health-badge" class="starter-badge">Checking...</span>
    </header>
    <section class="starter-card">
      <p class="starter-desc">Minimal pure-white CairnOS Plugin SDK v1 starter template with loopback /health probe and Light/Dark dual-theme support.</p>
      <dl class="starter-meta">
        <div class="starter-row"><dt>Plugin ID</dt><dd id="meta-id">-</dd></div>
        <div class="starter-row"><dt>Version</dt><dd id="meta-ver">-</dd></div>
        <div class="starter-row"><dt>Uptime (s)</dt><dd id="meta-uptime">-</dd></div>
      </dl>
    </section>
  </main>
  <script src="app.js" defer></script>
</body>
</html>
`

const uiCSS = `:root, html[data-theme="light"] {
  color-scheme: light;
}
html[data-theme="dark"] {
  color-scheme: dark;
}
body {
  margin: 0;
  background: var(--ui-bg);
  color: var(--ui-ink);
  font-size: var(--sk-text-sm);
}
.starter-shell {
  max-width: 720px;
  margin: 0 auto;
  padding: 20px;
}
.starter-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 16px;
}
.starter-title {
  margin: 0;
  font-size: var(--sk-text-lg);
}
.starter-badge {
  padding: 4px 10px;
  border-radius: var(--radius-sm);
  background: var(--ui-ok-bg);
  color: var(--ui-ok-fg);
  font-size: var(--sk-text-xs);
}
.starter-card {
  background: var(--ui-surface);
  border: 1px solid var(--ui-border);
  border-radius: var(--radius);
  padding: 16px;
}
.starter-desc {
  margin: 0 0 12px 0;
  color: var(--ui-ink-muted);
}
.starter-meta {
  margin: 0;
}
.starter-row {
  display: flex;
  justify-content: space-between;
  padding: 6px 0;
  border-top: 1px solid var(--ui-border);
}
.starter-row dt {
  color: var(--ui-ink-muted);
}
.starter-row dd {
  margin: 0;
  color: var(--ui-ink);
}
`

const uiJS = `(function () {
  var mq = window.matchMedia ? window.matchMedia("(prefers-color-scheme: dark)") : null;
  function applyTheme(scheme) {
    var s = scheme === "dark" || scheme === "light" ? scheme : (mq && mq.matches ? "dark" : "light");
    document.documentElement.setAttribute("data-theme", s);
  }
  applyTheme();
  window.addEventListener("message", function (ev) {
    if (!ev || !ev.data || ev.data.type !== "cairn:theme") return;
    if (window.parent && window.parent !== window && ev.source !== window.parent) return;
    applyTheme(ev.data.scheme || ev.data.theme);
  });
  try {
    if (window.parent && window.parent !== window) {
      window.parent.postMessage({ type: "cairn:theme:request" }, "*");
    }
  } catch (_) {}
  if (mq && mq.addEventListener) {
    mq.addEventListener("change", function () { applyTheme(); });
  }

  fetch("../health", { cache: "no-store" })
    .then(function (r) { return r.json(); })
    .then(function (d) {
      var badge = document.getElementById("health-badge");
      if (badge) badge.textContent = d.status === "ok" ? "Healthy" : "Degraded";
      var idEl = document.getElementById("meta-id");
      if (idEl) idEl.textContent = d.plugin_id || "-";
      var verEl = document.getElementById("meta-ver");
      if (verEl) verEl.textContent = d.version || "-";
      var upEl = document.getElementById("meta-uptime");
      if (upEl) upEl.textContent = String(d.uptime_sec || 0);
    })
    .catch(function () {
      var badge = document.getElementById("health-badge");
      if (badge) badge.textContent = "Offline";
    });
})();
`
