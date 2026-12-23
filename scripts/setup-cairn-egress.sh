#!/usr/bin/env bash
# ==============================================================================
# CairnOS Standard Egress Gateway — Unified Native Turnkey Installer (Scenario B)
# Target OS : Debian 12+ / Ubuntu 22.04+/24.04 (x86_64 / aarch64), Bash 3.2+
# Stack     : Native Nginx stream (TLS 1.2/1.3 + limit_conn/limit_req, ~8MB deps)
#             + Native Squid (127.0.0.1:3128 only + Basic Auth + anti-407 probe)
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
CRED_DIR="${CAIRN_EGRESS_CRED_DIR:-/etc/cairn-egress}"
CERT_DIR="${CRED_DIR}/certs"
SQUID_PASSWD_FILE="${CRED_DIR}/squid.passwd"
IMPORT_URI_FILE="${CRED_DIR}/import-uri.txt"
CREDENTIALS_FILE="${CRED_DIR}/credentials.txt"
META_ENV_FILE="${CRED_DIR}/meta.env"
INIT_MARKER="${CRED_DIR}/.initialized"

SQUID_CONF="/etc/squid/squid.conf"
SQUID_ERR_TEMPLATE="/usr/share/squid/errors/templates/ERR_CAIRN_GATEWAY_HEALTH"
NGINX_CONF="/etc/nginx/nginx.conf"

PROC_MEMINFO="${CAIRN_PROC_MEMINFO:-/proc/meminfo}"
PROC_SWAPS="${CAIRN_PROC_SWAPS:-/proc/swaps}"
FSTAB_PATH="${CAIRN_FSTAB_PATH:-/etc/fstab}"
SWAPFILE_PATH="${CAIRN_SWAPFILE_PATH:-/swapfile-cairn}"

SQUID_USER="proxy"
SQUID_GROUP="proxy"
NGINX_USER="www-data"
BASIC_NCSA_AUTH=""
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

sanitize_error_detail() {
  local raw="${1:-}"
  printf '%s' "$raw" | tr -cd 'A-Za-z0-9._-' | cut -c1-32
}

die_with_code() {
  local code="$1"
  local detail=""
  detail="$(sanitize_error_detail "${2:-}")"
  local hint="${3:-}"
  printf 'CAIRN_ERR_CODE=%s\n' "$code" >&2
  printf 'CAIRN_ERR_DETAIL=%s\n' "$detail" >&2
  if [[ -n "$hint" ]]; then
    printf 'CAIRN_ERR_HINT=%s\n' "$hint" >&2
  fi
  printf '[ERROR] [%s] %s\n' "$code" "${hint:-$detail}" >&2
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

Idempotent Docker-free native installer for a standard HTTPS/TLS fixed egress
gateway (RFC 7231 HTTP/1.1 CONNECT over TLS 1.2/1.3 + Basic Auth + DER SHA-256
certificate pinning) using native Nginx stream + loopback-only Squid.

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
  printf '%s' "${1:-}" | tr -d '[:cntrl:]' | sed 's/\\/\\\\/g; s/"/\\"/g'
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
    *)              die_with_code "ERR_UNSUPPORTED_OS" "$(sanitize_error_detail "$raw")" "Unsupported CPU architecture: ${raw} (supported: x86_64, aarch64)" ;;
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

detect_basic_ncsa_auth() {
  local p=""
  for p in \
    /usr/lib/squid/basic_ncsa_auth \
    /usr/lib/squid3/basic_ncsa_auth \
    /usr/libexec/squid/basic_ncsa_auth; do
    if [[ -x "$p" ]]; then
      printf '%s' "$p"
      return 0
    fi
  done
  return 1
}

