#!/usr/bin/env bash
# ==============================================================================
# CairnOS Standard Egress Gateway — Unified Turnkey Installer (Scenario B)
# Target OS : Debian 12+ / Ubuntu 22.04+ (x86_64 / aarch64), Bash 3.2+ compatible
# Stack     : nginx:alpine (TLS 1.2/1.3 + limit_conn/limit_req)
#             + ubuntu/squid:latest (internal 3128 + Basic Auth + anti-407 probe)
# Idempotent: Safe to re-run; preserves existing credentials unless --rotate
# Security  : Zero plaintext passwords on stdout by default (0600 files only)
# ==============================================================================
set -euo pipefail

# Defaults
GATEWAY_PORT="443"
GATEWAY_LABEL="Cairn Egress Gateway"
PUBLIC_HOST=""
ROTATE="0"
PRINT_URI="0"
DRY_RUN="0"
PORT_EXPLICIT="0"
HOST_EXPLICIT="0"
LABEL_EXPLICIT="0"

# Paths (orthogonal to setup-cairn-relay.sh & install-compute-agent.sh)
BASE_DIR="${CAIRN_EGRESS_BASE_DIR:-/opt/cairn-egress-gateway}"
CRED_DIR="${CAIRN_EGRESS_CRED_DIR:-/etc/cairn-egress}"
IMPORT_URI_FILE="${CRED_DIR}/import-uri.txt"
CREDENTIALS_FILE="${CRED_DIR}/credentials.txt"
META_ENV_FILE="${CRED_DIR}/meta.env"
INIT_MARKER="${BASE_DIR}/.initialized"

PROC_MEMINFO="${CAIRN_PROC_MEMINFO:-/proc/meminfo}"
PROC_SWAPS="${CAIRN_PROC_SWAPS:-/proc/swaps}"
FSTAB_PATH="${CAIRN_FSTAB_PATH:-/etc/fstab}"
SWAPFILE_PATH="${CAIRN_SWAPFILE_PATH:-/swapfile-cairn}"

TMP_DIR=""
CURL_AUTH_CFG=""

log() {
  printf '[cairn-egress] %s\n' "$*"
}

warn() {
  printf '[WARN] %s\n' "$*" >&2
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${CURL_AUTH_CFG:-}" && -f "${CURL_AUTH_CFG:-}" ]]; then
    rm -f "$CURL_AUTH_CFG" 2>/dev/null || true
  fi
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR:-}" ]]; then
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: sudo bash setup-cairn-egress.sh [OPTIONS]

Idempotent turnkey installer for a standard HTTPS/TLS fixed egress gateway
(RFC 7231 HTTP/1.1 CONNECT over TLS 1.2/1.3 + Basic Auth + DER SHA-256 pinning).

Options:
  --port PORT         External TLS listen port (default: 443, range: 1-65535)
  --label TEXT        Gateway display label (default: "Cairn Egress Gateway", max 48 chars)
  --host IP_OR_DNS    Explicit public IPv4 or domain (default: auto-detect public IPv4)
  --rotate            Rotate credentials and TLS certificate even if already initialized
  --print-uri         Also print cairntransit:// import URI to stdout (for Cloud-Init serial console)
  --dry-run           Validate arguments, detect environment, and print plan without modifying system
  -h, --help          Show this help message

Security:
  - By default, passwords and import URIs are NEVER printed to stdout.
  - Credentials are written exclusively to 0600 files under /etc/cairn-egress/.
  - Read import URI securely via: sudo cat /etc/cairn-egress/import-uri.txt
EOF
}