detect_service_users() {
  if id -u proxy >/dev/null 2>&1; then
    SQUID_USER="proxy"
    SQUID_GROUP="$(id -gn proxy 2>/dev/null || printf 'proxy')"
  elif id -u squid >/dev/null 2>&1; then
    SQUID_USER="squid"
    SQUID_GROUP="$(id -gn squid 2>/dev/null || printf 'squid')"
  else
    SQUID_USER="root"
    SQUID_GROUP="root"
  fi

  if id -u www-data >/dev/null 2>&1; then
    NGINX_USER="www-data"
  elif id -u nginx >/dev/null 2>&1; then
    NGINX_USER="nginx"
  else
    NGINX_USER="nobody"
  fi
}

detect_port_owner() {
  local port="$1"
  local proc_name=""
  local listening="0"

  if command -v ss >/dev/null 2>&1; then
    local ss_line=""
    ss_line="$(ss -H -ltnp "sport = :${port}" 2>/dev/null | head -n 1 || true)"
    if [[ -z "$ss_line" ]]; then
      ss_line="$(ss -H -ltn "sport = :${port}" 2>/dev/null | head -n 1 || true)"
    fi
    if [[ -n "$ss_line" ]]; then
      listening="1"
      proc_name="$(printf '%s\n' "$ss_line" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p' | head -n 1 || true)"
    fi
  fi

  if [[ -z "$proc_name" ]] && command -v lsof >/dev/null 2>&1; then
    local lsof_name=""
    lsof_name="$(lsof -nP -iTCP:"${port}" -sTCP:LISTEN -F c 2>/dev/null | awk '/^c/{print substr($0,2); exit}' || true)"
    if [[ -n "$lsof_name" ]]; then
      listening="1"
      proc_name="$lsof_name"
    fi
  fi

  if [[ -z "$proc_name" ]] && command -v netstat >/dev/null 2>&1; then
    local ns_line=""
    ns_line="$(netstat -ltnp 2>/dev/null | awk -v p="$port" '$4 ~ ("(:|\\.)" p "$") {print $0; exit}' || true)"
    if [[ -n "$ns_line" ]]; then
      listening="1"
      local prog_col=""
      prog_col="$(printf '%s\n' "$ns_line" | awk '{print $NF}')"
      case "$prog_col" in
        */*)
          proc_name="${prog_col#*/}"
          proc_name="${proc_name%%:*}"
          ;;
      esac
    fi
  fi

  if [[ "$listening" == "0" ]]; then
    local tcp_files=()
    [[ -r /proc/net/tcp ]] && tcp_files+=(/proc/net/tcp)
    [[ -r /proc/net/tcp6 ]] && tcp_files+=(/proc/net/tcp6)
    if [[ ${#tcp_files[@]} -gt 0 ]]; then
      local hex_port=""
      hex_port="$(printf '%04X' "$port" 2>/dev/null || true)"
      if [[ -n "$hex_port" ]]; then
        if awk -v hp=":${hex_port}$" 'FNR>1 && $4=="0A" && toupper($2) ~ hp { found=1; exit } END { exit !found }' "${tcp_files[@]}" 2>/dev/null; then
          listening="1"
        fi
      fi
    fi
  fi

  if [[ "$listening" == "0" ]]; then
    printf '%s' ""
    return 0
  fi

  proc_name="$(sanitize_error_detail "$proc_name")"
  if [[ -z "$proc_name" ]]; then
    proc_name="unknown"
  fi
  printf '%s' "$proc_name"
}

check_port_available_before_install() {
  local port="$1"
  local owner=""
  owner="$(detect_port_owner "$port")"
  if [[ -z "$owner" ]]; then
    return 0
  fi

  if [[ "$owner" == "nginx" ]]; then
    if [[ -f "$INIT_MARKER" ]] || grep -qs 'Managed by CairnOS setup-cairn-egress.sh' "$NGINX_CONF" 2>/dev/null; then
      log "Port ${port} is held by existing CairnOS-managed nginx; continuing idempotent setup."
      return 0
    fi
  fi

  die_with_code "ERR_PORT_443_BUSY" "$owner" \
    "Port ${port} is already in use by '${owner}' (non-CairnOS service). Stop it first (e.g. systemctl stop ${owner}) or specify another port with --egress-port."
}

detect_apt_lock_holder() {
  local lock_files=(
    "/var/lib/dpkg/lock-frontend"
    "/var/lib/dpkg/lock"
    "/var/lib/apt/lists/lock"
    "/var/cache/apt/archives/lock"
  )
  local lf="" pid="" comm=""

  local checked_by_tool="0"
  if command -v fuser >/dev/null 2>&1; then
    checked_by_tool="1"
    for lf in "${lock_files[@]}"; do
      if [[ -e "$lf" ]]; then
        pid="$(fuser "$lf" 2>/dev/null | awk '{print $1}' | tr -cd '0-9' || true)"
        if [[ -n "$pid" ]]; then
          comm="$(cat "/proc/${pid}/comm" 2>/dev/null | tr -d '\r\n' || true)"
          comm="$(sanitize_error_detail "$comm")"
          printf '%s' "${comm:-dpkg-lock}"
          return 0
        fi
      fi
    done
  fi

  if command -v lsof >/dev/null 2>&1; then
    checked_by_tool="1"
    for lf in "${lock_files[@]}"; do
      if [[ -e "$lf" ]]; then
        comm="$(lsof -F c "$lf" 2>/dev/null | awk '/^c/{print substr($0,2); exit}' || true)"
        if [[ -n "$comm" ]]; then
          comm="$(sanitize_error_detail "$comm")"
          printf '%s' "${comm:-dpkg-lock}"
          return 0
        fi
      fi
    done
  fi

  if [[ "$checked_by_tool" == "1" ]]; then
    printf '%s' ""
    return 0
  fi

  local pdir="" pcomm=""
  for pdir in /proc/[0-9]*; do
    [[ -r "${pdir}/comm" ]] || continue
    pcomm="$(cat "${pdir}/comm" 2>/dev/null | tr -d '\r\n' || true)"
    case "$pcomm" in
      apt|apt-get|dpkg|unattended-upgr|apt.systemd.dai)
        printf '%s' "$(sanitize_error_detail "$pcomm")"
        return 0
        ;;
    esac
  done

  printf '%s' ""
  return 0
}

wait_for_apt_locks() {
  local max_wait="${CAIRN_APT_LOCK_TIMEOUT:-30}"
  case "$max_wait" in ''|*[!0-9]*) max_wait=30 ;; esac
  local elapsed=0
  local holder=""

  while true; do
    holder="$(detect_apt_lock_holder)"
    if [[ -z "$holder" ]]; then
      return 0
    fi
    if [[ "$elapsed" -ge "$max_wait" ]]; then
      die_with_code "ERR_APT_LOCK" "$holder" \
        "apt/dpkg lock held by '${holder}' for over ${max_wait}s (common during first-boot unattended-upgrades); wait 1 minute and retry."
    fi
    if [[ "$elapsed" -eq 0 ]]; then
      log "Waiting for apt/dpkg lock held by '${holder}' (up to ${max_wait}s)..."
    fi
    sleep 2
    elapsed=$(( elapsed + 2 ))
  done
}