require_arg() {
  if [[ $# -lt 2 || -z "${2:-}" ]]; then
    die "Missing value for argument: $1"
  fi
}

validate_no_newlines_or_ctrl() {
  local label="$1"
  local val="$2"
  case "$val" in
    *$'\n'*|*$'\r'*|*[[:cntrl:]]*)
      die "Argument ${label} contains illegal newline or control characters."
      ;;
  esac
}

validate_port() {
  local label="$1"
  local val="$2"
  if [[ ! "$val" =~ ^[1-9][0-9]*$ ]] || [[ "$val" -lt 1 || "$val" -gt 65535 ]]; then
    die "Invalid port for ${label}: '${val}' (expected integer 1-65535 without leading zeros)"
  fi
}

validate_host() {
  local val="$1"
  validate_no_newlines_or_ctrl "--host" "$val"
  case "$val" in
    -*|*-|.*|*.|*..*|*/*)
      die "Invalid --host value: '${val}'"
      ;;
  esac
  if [[ ! "$val" =~ ^[A-Za-z0-9.-]+$ ]]; then
    die "Invalid --host value: '${val}' (only IPv4 or standard DNS hostname characters allowed)"
  fi
}

validate_label() {
  local val="$1"
  validate_no_newlines_or_ctrl "--label" "$val"
  case "$val" in
    *\"*|*\'*|*\\*|*\$*|*\`*)
      die "Argument --label contains forbidden characters (quotes, backslash, dollar, or backtick)."
      ;;
  esac
  if [[ "${#val}" -gt 48 ]]; then
    die "Argument --label exceeds maximum length of 48 characters."
  fi
}

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --port)
        require_arg "$@"
        validate_port "$1" "$2"
        GATEWAY_PORT="$2"
        PORT_EXPLICIT="1"
        shift 2
        ;;
      --label)
        require_arg "$@"
        validate_label "$2"
        GATEWAY_LABEL="$2"
        LABEL_EXPLICIT="1"
        shift 2
        ;;
      --host)
        require_arg "$@"
        validate_host "$2"
        PUBLIC_HOST="$2"
        HOST_EXPLICIT="1"
        shift 2
        ;;
      --rotate)
        ROTATE="1"
        shift
        ;;
      --print-uri)
        PRINT_URI="1"
        shift
        ;;
      --dry-run)
        DRY_RUN="1"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1 (use --help)"
        ;;
    esac
  done
}

detect_arch() {
  local raw
  raw="$(uname -m)"
  case "$raw" in
    x86_64|amd64)   printf '%s' "x86_64" ;;
    aarch64|arm64)  printf '%s' "aarch64" ;;
    *)              die "Unsupported CPU architecture: ${raw} (supported: x86_64, aarch64)" ;;
  esac
}

parse_mem_total_kb() {
  local meminfo_file="${1:-$PROC_MEMINFO}"
  if [[ ! -r "$meminfo_file" ]]; then
    printf '%s' "0"
    return 0
  fi
  awk '/^MemTotal:/ { print $2; exit }' "$meminfo_file" 2>/dev/null || printf '%s' "0"
}

has_active_swap() {
  local swaps_file="${1:-$PROC_SWAPS}"
  if [[ -r "$swaps_file" ]]; then
    local lines
    lines="$(awk 'NF > 0 { c++ } END { print c+0 }' "$swaps_file" 2>/dev/null || printf '0')"
    if [[ "$lines" -gt 1 ]]; then
      return 0
    fi
  fi
  if [[ "$swaps_file" == "/proc/swaps" ]] && command -v swapon >/dev/null 2>&1; then
    local active
    active="$(swapon --show --noheadings 2>/dev/null || true)"
    if [[ -n "$active" ]]; then
      return 0
    fi
  fi
  return 1
}

ensure_low_mem_swap() {
  local mem_kb
  mem_kb="$(parse_mem_total_kb "$PROC_MEMINFO")"
  case "$mem_kb" in
    ''|*[!0-9]*) return 0 ;;
  esac
  # 2.2 GiB = 2306867 KiB (shared idempotent path /swapfile-cairn)
  if [[ "$mem_kb" -le 0 || "$mem_kb" -gt 2306867 ]]; then
    return 0
  fi
  if has_active_swap "$PROC_SWAPS"; then
    return 0
  fi

  local mem_mb=$(( mem_kb / 1024 ))
  log "Low-RAM host detected (${mem_mb} MiB <= 2.2 GiB) with no active Swap; provisioning 2 GiB ${SWAPFILE_PATH}"

  local swap_ok="0"
  if [[ ! -f "$SWAPFILE_PATH" ]]; then
    if ( umask 077 && fallocate -l 2G "$SWAPFILE_PATH" 2>/dev/null && chmod 0600 "$SWAPFILE_PATH" && mkswap "$SWAPFILE_PATH" >/dev/null 2>&1 && swapon "$SWAPFILE_PATH" 2>/dev/null ); then
      swap_ok="1"
    else
      rm -f "$SWAPFILE_PATH"
      warn "fallocate/swapon failed, retrying 2 GiB swap creation with dd..."
      if ( umask 077 && dd if=/dev/zero of="$SWAPFILE_PATH" bs=1M count=2048 >/dev/null 2>&1 && chmod 0600 "$SWAPFILE_PATH" && mkswap "$SWAPFILE_PATH" >/dev/null 2>&1 && swapon "$SWAPFILE_PATH" 2>/dev/null ); then
        swap_ok="1"
      else
        rm -f "$SWAPFILE_PATH"
      fi
    fi
  else
    chmod 0600 "$SWAPFILE_PATH" 2>/dev/null || true
    if swapon "$SWAPFILE_PATH" 2>/dev/null || ( mkswap "$SWAPFILE_PATH" >/dev/null 2>&1 && swapon "$SWAPFILE_PATH" 2>/dev/null ); then
      swap_ok="1"
    fi
  fi

  if [[ "$swap_ok" != "1" ]]; then
    warn "Unable to enable Swap (container or restricted filesystem); continuing without Swap."
    return 0
  fi

  if [[ -f "$FSTAB_PATH" ]]; then
    if ! awk -v p="$SWAPFILE_PATH" '$1 == p { found=1; exit } END { exit !found }' "$FSTAB_PATH"; then
      printf '%s none swap sw 0 0\n' "$SWAPFILE_PATH" >> "$FSTAB_PATH"
    fi
  else
    printf '%s none swap sw 0 0\n' "$SWAPFILE_PATH" > "$FSTAB_PATH"
  fi
}

install_dependencies_and_docker() {
  log "1/5 Checking base tools and Docker Engine"
  if command -v apt-get >/dev/null 2>&1; then
    local need_apt="0"
    local cmd=""
    for cmd in curl openssl sha256sum base64; do
      if ! command -v "$cmd" >/dev/null 2>&1; then
        need_apt="1"
        break
      fi
    done
    if [[ "$need_apt" == "1" ]]; then
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq curl ca-certificates openssl coreutils iproute2 >/dev/null
    fi
  fi

  local req_cmd=""
  for req_cmd in curl openssl sha256sum base64; do
    if ! command -v "$req_cmd" >/dev/null 2>&1; then
      die "Missing required command: ${req_cmd}. Please install it and re-run."
    fi
  done

  if ! command -v docker >/dev/null 2>&1; then
    log "Docker not found; installing official Docker Engine..."
    export DEBIAN_FRONTEND=noninteractive
    curl -fsSL https://get.docker.com | sh >/dev/null
  fi

  if command -v systemctl >/dev/null 2>&1; then
    systemctl enable --now docker >/dev/null 2>&1 || warn "systemctl enable --now docker returned non-zero"
  fi

  if ! docker compose version >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq docker-compose-plugin >/dev/null
    fi
  fi

  if ! docker compose version >/dev/null 2>&1; then
    die "docker compose plugin is unavailable. Please install docker-compose-plugin."
  fi
}

detect_public_ip() {
  local ip=""
  ip="$(curl -4 -fsS --connect-timeout 2 --max-time 3 -H 'Metadata-Flavor: Google' \
    http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip 2>/dev/null | tr -d '[:space:]' || true)"
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf '%s' "$ip"
    return 0
  fi

  local urls=(
    "https://api.ipify.org"
    "https://ifconfig.me/ip"
    "https://ip.sb"
    "https://myip.ipip.net/s"
  )
  local u=""
  for u in "${urls[@]}"; do
    ip="$(curl -4 -fsS --connect-timeout 3 --max-time 5 "$u" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf '%s' "$ip"
      return 0
    fi
  done

  return 1
}

configure_ufw_if_active() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow "${GATEWAY_PORT}/tcp" comment "CairnOS Egress Gateway TLS" >/dev/null 2>&1 || true
  fi
}

write_gateway_files() {
  local host="$1"
  local port="$2"
  local user="$3"
  local pass="$4"

  mkdir -p "${BASE_DIR}/certs" "${BASE_DIR}/nginx" "${BASE_DIR}/squid"

  # 1. Generate 10-year X.509 certificate with automatic IP/DNS SAN
  local san_entry=""
  if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    san_entry="IP:${host}"
  else
    san_entry="DNS:${host}"
  fi

  (
    umask 077
    openssl req -x509 -newkey rsa:2048 -nodes \
      -keyout "${BASE_DIR}/certs/server.key" \
      -out "${BASE_DIR}/certs/server.crt" \
      -days 3650 \
      -subj "/CN=${host}/O=Cairn Enterprise Egress Gateway" \
      -addext "subjectAltName=${san_entry}" >/dev/null 2>&1
  )
  chmod 0600 "${BASE_DIR}/certs/server.key"
  chmod 0644 "${BASE_DIR}/certs/server.crt"

  # 2. Extract 64-char lowercase DER SHA-256 fingerprint
  TLS_PIN="$(openssl x509 -in "${BASE_DIR}/certs/server.crt" -outform der | sha256sum | awk '{print $1}' | tr 'A-F' 'a-f')"

  # 3. Write SHA-512 crypt Basic Auth file for Squid
  local pass_hash
  pass_hash="$(openssl passwd -6 "$pass")"
  printf '%s:%s\n' "$user" "$pass_hash" > "${BASE_DIR}/squid/passwd"
  chmod 0644 "${BASE_DIR}/squid/passwd"

  # 4. Write health check HTML page (prevents exposing 407 on normal GET probes)
  cat > "${BASE_DIR}/squid/health.html" <<'HEALTHEOF'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Enterprise Gateway Health</title></head>
<body><h1>Enterprise Service Gateway</h1><p>Enterprise service gateway is operational.</p></body>
</html>
HEALTHEOF
  chmod 0644 "${BASE_DIR}/squid/health.html"

  # 5. Write hardened Squid 6.13 config (Docker-internal 3128 only)
  cat > "${BASE_DIR}/squid/squid.conf" <<'SQUIDEOF'
http_port 3128

auth_param basic program /usr/lib/squid/basic_ncsa_auth /etc/squid/passwd
auth_param basic children 5 startup=1 idle=1
auth_param basic realm Cairn Enterprise Egress Gateway
auth_param basic credentialsttl 2 hours

acl method_connect method CONNECT
acl authenticated proxy_auth REQUIRED

# Return custom health HTML on non-CONNECT probes; never expose 407 Proxy Authentication Required
deny_info ERR_GATEWAY_HEALTH !method_connect
http_access deny !method_connect

# Allow authenticated CONNECT tunnels only
http_access allow method_connect authenticated
http_access deny all

# Hide proxy headers/version and disable disk cache
httpd_suppress_version_string on
via off
forwarded_for delete
cache deny all
# Squid 6.13 runs as non-root proxy user; write logs to /var/log/squid/ to avoid /dev/stdout crash
access_log daemon:/var/log/squid/access.log
cache_log /var/log/squid/cache.log
SQUIDEOF
  chmod 0644 "${BASE_DIR}/squid/squid.conf"

  # 6. Write hardened Nginx config (TLS 1.2/1.3 + limit_conn 24 + HTTP 8080 limit_req 5r/s)
  cat > "${BASE_DIR}/nginx/nginx.conf" <<'NGINXEOF'
worker_processes auto;

events {
    worker_connections 1024;
}

http {
    server_tokens off;
    limit_req_zone $binary_remote_addr zone=egress_req_limit:10m rate=5r/s;
    limit_req_status 429;

    server {
        listen 8080;
        limit_req zone=egress_req_limit burst=10 nodelay;

        location / {
            default_type text/html;
            return 200 '<!DOCTYPE html><html><head><meta charset="utf-8"><title>Enterprise Gateway</title></head><body><h1>200 OK</h1><p>Enterprise service gateway is operational.</p></body></html>\n';
        }
    }
}

stream {
    limit_conn_zone $binary_remote_addr zone=egress_conn_limit:10m;

    server {
        listen 443 ssl;
        limit_conn egress_conn_limit 24;

        ssl_certificate     /etc/nginx/certs/server.crt;
        ssl_certificate_key /etc/nginx/certs/server.key;
        ssl_protocols       TLSv1.2 TLSv1.3;
        ssl_ciphers         HIGH:!aNULL:!MD5;
        ssl_session_cache   shared:SSL:10m;
        ssl_session_timeout 10m;

        proxy_connect_timeout 10s;
        proxy_timeout         300s;
        proxy_pass            forward-proxy:3128;
    }
}
NGINXEOF
  chmod 0644 "${BASE_DIR}/nginx/nginx.conf"

  # 7. Write docker-compose.yml
  cat > "${BASE_DIR}/docker-compose.yml" <<COMPOSEEOF
services:
  forward-proxy:
    image: ubuntu/squid:latest
    container_name: cairn-egress-squid
    restart: unless-stopped
    volumes:
      - ./squid/squid.conf:/etc/squid/squid.conf:ro
      - ./squid/passwd:/etc/squid/passwd:ro
      - ./squid/health.html:/usr/share/squid/errors/templates/ERR_GATEWAY_HEALTH:ro
      - ./squid/health.html:/usr/share/squid/errors/templates/ERR_INVALID_URL:ro
    networks:
      - egress-net

  tls-gateway:
    image: nginx:alpine
    container_name: cairn-egress-tls
    restart: unless-stopped
    depends_on:
      - forward-proxy
    ports:
      - "${port}:443"
    volumes:
      - ./nginx/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./certs/server.crt:/etc/nginx/certs/server.crt:ro
      - ./certs/server.key:/etc/nginx/certs/server.key:ro
    networks:
      - egress-net

networks:
  egress-net:
    driver: bridge
COMPOSEEOF
  chmod 0644 "${BASE_DIR}/docker-compose.yml"
}

write_credential_files() {
  local label="$1"
  local host="$2"
  local port="$3"
  local user="$4"
  local pass="$5"
  local pin="$6"

  mkdir -p "$CRED_DIR"
  chmod 0700 "$CRED_DIR"

  local esc_label esc_host
  esc_label="$(json_escape "$label")"
  esc_host="$(json_escape "$host")"

  local json_payload
  json_payload="$(printf '{"v":1,"label":"%s","protocol":"https","address":"%s","port":%s,"username":"%s","password":"%s","tls_pin_sha256":"%s"}' \
    "$esc_label" "$esc_host" "$port" "$user" "$pass" "$pin")"

  local b64_payload
  b64_payload="$(printf '%s' "$json_payload" | base64 | tr -d '\r\n' | tr '+/' '-_' | tr -d '=')"
  local cairn_import_uri="cairntransit://v1/${b64_payload}"
  local standard_uri="https://${user}:${pass}@${host}:${port}#fp=${pin}"

  (
    umask 077
    printf '%s\n' "$cairn_import_uri" > "$IMPORT_URI_FILE"
    cat > "$CREDENTIALS_FILE" <<OUTEOF
==================== CAIRN-EGRESS-CREDENTIALS ====================
[Format 1] Cairn One-Click Import URI (Recommended):
${cairn_import_uri}

[Format 2] Standard HTTPS Proxy URI:
${standard_uri}

[Format 3] Standard JSON:
${json_payload}

[Format 4] Key-Value Summary:
Label: ${label}
Protocol: HTTPS (TLS)
Address: ${host}
Port: ${port}
Username: ${user}
Password: ${pass}
TLS Pin SHA-256: ${pin}
==================================================================
OUTEOF
    cat > "$META_ENV_FILE" <<METAEOF
SAVED_HOST='${host}'
SAVED_PORT='${port}'
SAVED_LABEL='${label}'
SAVED_USER='${user}'
SAVED_PASS='${pass}'
SAVED_PIN='${pin}'
METAEOF
  )
  chmod 0600 "$IMPORT_URI_FILE" "$CREDENTIALS_FILE" "$META_ENV_FILE"
}

get_container_state() {
  local name="$1"
  local st=""
  st="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || true)"
  st="$(printf '%s' "$st" | tr -d '\r\n"')"
  printf '%s' "${st:-missing}"
}

check_port_listen() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    if ss -H -ltn "sport = :${port}" 2>/dev/null | grep -q .; then
      return 0
    fi
  elif command -v netstat >/dev/null 2>&1; then
    if netstat -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\.)${port}$"; then
      return 0
    fi
  fi
  return 1
}

run_self_checks() {
  local host="$1"
  local port="$2"
  local user="$3"
  local pass="$4"
  local pin="$5"

  log "5/5 Running 4 local health checks (containers, port listen, anti-407 probe, authenticated CONNECT)"

  local nginx_state="missing"
  local squid_state="missing"
  local port_listen="false"
  local i=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    nginx_state="$(get_container_state cairn-egress-tls)"
    squid_state="$(get_container_state cairn-egress-squid)"
    if [[ "$nginx_state" == "running" && "$squid_state" == "running" ]] && check_port_listen "$port"; then
      port_listen="true"
      break
    fi
    sleep 1
  done
  if [[ "$port_listen" != "true" ]] && check_port_listen "$port"; then
    port_listen="true"
  fi

  # Check 3: Direct HTTPS GET probe must NOT return 407 Proxy Authentication Required
  local no_407_ok="false"
  local probe_body_file="${TMP_DIR}/probe-body.txt"
  local probe_code=""
  probe_code="$(curl -sS --connect-timeout 4 --max-time 6 \
    --cacert "${BASE_DIR}/certs/server.crt" \
    --resolve "${host}:${port}:127.0.0.1" \
    -o "$probe_body_file" -w '%{http_code}' \
    "https://${host}:${port}/" 2>/dev/null || true)"
  if [[ -n "$probe_code" && "$probe_code" != "000" && "$probe_code" != "407" ]]; then
    if ! grep -qi 'Proxy Authentication Required' "$probe_body_file" 2>/dev/null; then
      no_407_ok="true"
    fi
  fi

  # Check 4: Authenticated CONNECT tunnel test using 0600 curl -K file (never leaks password to ps/stdout)
  local auth_ok="false"
  if [[ -n "$user" && -n "$pass" ]]; then
    CURL_AUTH_CFG="${TMP_DIR}/curl-auth.cfg"
    (
      umask 077
      printf 'proxy-user = "%s:%s"\n' "$user" "$pass" > "$CURL_AUTH_CFG"
    )
    chmod 0600 "$CURL_AUTH_CFG"

    local test_urls=("https://api.ipify.org" "https://ifconfig.me/ip" "https://myip.ipip.net/s")
    local tu=""
    local egress_ip=""
    for tu in "${test_urls[@]}"; do
      egress_ip="$(curl -4 -fsS --connect-timeout 5 --max-time 10 \
        -K "$CURL_AUTH_CFG" \
        -x "https://${host}:${port}" \
        --proxy-cacert "${BASE_DIR}/certs/server.crt" \
        --resolve "${host}:${port}:127.0.0.1" \
        "$tu" 2>/dev/null | tr -d '[:space:]' || true)"
      if [[ "$egress_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        auth_ok="true"
        break
      fi
    done

    rm -f "$CURL_AUTH_CFG"
    CURL_AUTH_CFG=""
  fi

  local esc_host esc_pin esc_cred
  esc_host="$(json_escape "$host")"
  esc_pin="$(json_escape "$pin")"
  esc_cred="$(json_escape "$IMPORT_URI_FILE")"

  printf 'JSON_REPORT={"public_ip":"%s","port":%s,"tls_pin_sha256":"%s","nginx":"%s","squid":"%s","port_listen":%s,"no_407_ok":%s,"auth_ok":%s,"cred_file":"%s"}\n' \
    "$esc_host" "$port" "$esc_pin" "$nginx_state" "$squid_state" "$port_listen" "$no_407_ok" "$auth_ok" "$esc_cred"

  if [[ "$PRINT_URI" == "1" ]]; then
    if [[ -r "$IMPORT_URI_FILE" ]]; then
      printf 'CAIRN_IMPORT_URI=%s\n' "$(head -n 1 "$IMPORT_URI_FILE" | tr -d '\r\n')"
    else
      warn "--print-uri requested, but ${IMPORT_URI_FILE} is not readable."
    fi
  else
    log "Credentials saved securely (mode 0600) to ${IMPORT_URI_FILE} and ${CREDENTIALS_FILE}."
    log "To read the one-click import URI securely, run: sudo cat ${IMPORT_URI_FILE}"
  fi
}

print_dry_run_plan() {
  local arch="$1"
  local mem_kb mem_mb swap_state init_state
  mem_kb="$(parse_mem_total_kb "$PROC_MEMINFO")"
  mem_mb="0"
  if [[ "$mem_kb" =~ ^[0-9]+$ && "$mem_kb" -gt 0 ]]; then
    mem_mb=$(( mem_kb / 1024 ))
  fi
  if has_active_swap "$PROC_SWAPS"; then
    swap_state="active"
  else
    swap_state="none"
  fi
  if [[ -f "$INIT_MARKER" ]]; then
    init_state="initialized"
  else
    init_state="fresh"
  fi

  cat <<EOF
[cairn-egress] DRY-RUN PLAN (no changes made)
  Architecture      : ${arch}
  Memory / Swap     : ${mem_mb} MiB / swap=${swap_state} (auto-create 2 GiB ${SWAPFILE_PATH} if <= 2.2 GiB and no swap)
  Current State     : ${init_state} (rotate=${ROTATE})
  Base Directory    : ${BASE_DIR}
  Credential Dir    : ${CRED_DIR} (0700; files 0600)
  External Port     : TCP ${GATEWAY_PORT}
  Gateway Label     : ${GATEWAY_LABEL}
  Public Host       : ${PUBLIC_HOST:-auto-detect IPv4}
  Print URI Stdout  : ${PRINT_URI} (0 = redacted by default)
  Containers        : cairn-egress-tls (nginx:alpine) + cairn-egress-squid (ubuntu/squid:latest)
EOF
}

load_meta_env() {
  local file="$1"
  [[ -r "$file" ]] || return 0
  local line="" k="" v=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || continue
    k="${line%%=*}"
    v="${line#*=}"
    if [[ "$v" == \'*\' ]]; then
      v="${v#\'}"
      v="${v%\'}"
    fi
    case "$k" in
      SAVED_HOST)  SAVED_HOST="$v" ;;
      SAVED_PORT)  SAVED_PORT="$v" ;;
      SAVED_LABEL) SAVED_LABEL="$v" ;;
      SAVED_USER)  SAVED_USER="$v" ;;
      SAVED_PASS)  SAVED_PASS="$v" ;;
      SAVED_PIN)   SAVED_PIN="$v" ;;
    esac
  done < "$file"
}

main() {
  parse_args "$@"

  local arch
  arch="$(detect_arch)"

  if [[ "$DRY_RUN" == "1" ]]; then
    print_dry_run_plan "$arch"
    exit 0
  fi

  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Please run as root (e.g. sudo bash setup-cairn-egress.sh)."
  fi

  TMP_DIR="$(mktemp -d /tmp/cairn-egress.XXXXXX)"
  chmod 0700 "$TMP_DIR"

  ensure_low_mem_swap
  install_dependencies_and_docker

  local proxy_user=""
  local proxy_pass=""
  TLS_PIN=""

  if [[ -f "$INIT_MARKER" && "$ROTATE" == "0" ]]; then
    log "2/5 Existing installation detected (${INIT_MARKER}); preserving credentials & TLS certificate (use --rotate to regenerate)"
    local SAVED_HOST="" SAVED_PORT="" SAVED_LABEL="" SAVED_USER="" SAVED_PASS="" SAVED_PIN=""
    if [[ -r "$META_ENV_FILE" ]]; then
      load_meta_env "$META_ENV_FILE"
      PUBLIC_HOST="${SAVED_HOST:-$PUBLIC_HOST}"
      GATEWAY_PORT="${SAVED_PORT:-$GATEWAY_PORT}"
      GATEWAY_LABEL="${SAVED_LABEL:-$GATEWAY_LABEL}"
      proxy_user="${SAVED_USER:-}"
      proxy_pass="${SAVED_PASS:-}"
      TLS_PIN="${SAVED_PIN:-}"
    fi
    if [[ "$PORT_EXPLICIT" == "1" || "$HOST_EXPLICIT" == "1" || "$LABEL_EXPLICIT" == "1" ]]; then
      warn "Already initialized; pass --rotate if you want to apply a new --port / --host / --label and regenerate credentials."
    fi
    if [[ -z "$TLS_PIN" && -r "${BASE_DIR}/certs/server.crt" ]]; then
      TLS_PIN="$(openssl x509 -in "${BASE_DIR}/certs/server.crt" -outform der | sha256sum | awk '{print $1}' | tr 'A-F' 'a-f')"
    fi
    if [[ -z "$PUBLIC_HOST" ]]; then
      PUBLIC_HOST="$(detect_public_ip || true)"
      [[ -n "$PUBLIC_HOST" ]] || PUBLIC_HOST="127.0.0.1"
    fi
    log "3/5 Ensuring UFW rule (if active) and starting existing Docker Compose stack"
    configure_ufw_if_active
    (cd "$BASE_DIR" && docker compose up -d >/dev/null 2>&1)
    log "4/5 Skipping credential regeneration (idempotent mode)"
  else
    log "2/5 Resolving public host and generating 24-char credentials + 10-year X.509 certificate"
    if [[ -z "$PUBLIC_HOST" ]]; then
      PUBLIC_HOST="$(detect_public_ip || true)"
    fi
    if [[ -z "$PUBLIC_HOST" ]]; then
      die "Failed to auto-detect public IPv4. Please re-run with --host <PUBLIC_IP_OR_DOMAIN>."
    fi
    validate_host "$PUBLIC_HOST"

    proxy_user="cairn_$(openssl rand -hex 3)"
    proxy_pass="$(openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
    if [[ "${#proxy_pass}" -lt 24 ]]; then
      proxy_pass="$(openssl rand -hex 16 | cut -c1-24)"
    fi

    log "3/5 Writing hardened Nginx + Squid 6.13 + Docker Compose configs under ${BASE_DIR}"
    write_gateway_files "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass"
    configure_ufw_if_active

    log "4/5 Starting Docker Compose stack and writing 0600 credentials under ${CRED_DIR}"
    (cd "$BASE_DIR" && docker compose up -d --force-recreate >/dev/null 2>&1)
    write_credential_files "$GATEWAY_LABEL" "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass" "$TLS_PIN"
    touch "$INIT_MARKER"
  fi

  run_self_checks "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass" "$TLS_PIN"
}

main "$@"