install_native_packages() {
  log "1/5 Installing lightweight native packages (nginx, libnginx-mod-stream, squid, openssl, curl)"
  if command -v apt-get >/dev/null 2>&1; then
    wait_for_apt_locks
    export DEBIAN_FRONTEND=noninteractive
    local apt_err="${TMP_DIR}/apt-err.log"
    rm -f "$apt_err"
    if ! apt-get -o DPkg::Lock::Timeout=10 update -qq 2>"$apt_err"; then
      if grep -Eqi 'Could not get lock|Unable to acquire the dpkg|Waiting for cache lock|is another process using it' "$apt_err" 2>/dev/null; then
        die_with_code "ERR_APT_LOCK" "dpkg-lock" "apt-get update blocked by dpkg/apt lock; wait 1 minute and retry."
      fi
      cat "$apt_err" >&2 || true
      die_with_code "ERR_APT_FAILED" "apt-update" "apt-get update failed; check package mirror reachability and network."
    fi
    rm -f "$apt_err"
    if ! apt-get -o DPkg::Lock::Timeout=10 install -y --no-install-recommends \
      nginx libnginx-mod-stream squid openssl curl ca-certificates iproute2 >/dev/null 2>"$apt_err"; then
      if grep -Eqi 'Could not get lock|Unable to acquire the dpkg|Waiting for cache lock|is another process using it' "$apt_err" 2>/dev/null; then
        die_with_code "ERR_APT_LOCK" "dpkg-lock" "apt-get install blocked by dpkg/apt lock; wait 1 minute and retry."
      fi
      cat "$apt_err" >&2 || true
      die_with_code "ERR_APT_FAILED" "apt-install" "apt-get install failed for nginx/squid/openssl; check OS version and package mirrors."
    fi
    rm -f "$apt_err"
  else
    die_with_code "ERR_UNSUPPORTED_OS" "no-apt-get" "apt-get not found. This installer targets Debian 12+ / Ubuntu 22.04+/24.04."
  fi

  local req_cmd=""
  for req_cmd in nginx squid openssl curl sha256sum base64 systemctl; do
    if ! command -v "$req_cmd" >/dev/null 2>&1; then
      die_with_code "ERR_APT_FAILED" "$req_cmd" "Missing required command after package installation: ${req_cmd}"
    fi
  done

  BASIC_NCSA_AUTH="$(detect_basic_ncsa_auth || true)"
  if [[ -z "$BASIC_NCSA_AUTH" ]]; then
    die_with_code "ERR_APT_FAILED" "basic_ncsa_auth" "Squid basic_ncsa_auth helper not found under /usr/lib/squid, /usr/lib/squid3, or /usr/libexec/squid."
  fi

  detect_service_users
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

detect_local_outgoing_ipv4() {
  local ip_cmd=""
  if command -v ip >/dev/null 2>&1; then
    ip_cmd="$(command -v ip)"
  elif [[ -x /usr/sbin/ip ]]; then
    ip_cmd="/usr/sbin/ip"
  elif [[ -x /sbin/ip ]]; then
    ip_cmd="/sbin/ip"
  else
    return 1
  fi

  local probe=""
  local route_pair=""
  local dev_val=""
  local ip_val=""
  for probe in 1.1.1.1 8.8.8.8; do
    route_pair="$("$ip_cmd" -4 route get "$probe" 2>/dev/null | awk '{dev=""; src=""; for(i=1;i<=NF;i++){if($i=="dev" && (i+1)<=NF) dev=$(i+1); if($i=="src" && (i+1)<=NF) src=$(i+1);} if(src!="") {print dev " " src; exit}}' || true)"
    dev_val="$(printf '%s' "$route_pair" | awk '{print $1}')"
    ip_val="$(printf '%s' "$route_pair" | awk '{print $2}' | tr -d '[:space:]')"
    # Reject virtual, tunnel, mesh, and loopback interfaces so ephemeral VPN/EasyTier DHCP IPs are never pinned.
    if [[ -n "$dev_val" && "$dev_val" =~ ^(lo|tun|utun|tap|easytier|et[0-9]|wg|tailscale|docker|br-|veth) ]]; then
      continue
    fi
    if [[ "$ip_val" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      local o1="" o2="" o3="" o4=""
      IFS='.' read -r o1 o2 o3 o4 <<EOF
${ip_val}
EOF
      if [[ "$o1" =~ ^(0|[1-9][0-9]*)$ && "$o2" =~ ^(0|[1-9][0-9]*)$ && "$o3" =~ ^(0|[1-9][0-9]*)$ && "$o4" =~ ^(0|[1-9][0-9]*)$ ]] \
        && [[ "$o1" -le 255 && "$o2" -le 255 && "$o3" -le 255 && "$o4" -le 255 ]] \
        && [[ "$o1" -ne 0 && "$o1" -ne 127 ]] \
        && ! [[ "$o1" -eq 169 && "$o2" -eq 254 ]]; then
        printf '%s' "$ip_val"
        return 0
      fi
    fi
  done

  return 1
}

configure_ufw_if_active() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow "${GATEWAY_PORT}/tcp" comment "CairnOS Egress Gateway TLS" >/dev/null 2>&1 || true
  fi
}

configure_squid_systemd_limits() {
  if [[ ! -d /etc/systemd/system ]] && ! command -v systemctl >/dev/null 2>&1; then
    return 0
  fi
  mkdir -p /etc/systemd/system/squid.service.d
  cat > /etc/systemd/system/squid.service.d/limits.conf <<'LIMITSEOF'
[Service]
LimitNOFILE=16384
LIMITSEOF
  chmod 0644 /etc/systemd/system/squid.service.d/limits.conf
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
}

ensure_cred_dir_permissions() {
  mkdir -p "$CRED_DIR" "$CERT_DIR"
  if [[ "$SQUID_GROUP" != "root" ]]; then
    # Allow only squid's unprivileged group to traverse CRED_DIR to read 0640 squid.passwd;
    # no list permission (no 'r') and all secrets/keys inside remain strictly 0600 root:root.
    chown "root:${SQUID_GROUP}" "$CRED_DIR"
    chmod 0710 "$CRED_DIR"
  else
    chown root:root "$CRED_DIR"
    chmod 0700 "$CRED_DIR"
  fi
  chown root:root "$CERT_DIR"
  chmod 0700 "$CERT_DIR"
}

write_gateway_configs() {
  local host="$1"
  local port="$2"
  local user="$3"
  local pass="$4"

  ensure_cred_dir_permissions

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
      -keyout "${CERT_DIR}/server.key" \
      -out "${CERT_DIR}/server.crt" \
      -days 3650 \
      -subj "/CN=${host}/O=Cairn Enterprise Egress Gateway" \
      -addext "subjectAltName=${san_entry}" >/dev/null 2>&1
  )
  chown root:root "${CERT_DIR}/server.key" "${CERT_DIR}/server.crt"
  chmod 0600 "${CERT_DIR}/server.key"
  chmod 0644 "${CERT_DIR}/server.crt"

  # 2. Extract 64-char lowercase DER SHA-256 fingerprint
  TLS_PIN="$(openssl x509 -in "${CERT_DIR}/server.crt" -outform der | sha256sum | awk '{print $1}' | tr 'A-F' 'a-f')"
  if [[ ! "$TLS_PIN" =~ ^[0-9a-f]{64}$ ]]; then
    die_with_code "ERR_TLS_PIN" "x509-sha256" "Failed to compute 64-char DER SHA-256 TLS certificate pin."
  fi

  # 3. Write SHA-512 crypt Basic Auth file for native Squid (0640 root:proxy)
  local pass_hash
  pass_hash="$(printf '%s\n' "$pass" | openssl passwd -6 -stdin)"
  (
    umask 077
    printf '%s:%s\n' "$user" "$pass_hash" > "$SQUID_PASSWD_FILE"
  )
  chown "root:${SQUID_GROUP}" "$SQUID_PASSWD_FILE"
  chmod 0640 "$SQUID_PASSWD_FILE"

  if [[ "$SQUID_USER" != "root" ]]; then
    if ! su -s /bin/sh "$SQUID_USER" -c "test -r '${SQUID_PASSWD_FILE}'" >/dev/null 2>&1; then
      die "Unprivileged squid user '${SQUID_USER}' cannot read ${SQUID_PASSWD_FILE}; aborting."
    fi
  fi

  # 4. Write custom anti-407 health check template for Squid
  mkdir -p "$(dirname "$SQUID_ERR_TEMPLATE")"
  cat > "$SQUID_ERR_TEMPLATE" <<'HEALTHEOF'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>Enterprise Gateway Health</title></head>
<body><h1>Enterprise Service Gateway</h1><p>Enterprise service gateway is operational.</p></body>
</html>
HEALTHEOF
  chmod 0644 "$SQUID_ERR_TEMPLATE"

  # 5. Prepare Squid log directory and backup original squid.conf (first run only)
  mkdir -p /var/log/squid
  chown -R "${SQUID_USER}:${SQUID_GROUP}" /var/log/squid

  if [[ -f "$SQUID_CONF" && ! -f "${SQUID_CONF}.cairn-orig" ]]; then
    cp -a "$SQUID_CONF" "${SQUID_CONF}.cairn-orig"
  fi

  local outgoing_ipv4=""
  outgoing_ipv4="$(detect_local_outgoing_ipv4 || true)"
  local squid_outgoing_line="# tcp_outgoing_address omitted (no local IPv4 default route detected)"
  if [[ -n "$outgoing_ipv4" ]]; then
    squid_outgoing_line="tcp_outgoing_address ${outgoing_ipv4}"
  fi

  cat > "$SQUID_CONF" <<SQUIDEOF
# Managed by CairnOS setup-cairn-egress.sh (native loopback-only Squid)
http_port 127.0.0.1:3128
max_filedescriptors 8192

auth_param basic program ${BASIC_NCSA_AUTH} ${SQUID_PASSWD_FILE}
auth_param basic children 20 startup=10 idle=5
auth_param basic realm Cairn Enterprise Egress Gateway
auth_param basic credentialsttl 2 hours

acl method_connect method CONNECT
acl authenticated proxy_auth REQUIRED

# Return custom health HTML on non-CONNECT probes; never expose 407 Proxy Authentication Required
deny_info ERR_CAIRN_GATEWAY_HEALTH method_connect
http_access deny !method_connect

# Allow authenticated CONNECT tunnels only
http_access allow method_connect authenticated
http_access deny all

# Prefer pure IPv4 egress on local interface (works on direct-IP and NAT VPS; avoids obsolete dns_v4_first)
# and disable ICMPv6 pinger SendEcho storms
${squid_outgoing_line}
pinger_enable off

# Hide proxy headers/version and disable disk cache
httpd_suppress_version_string on
via off
forwarded_for delete
cache deny all
access_log daemon:/var/log/squid/access.log
cache_log /var/log/squid/cache.log
SQUIDEOF
  chmod 0644 "$SQUID_CONF"

  if ! squid -k parse >/dev/null 2>&1; then
    die "squid -k parse failed; check ${SQUID_CONF}"
  fi

  # 6. Detect Nginx stream module safely (prevent duplicate load_module error)
  local stream_module_line=""
  if grep -Rqs 'ngx_stream_module' /etc/nginx/modules-enabled/ 2>/dev/null; then
    stream_module_line="include /etc/nginx/modules-enabled/*.conf;"
  elif [[ -f /usr/lib/nginx/modules/ngx_stream_module.so ]]; then
    stream_module_line="load_module /usr/lib/nginx/modules/ngx_stream_module.so;"
  elif [[ -f /usr/lib64/nginx/modules/ngx_stream_module.so ]]; then
    stream_module_line="load_module /usr/lib64/nginx/modules/ngx_stream_module.so;"
  else
    die "Nginx stream module not found. Ensure libnginx-mod-stream is installed."
  fi

  if [[ -f "$NGINX_CONF" && ! -f "${NGINX_CONF}.cairn-orig" ]]; then
    cp -a "$NGINX_CONF" "${NGINX_CONF}.cairn-orig"
  fi

  cat > "$NGINX_CONF" <<NGINXEOF
# Managed by CairnOS setup-cairn-egress.sh (native dedicated TLS stream gateway)
user ${NGINX_USER};
worker_processes auto;
worker_rlimit_nofile 8192;
pid /run/nginx.pid;
${stream_module_line}

events {
    worker_connections 4096;
}

http {
    server_tokens off;
    access_log /var/log/nginx/access.log;
    error_log /var/log/nginx/error.log warn;
    limit_req_zone \$binary_remote_addr zone=egress_req_limit:10m rate=5r/s;
    limit_req_status 429;

    server {
        listen 127.0.0.1:18080;
        limit_req zone=egress_req_limit burst=10 nodelay;

        location / {
            default_type text/html;
            return 200 '<!DOCTYPE html><html><head><meta charset="utf-8"><title>Enterprise Gateway</title></head><body><h1>200 OK</h1><p>Enterprise service gateway is operational.</p></body></html>\n';
        }
    }
}

stream {
    limit_conn_zone \$binary_remote_addr zone=egress_conn_limit:10m;

    server {
        listen ${port} ssl;
        limit_conn egress_conn_limit 512;

        ssl_certificate     ${CERT_DIR}/server.crt;
        ssl_certificate_key ${CERT_DIR}/server.key;
        ssl_protocols       TLSv1.2 TLSv1.3;
        ssl_ciphers         HIGH:!aNULL:!MD5;
        ssl_session_cache   shared:SSL:10m;
        ssl_session_timeout 10m;

        proxy_connect_timeout 10s;
        proxy_timeout         300s;
        proxy_pass            127.0.0.1:3128;
    }
}
NGINXEOF
  chmod 0644 "$NGINX_CONF"

  if ! nginx -t >/dev/null 2>&1; then
    die "nginx -t failed; check ${NGINX_CONF}"
  fi
}

write_credential_files() {
  local label="$1"
  local host="$2"
  local port="$3"
  local user="$4"
  local pass="$5"
  local pin="$6"

  ensure_cred_dir_permissions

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
  chown root:root "$IMPORT_URI_FILE" "$CREDENTIALS_FILE" "$META_ENV_FILE"
  chmod 0600 "$IMPORT_URI_FILE" "$CREDENTIALS_FILE" "$META_ENV_FILE"
}

get_service_state() {
  local svc="$1"
  local st=""
  st="$(systemctl is-active "$svc" 2>/dev/null || true)"
  st="$(printf '%s' "$st" | tr -d '\r\n"')"
  printf '%s' "${st:-inactive}"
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

  log "5/5 Running 4 local health checks (systemd services, port listen, anti-407 probe, authenticated CONNECT)"

  local nginx_state="inactive"
  local squid_state="inactive"
  local port_listen="false"
  local i=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    nginx_state="$(get_service_state nginx)"
    squid_state="$(get_service_state squid)"
    if [[ "$nginx_state" == "active" && "$squid_state" == "active" ]] && check_port_listen "$port"; then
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
    --cacert "${CERT_DIR}/server.crt" \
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
        --proxy-cacert "${CERT_DIR}/server.crt" \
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

  local esc_host esc_pin esc_cred esc_ngx esc_sqd
  esc_host="$(json_escape "$host")"
  esc_pin="$(json_escape "$pin")"
  esc_cred="$(json_escape "$IMPORT_URI_FILE")"
  esc_ngx="$(json_escape "$nginx_state")"
  esc_sqd="$(json_escape "$squid_state")"

  printf 'JSON_REPORT={"public_ip":"%s","port":%s,"tls_pin_sha256":"%s","nginx":"%s","squid":"%s","port_listen":%s,"no_407_ok":%s,"auth_ok":%s,"cred_file":"%s"}\n' \
    "$esc_host" "$port" "$esc_pin" "$esc_ngx" "$esc_sqd" "$port_listen" "$no_407_ok" "$auth_ok" "$esc_cred"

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
  Credential Dir    : ${CRED_DIR} (certs 0700; secrets 0600; squid.passwd 0640)
  External Port     : TCP ${GATEWAY_PORT} (native Nginx stream TLS 1.2/1.3)
  Internal Proxy    : 127.0.0.1:3128 (native Squid loopback-only) + 127.0.0.1:18080 (health)
  Gateway Label     : ${GATEWAY_LABEL}
  Public Host       : ${PUBLIC_HOST:-auto-detect IPv4}
  Print URI Stdout  : ${PRINT_URI} (0 = redacted by default)
  Native Services   : nginx.service + squid.service (Docker-free, ~8MB apt packages)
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
  check_port_available_before_install "$GATEWAY_PORT"
  install_native_packages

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
    if [[ -z "$TLS_PIN" && -r "${CERT_DIR}/server.crt" ]]; then
      TLS_PIN="$(openssl x509 -in "${CERT_DIR}/server.crt" -outform der | sha256sum | awk '{print $1}' | tr 'A-F' 'a-f')"
    fi
    if [[ -z "$PUBLIC_HOST" ]]; then
      PUBLIC_HOST="$(detect_public_ip || true)"
      [[ -n "$PUBLIC_HOST" ]] || PUBLIC_HOST="127.0.0.1"
    fi
    log "3/5 Validating existing configs, ensuring UFW rule (if active), and restarting squid + nginx"
    if ! squid -k parse >/dev/null 2>&1; then
      die "squid -k parse failed on existing ${SQUID_CONF}; run with --rotate to regenerate."
    fi
    if ! nginx -t >/dev/null 2>&1; then
      die "nginx -t failed on existing ${NGINX_CONF}; run with --rotate to regenerate."
    fi
    configure_squid_systemd_limits
    configure_ufw_if_active
    systemctl enable squid nginx >/dev/null 2>&1
    systemctl restart squid nginx
    log "4/5 Skipping credential regeneration (idempotent mode)"
  else
    log "2/5 Resolving public host and generating 24-char credentials + 10-year X.509 certificate"
    if [[ -z "$PUBLIC_HOST" ]]; then
      PUBLIC_HOST="$(detect_public_ip || true)"
    fi
    if [[ -z "$PUBLIC_HOST" ]]; then
      die_with_code "ERR_NO_IPV4_ROUTE" "public-ipv4" "Failed to auto-detect public IPv4. Please re-run with --host PUBLIC_IP_OR_DOMAIN."
    fi
    validate_host "$PUBLIC_HOST"

    proxy_user="cairn_$(openssl rand -hex 3)"
    proxy_pass="$(openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | cut -c1-24)"
    if [[ "${#proxy_pass}" -lt 24 ]]; then
      proxy_pass="$(openssl rand -hex 16 | cut -c1-24)"
    fi

    log "3/5 Writing hardened native Squid (127.0.0.1:3128) and Nginx (TLS ${GATEWAY_PORT}) configs"
    write_gateway_configs "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass"
    configure_squid_systemd_limits
    configure_ufw_if_active

    log "4/5 Enabling and restarting squid + nginx and writing 0600 credentials under ${CRED_DIR}"
    systemctl enable squid nginx >/dev/null 2>&1
    systemctl restart squid nginx
    write_credential_files "$GATEWAY_LABEL" "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass" "$TLS_PIN"
    (
      umask 077
      touch "$INIT_MARKER"
    )
    chown root:root "$INIT_MARKER"
    chmod 0600 "$INIT_MARKER"
  fi

  run_self_checks "$PUBLIC_HOST" "$GATEWAY_PORT" "$proxy_user" "$proxy_pass" "$TLS_PIN"
}

if [[ "${CAIRN_EGRESS_LIB_ONLY:-0}" != "1" ]]; then
  main "$@"
fi
