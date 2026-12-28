#!/usr/bin/env bash
# ==============================================================================
# EasyTier Private Relay — Unified Domestic/Global Turnkey Installer
# Target OS : Debian 12+ / Ubuntu 22.04+ (x86_64 / aarch64)
# Idempotent: Safe to re-run for upgrades or config updates
# Security  : Enforces --whitelist OR --private-network (never runs open relay)
# ==============================================================================
set -euo pipefail

# Defaults
WHITELIST_RAW=""
WHITELIST_TOKENS=()
PRIVATE_NETWORK=""
PRIVATE_SECRET=""
RELAY_HOSTNAME=""
PORT="11010"
WS_PORT=""
RPC_PORT="15898"
BPS_LIMIT=""
ET_VERSION="2.6.4"
REGION_MODE="auto"
DRY_RUN="0"

# Paths (isolated under /opt/easytier so co-hosting compute agents never clashes)
CONFIG_DIR="${EDGE_RELAY_CONFIG_DIR:-/etc/edge-relay}"
ENV_FILE="${CONFIG_DIR}/easytier.env"
WATCHDOG_ENV="${CONFIG_DIR}/watchdog.env"
ET_INSTALL_DIR="${EDGE_RELAY_INSTALL_DIR:-/opt/easytier}"
ET_BIN="${ET_INSTALL_DIR}/easytier-core"
ET_CLI="${ET_INSTALL_DIR}/easytier-cli"
WATCHDOG_BIN="/usr/local/bin/edge-relay-watchdog.sh"
SERVICE_FILE="/etc/systemd/system/easytier-relay.service"
WATCHDOG_SERVICE_FILE="/etc/systemd/system/edge-relay-watchdog.service"
WATCHDOG_TIMER_FILE="/etc/systemd/system/edge-relay-watchdog.timer"
SYSCTL_FILE="/etc/sysctl.d/99-edge-relay.conf"
F2B_JAIL_FILE="/etc/fail2ban/jail.d/sshd-edge-relay.local"

PROC_MEMINFO="${EDGE_PROC_MEMINFO:-/proc/meminfo}"
PROC_SWAPS="${EDGE_PROC_SWAPS:-/proc/swaps}"
FSTAB_PATH="${EDGE_FSTAB_PATH:-/etc/fstab}"
SWAPFILE_PATH="${EDGE_SWAPFILE_PATH:-/swapfile-edge}"

TMP_DIR=""
DETECTED_REGION=""
DOWNLOAD_SOURCE="reused"

log() {
  printf '\n[edge-relay] %s\n' "$*"
}

warn() {
  printf '[WARN] %s\n' "$*" >&2
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR:-}" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: sudo bash setup-relay.sh [OPTIONS]

Unified domestic/global EasyTier private relay installer & upgrader.
Idempotent and safe to re-run. Strictly refuses to start as an open public relay.

Required (choose ONE mode):
  --whitelist "<patterns>"      Recommended: relay only matching network names/wildcards
                                (e.g. "my-office-net" or "team-*"; supports comma/space separation).
                                Cloud host stores ZERO network secrets.
  --private-network "<name>"    Optional single-network private mode (--private-mode true).
  --private-secret "<secret>"   Required with --private-network. Stored in 0600 env file,
                                injected via systemd EnvironmentFile= (never on CLI).

Optional:
  --hostname "<name>"           Relay node hostname (default: edge-relay-<short-hostname>)
  --port <port>                 Primary TCP+UDP listen port (default: 11010)
  --ws-port <port>              Optional WebSocket listen port (ws://0.0.0.0:<port>; off by default)
  --rpc-port <port>             Local-only RPC portal port (default: 15898, avoids 15888/15890)
  --bps-limit <bytes_per_sec>   Optional foreign relay bandwidth cap (--foreign-relay-bps-limit)
  --version <ver>               EasyTier version (default: 2.6.4)
  --region <auto|cn|global>     Download mirror strategy (default: auto)
  --dry-run                     Print detection results & execution plan without modifying system
  -h, --help                    Show this help message
EOF
}

require_arg() {
  if [[ $# -lt 2 || -z "${2:-}" ]]; then
    die "Missing value for argument: $1"
  fi
}

validate_no_newlines() {
  local label="$1"
  local val="$2"
  case "$val" in
    *$'\n'*|*$'\r'*)
      die "Argument ${label} contains illegal newline characters."
      ;;
  esac
}

validate_safe_cli_token() {
  local label="$1"
  local val="$2"
  validate_no_newlines "$label" "$val"
  case "$val" in
    -*)
      die "Argument ${label} must not start with '-': ${val}"
      ;;
    *\"*|*\'*|*\\*|*%*|*\$*|*\`*|*[[:cntrl:]]*)
      die "Argument ${label} contains forbidden characters: ${val}"
      ;;
  esac
}

validate_port() {
  local label="$1"
  local val="$2"
  if [[ ! "$val" =~ ^[0-9]+$ ]] || [[ "$val" -lt 1 || "$val" -gt 65535 ]]; then
    die "Invalid port for ${label}: '${val}' (expected 1-65535)"
  fi
}

validate_positive_int() {
  local label="$1"
  local val="$2"
  if [[ ! "$val" =~ ^[0-9]+$ ]] || [[ "$val" -le 0 ]]; then
    die "Invalid positive integer for ${label}: '${val}'"
  fi
}

redact_secret() {
  local raw="${1:-}"
  if [[ -z "$raw" ]]; then
    printf '%s' "(none)"
  else
    printf '%s' "****"
  fi
}

escape_systemd_env_val() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

rand_hex() {
  local n="${1:-16}"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$n"
  else
    od -An -tx1 -N "$n" /dev/urandom | tr -d ' \n'
  fi
}

get_unit_state() {
  local st=""
  st="$(systemctl is-active "$1" 2>/dev/null || true)"
  st="$(printf '%s' "$st" | head -n1 | tr -d '\r\n"')"
  printf '%s' "${st:-inactive}"
}

parse_whitelist_tokens() {
  local raw="$1"
  local had_noglob="0"
  case "$-" in
    *f*) had_noglob="1" ;;
  esac
  set -f

  local normalized
  normalized="$(printf '%s' "$raw" | tr ',' ' ')"
  local tok=""
  for tok in $normalized; do
    tok="$(printf '%s' "$tok" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    [[ -z "$tok" ]] && continue
    validate_safe_cli_token "--whitelist" "$tok"
    if [[ "$tok" =~ ^[\*\?]+$ ]]; then
      if [[ "$had_noglob" != "1" ]]; then set +f; fi
      die "Refusing overly broad wildcard '${tok}' in --whitelist (would act as an open public relay)."
    fi
    WHITELIST_TOKENS+=("$tok")
  done

  if [[ "$had_noglob" != "1" ]]; then
    set +f
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --whitelist)
        require_arg "$@"
        validate_no_newlines "$1" "$2"
        WHITELIST_RAW="${WHITELIST_RAW:+${WHITELIST_RAW} }$2"
        shift 2
        ;;
      --private-network)
        require_arg "$@"
        validate_no_newlines "$1" "$2"
        PRIVATE_NETWORK="$2"
        shift 2
        ;;
      --private-secret)
        require_arg "$@"
        validate_no_newlines "$1" "$2"
        PRIVATE_SECRET="$2"
        shift 2
        ;;
      --hostname)
        require_arg "$@"
        validate_safe_cli_token "$1" "$2"
        RELAY_HOSTNAME="$2"
        shift 2
        ;;
      --port)
        require_arg "$@"
        validate_port "$1" "$2"
        PORT="$2"
        shift 2
        ;;
      --ws-port)
        require_arg "$@"
        validate_port "$1" "$2"
        WS_PORT="$2"
        shift 2
        ;;
      --rpc-port)
        require_arg "$@"
        validate_port "$1" "$2"
        RPC_PORT="$2"
        shift 2
        ;;
      --bps-limit)
        require_arg "$@"
        validate_positive_int "$1" "$2"
        BPS_LIMIT="$2"
        shift 2
        ;;
      --version)
        require_arg "$@"
        validate_safe_cli_token "$1" "$2"
        ET_VERSION="${2#v}"
        shift 2
        ;;
      --region)
        require_arg "$@"
        REGION_MODE="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
        shift 2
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

validate_config() {
  # Enforce mandatory access-control redline
  if [[ -n "$WHITELIST_RAW" ]]; then
    parse_whitelist_tokens "$WHITELIST_RAW"
  fi

  local has_whitelist="0"
  local has_private="0"
  if [[ ${#WHITELIST_TOKENS[@]} -gt 0 ]]; then
    has_whitelist="1"
  fi
  if [[ -n "$PRIVATE_NETWORK" || -n "$PRIVATE_SECRET" ]]; then
    has_private="1"
  fi

  if [[ "$has_whitelist" == "0" && "$has_private" == "0" ]]; then
    die "Security redline: you MUST specify either --whitelist \"<network_names>\" OR (--private-network + --private-secret). Running an unrestricted public relay is forbidden."
  fi
  if [[ "$has_whitelist" == "1" && "$has_private" == "1" ]]; then
    die "Ambiguous mode: specify EITHER --whitelist OR (--private-network + --private-secret), not both."
  fi
  if [[ "$has_private" == "1" && ( -z "$PRIVATE_NETWORK" || -z "$PRIVATE_SECRET" ) ]]; then
    die "--private-network and --private-secret must both be provided together."
  fi

  if [[ "$REGION_MODE" != "auto" && "$REGION_MODE" != "cn" && "$REGION_MODE" != "global" ]]; then
    die "Invalid --region '${REGION_MODE}' (expected auto, cn, or global)."
  fi

  if [[ ! "$ET_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z._-]+)?$ ]]; then
    die "Invalid --version '${ET_VERSION}' (expected semver like 2.6.4)."
  fi

  if [[ -n "$WS_PORT" && "$WS_PORT" == "$PORT" ]]; then
    die "--ws-port (${WS_PORT}) must differ from --port (${PORT})."
  fi
  if [[ "$RPC_PORT" == "$PORT" || ( -n "$WS_PORT" && "$RPC_PORT" == "$WS_PORT" ) ]]; then
    die "--rpc-port (${RPC_PORT}) must differ from --port and --ws-port."
  fi

  if [[ -z "$RELAY_HOSTNAME" ]]; then
    local short_host
    short_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo 'node')"
    short_host="$(printf '%s' "$short_host" | tr -cd 'A-Za-z0-9._-')"
    [[ -z "$short_host" ]] && short_host="node"
    RELAY_HOSTNAME="edge-relay-${short_host}"
  fi
  validate_safe_cli_token "--hostname" "$RELAY_HOSTNAME"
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

detect_region() {
  if [[ "$REGION_MODE" == "cn" || "$REGION_MODE" == "global" ]]; then
    DETECTED_REGION="$REGION_MODE"
    return 0
  fi
  if command -v curl >/dev/null 2>&1 && curl -fsSIL --connect-timeout 3 --max-time 3 "https://github.com" >/dev/null 2>&1; then
    DETECTED_REGION="global"
  else
    DETECTED_REGION="cn"
  fi
}

detect_public_ip() {
  local ip=""
  local urls=()
  if [[ "$DETECTED_REGION" == "cn" ]]; then
    urls=("https://myip.ipip.net/s" "https://api.ipify.org" "https://ifconfig.me/ip")
  else
    urls=("https://api.ipify.org" "https://ifconfig.me/ip" "https://ipv4.icanhazip.com")
  fi
  local u=""
  for u in "${urls[@]}"; do
    ip="$(curl -4fsS --connect-timeout 3 --max-time 4 "$u" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf '%s' "$ip"
      return 0
    fi
  done
  ip="$(ip -4 route get 223.5.5.5 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
  printf '%s' "${ip:-unknown}"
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
  # 2.2 GiB = 2306867 KiB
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

install_base_packages() {
  log "1/6 Installing base packages (curl, unzip, iproute2, fail2ban)"
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates unzip iproute2 fail2ban >/dev/null
    apt-get install -y -qq python3-systemd >/dev/null 2>&1 || true
  else
    warn "apt-get not found; assuming curl, unzip, iproute2, and fail2ban are already installed."
  fi
}

apply_sysctl_tuning() {
  log "2/6 Applying kernel network tuning (BBR, UDP buffers, ip_forward)"
  local bbr_supported="0"
  if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    bbr_supported="1"
  elif command -v modprobe >/dev/null 2>&1 && modprobe tcp_bbr >/dev/null 2>&1 && grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    bbr_supported="1"
  fi

  local tmp_sysctl="${TMP_DIR}/99-edge-relay.conf"
  {
    printf '# Managed by setup-relay.sh (idempotent)\n'
    if [[ "$bbr_supported" == "1" ]]; then
      printf 'net.core.default_qdisc = fq\n'
      printf 'net.ipv4.tcp_congestion_control = bbr\n'
    else
      warn "Kernel does not advertise tcp_bbr; skipping BBR sysctl keys."
    fi
    printf 'net.core.rmem_max = 16777216\n'
    printf 'net.core.wmem_max = 16777216\n'
    printf 'net.core.rmem_default = 2097152\n'
    printf 'net.core.wmem_default = 2097152\n'
    printf 'net.ipv4.ip_forward = 1\n'
    if [[ -e /proc/sys/net/netfilter/nf_conntrack_max ]]; then
      printf 'net.netfilter.nf_conntrack_max = 262144\n'
    fi
  } > "$tmp_sysctl"

  install -m 0644 "$tmp_sysctl" "$SYSCTL_FILE"
  sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || warn "sysctl -p reported partial settings (container kernel may restrict some keys)."
}

configure_fail2ban_and_firewall() {
  log "3/6 Hardening SSH with Fail2Ban (Debian 12 journald compatible)"
  local ssh_ports=()
  if command -v sshd >/dev/null 2>&1; then
    while IFS= read -r p; do
      [[ "$p" =~ ^[0-9]+$ ]] && ssh_ports+=("$p")
    done < <(sshd -T 2>/dev/null | awk '/^port /{print $2}' | sort -u)
  fi
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    local active_ssh_port
    active_ssh_port="$(printf '%s' "$SSH_CONNECTION" | awk '{print $4}')"
    [[ "$active_ssh_port" =~ ^[0-9]+$ ]] && ssh_ports+=("$active_ssh_port")
  fi
  if [[ ${#ssh_ports[@]} -eq 0 ]]; then
    ssh_ports=(22)
  fi

  local unique_ports_csv
  unique_ports_csv="$(printf '%s\n' "${ssh_ports[@]}" | sort -u | paste -sd, -)"

  if command -v fail2ban-server >/dev/null 2>&1; then
    local f2b_backend=""
    if [[ ! -f /var/log/auth.log ]] && command -v journalctl >/dev/null 2>&1; then
      f2b_backend="backend = systemd"
    fi
    mkdir -p /etc/fail2ban/jail.d
    cat > "$F2B_JAIL_FILE" <<EOF
[sshd]
enabled = true
${f2b_backend}
port = ${unique_ports_csv}
maxretry = 5
bantime = 1h
findtime = 10m
EOF
    chmod 0644 "$F2B_JAIL_FILE"
    systemctl enable --now fail2ban >/dev/null 2>&1 || warn "fail2ban enable failed"
    systemctl restart fail2ban >/dev/null 2>&1 || warn "fail2ban restart failed (check journalctl -u fail2ban)"
  else
    warn "fail2ban not installed; skipping SSH jail configuration."
  fi

  # If UFW is already active on the host, allow EasyTier relay ports so traffic isn't silently blocked
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow "${PORT}/tcp" comment "EasyTier Private Relay TCP" >/dev/null 2>&1 || true
    ufw allow "${PORT}/udp" comment "EasyTier Private Relay UDP" >/dev/null 2>&1 || true
    if [[ -n "$WS_PORT" ]]; then
      ufw allow "${WS_PORT}/tcp" comment "EasyTier Private Relay WS" >/dev/null 2>&1 || true
    fi
  fi
}

is_not_html_file() {
  local f="$1"
  if [[ ! -s "$f" ]]; then
    return 1
  fi
  if head -c 256 "$f" 2>/dev/null | grep -Eiq '<!doctype|<html|<head|<title'; then
    return 1
  fi
  return 0
}

install_easytier_binary() {
  local et_arch="$1"
  log "4/6 Installing EasyTier v${ET_VERSION} (${et_arch}, region=${DETECTED_REGION})"

  if [[ -x "$ET_BIN" ]]; then
    local current_ver=""
    current_ver="$("$ET_BIN" --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z._-]+)?' | head -n1 || true)"
    if [[ "$current_ver" == "$ET_VERSION" || "$current_ver" == "${ET_VERSION}-"* ]]; then
      DOWNLOAD_SOURCE="reused (v${current_ver})"
      log "Existing ${ET_BIN} already at v${current_ver}; skipping download."
      return 0
    fi
  fi

  local gh_url="https://github.com/EasyTier/EasyTier/releases/download/v${ET_VERSION}/easytier-linux-${et_arch}-v${ET_VERSION}.zip"
  local urls=()
  if [[ "$DETECTED_REGION" == "cn" ]]; then
    urls=(
      "https://gh-proxy.org/${gh_url}"
      "https://cdn.gh-proxy.com/${gh_url}"
      "${gh_url}"
    )
  else
    urls=(
      "${gh_url}"
      "https://gh-proxy.org/${gh_url}"
      "https://cdn.gh-proxy.com/${gh_url}"
    )
  fi

  local downloaded=""
  local u=""
  for u in "${urls[@]}"; do
    local candidate="${TMP_DIR}/easytier.zip"
    rm -f "$candidate"
    log "Trying download: ${u}"
    if curl -fsSL --connect-timeout 8 --max-time 180 -o "$candidate" "$u" 2>/dev/null; then
      if is_not_html_file "$candidate" && unzip -tq "$candidate" >/dev/null 2>&1; then
        downloaded="$candidate"
        DOWNLOAD_SOURCE="$u"
        break
      else
        warn "Downloaded file from ${u} failed integrity/zip validation (likely HTML error page or truncated)."
      fi
    else
      warn "Download failed from ${u}, trying next mirror..."
    fi
  done

  [[ -n "$downloaded" ]] || die "Failed to download valid EasyTier v${ET_VERSION} archive for ${et_arch} from all mirrors."

  local extract_dir="${TMP_DIR}/easytier-extract"
  mkdir -p "$extract_dir"
  unzip -oq "$downloaded" -d "$extract_dir"

  local core_found=""
  core_found="$(find "$extract_dir" -type f -name 'easytier-core' | head -n1 || true)"
  [[ -n "$core_found" ]] || die "easytier-core binary not found inside downloaded zip."
  is_not_html_file "$core_found" || die "Extracted easytier-core failed binary sanity check."

  mkdir -p "$ET_INSTALL_DIR"
  chmod 0755 "$ET_INSTALL_DIR"

  install -m 0755 "$core_found" "${ET_BIN}.new"
  if ! "${ET_BIN}.new" --version >/dev/null 2>&1; then
    rm -f "${ET_BIN}.new"
    die "Downloaded easytier-core is not executable on this host (architecture mismatch or corrupted binary)."
  fi
  mv -f "${ET_BIN}.new" "$ET_BIN"

  local cli_found=""
  cli_found="$(find "$extract_dir" -type f -name 'easytier-cli' | head -n1 || true)"
  if [[ -n "$cli_found" ]] && is_not_html_file "$cli_found"; then
    install -m 0755 "$cli_found" "${ET_CLI}.new"
    mv -f "${ET_CLI}.new" "$ET_CLI"
  fi
}

build_exec_start() {
  local cmd="\"${ET_BIN}\" --no-tun --hostname \"${RELAY_HOSTNAME}\""
  cmd="${cmd} --listeners \"tcp://0.0.0.0:${PORT}\" \"udp://0.0.0.0:${PORT}\""
  if [[ -n "$WS_PORT" ]]; then
    cmd="${cmd} \"ws://0.0.0.0:${WS_PORT}\""
  fi
  cmd="${cmd} --rpc-portal 127.0.0.1:${RPC_PORT} --rpc-portal-whitelist 127.0.0.1/32,::1/128"

  if [[ ${#WHITELIST_TOKENS[@]} -gt 0 ]]; then
    cmd="${cmd} --relay-network-whitelist"
    local tok=""
    for tok in "${WHITELIST_TOKENS[@]}"; do
      cmd="${cmd} \"${tok}\""
    done
  else
    cmd="${cmd} --private-mode true"
  fi

  if [[ -n "$BPS_LIMIT" ]]; then
    cmd="${cmd} --foreign-relay-bps-limit ${BPS_LIMIT}"
  fi
  printf '%s' "$cmd"
}

render_service_unit() {
  local exec_cmd="$1"

  cat <<EOF
[Unit]
Description=EasyTier Private Relay Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${ENV_FILE}
ExecStart=${exec_cmd}
Restart=always
RestartSec=3
LimitNOFILE=65535
MemoryMax=256M
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF
}

configure_relay_service_and_watchdog() {
  log "5/6 Configuring systemd service & 2-minute Watchdog"
  mkdir -p "$CONFIG_DIR"
  chmod 0700 "$CONFIG_DIR"

  if [[ -n "$PRIVATE_NETWORK" ]]; then
    local esc_net esc_sec
    esc_net="$(escape_systemd_env_val "$PRIVATE_NETWORK")"
    esc_sec="$(escape_systemd_env_val "$PRIVATE_SECRET")"
    (
      umask 077
      printf 'ET_NETWORK_NAME="%s"\nET_NETWORK_SECRET="%s"\n' "$esc_net" "$esc_sec" > "$ENV_FILE"
    )
    chmod 0600 "$ENV_FILE"
  else
    # Whitelist mode: store ZERO user secrets, but seal the relay's own local
    # EasyTier network with a random unguessable identity so default/"" is never exposed.
    if [[ ! -f "$ENV_FILE" ]] || ! grep -q '^ET_NETWORK_NAME="edge-relay-self-' "$ENV_FILE" 2>/dev/null; then
      local self_net self_sec
      self_net="edge-relay-self-$(rand_hex 8)"
      self_sec="$(rand_hex 16)"
      (
        umask 077
        printf 'ET_NETWORK_NAME="%s"\nET_NETWORK_SECRET="%s"\n' "$self_net" "$self_sec" > "$ENV_FILE"
      )
      chmod 0600 "$ENV_FILE"
    fi
  fi

  local exec_cmd
  exec_cmd="$(build_exec_start)"
  render_service_unit "$exec_cmd" > "$SERVICE_FILE"
  chmod 0644 "$SERVICE_FILE"

  # Write Watchdog environment & script
  (
    umask 077
    cat > "$WATCHDOG_ENV" <<EOF
RELAY_SERVICE=easytier-relay.service
RELAY_PORT=${PORT}
RELAY_WS_PORT=${WS_PORT}
EOF
  )
  chmod 0600 "$WATCHDOG_ENV"

  cat > "$WATCHDOG_BIN" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

WATCHDOG_ENV="/etc/edge-relay/watchdog.env"
RELAY_SERVICE="easytier-relay.service"
RELAY_PORT="11010"
RELAY_WS_PORT=""

if [[ -f "$WATCHDOG_ENV" ]]; then
  # shellcheck disable=SC1090
  source "$WATCHDOG_ENV"
fi

log_wd() {
  logger -t edge-relay-watchdog "$*" 2>/dev/null || true
  printf '[edge-relay-watchdog] %s\n' "$*"
}

check_health() {
  systemctl is-active --quiet "$RELAY_SERVICE" || return 1
  ss -H -ltn "sport = :${RELAY_PORT}" 2>/dev/null | grep -q . || return 1
  ss -H -lun "sport = :${RELAY_PORT}" 2>/dev/null | grep -q . || return 1
  if [[ -n "$RELAY_WS_PORT" ]]; then
    ss -H -ltn "sport = :${RELAY_WS_PORT}" 2>/dev/null | grep -q . || return 1
  fi
  return 0
}

if check_health; then
  exit 0
fi

log_wd "Health check failed for ${RELAY_SERVICE} (port ${RELAY_PORT}); restarting..."
systemctl restart "$RELAY_SERVICE" || true
sleep 2

if check_health; then
  log_wd "Recovered ${RELAY_SERVICE} successfully."
  exit 0
else
  log_wd "ERROR: ${RELAY_SERVICE} still unhealthy after restart!"
  exit 1
fi
EOF
  chmod 0755 "$WATCHDOG_BIN"

  cat > "$WATCHDOG_SERVICE_FILE" <<EOF
[Unit]
Description=EasyTier Relay Watchdog Probe & Self-Heal
After=easytier-relay.service

[Service]
Type=oneshot
ExecStart=${WATCHDOG_BIN}
EOF
  chmod 0644 "$WATCHDOG_SERVICE_FILE"

  cat > "$WATCHDOG_TIMER_FILE" <<EOF
[Unit]
Description=Run EasyTier Relay Watchdog every 2 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=2min
Unit=edge-relay-watchdog.service

[Install]
WantedBy=timers.target
EOF
  chmod 0644 "$WATCHDOG_TIMER_FILE"

  # Disable any superseded legacy *-relay-watchdog.timer unit so watchdogs do not overlap
  local legacy_timer=""
  for legacy_timer in /etc/systemd/system/*-relay-watchdog.timer; do
    [[ -f "$legacy_timer" && "$legacy_timer" != "$WATCHDOG_TIMER_FILE" ]] || continue
    systemctl disable --now "$(basename "$legacy_timer")" >/dev/null 2>&1 || true
  done

  systemctl daemon-reload
  systemctl enable --now easytier-relay.service
  systemctl restart easytier-relay.service
  systemctl enable --now edge-relay-watchdog.timer
}

print_health_report() {
  log "6/6 Running post-install self-check & health report"

  local i=0
  local tcp_ok="false"
  local udp_ok="false"
  local ws_ok="n/a"
  while [[ $i -lt 5 ]]; do
    ss -H -ltn "sport = :${PORT}" 2>/dev/null | grep -q . && tcp_ok="true" || tcp_ok="false"
    ss -H -lun "sport = :${PORT}" 2>/dev/null | grep -q . && udp_ok="true" || udp_ok="false"
    if [[ -n "$WS_PORT" ]]; then
      ss -H -ltn "sport = :${WS_PORT}" 2>/dev/null | grep -q . && ws_ok="true" || ws_ok="false"
    fi
    if [[ "$tcp_ok" == "true" && "$udp_ok" == "true" && ( "$ws_ok" == "n/a" || "$ws_ok" == "true" ) ]]; then
      break
    fi
    sleep 1
    i=$(( i + 1 ))
  done

  local public_ip et_ver svc_state bbr_cc swap_state f2b_state wd_state relay_mode peer_uris
  public_ip="$(detect_public_ip | head -n1 | tr -d '\r\n"')"
  et_ver="$("$ET_BIN" --version 2>/dev/null | head -n1 | tr -d '\r\n' || echo "unknown")"
  svc_state="$(get_unit_state easytier-relay.service)"
  bbr_cc="$(head -n1 /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null | tr -d '\r\n"' || echo "unknown")"
  [[ -z "$bbr_cc" ]] && bbr_cc="unknown"
  if has_active_swap "$PROC_SWAPS"; then
    swap_state="$(swapon --show=NAME,SIZE --noheadings 2>/dev/null | tr '\n' ';' | sed 's/;$//' || echo "active")"
  else
    swap_state="none"
  fi
  f2b_state="$(get_unit_state fail2ban)"
  wd_state="$(get_unit_state edge-relay-watchdog.timer)"

  if [[ ${#WHITELIST_TOKENS[@]} -gt 0 ]]; then
    relay_mode="whitelist (${WHITELIST_TOKENS[*]})"
  else
    relay_mode="private-mode (network=${PRIVATE_NETWORK}, secret=$(redact_secret "$PRIVATE_SECRET"))"
  fi

  peer_uris="udp://${public_ip}:${PORT},tcp://${public_ip}:${PORT}"
  if [[ -n "$WS_PORT" ]]; then
    peer_uris="${peer_uris},ws://${public_ip}:${WS_PORT}"
  fi

  cat <<EOF

========================================================================
  EasyTier Private Relay — Health Report
========================================================================
  Public IPv4         : ${public_ip}
  Region / Mirror     : ${DETECTED_REGION} (${DOWNLOAD_SOURCE})
  Hostname            : ${RELAY_HOSTNAME}
  Relay Mode          : ${relay_mode}
  EasyTier Version    : ${et_ver} (${ET_BIN})
  Service Status      : ${svc_state} (easytier-relay.service)
  Port ${PORT} TCP      : ${tcp_ok}
  Port ${PORT} UDP      : ${udp_ok}
  WS Port             : ${WS_PORT:-disabled} (${ws_ok})
  Local RPC Portal    : 127.0.0.1:${RPC_PORT}
  TCP Congestion      : ${bbr_cc}
  Swap                : ${swap_state}
  Fail2Ban            : ${f2b_state}
  Watchdog Timer      : ${wd_state} (every 2m)
  Peer URIs           : ${peer_uris}
========================================================================
JSON_REPORT={"public_ip":"${public_ip}","region":"${DETECTED_REGION}","hostname":"${RELAY_HOSTNAME}","port":${PORT},"tcp_listen":${tcp_ok},"udp_listen":${udp_ok},"service":"${svc_state}","tcp_cc":"${bbr_cc}","fail2ban":"${f2b_state}","watchdog":"${wd_state}","peer_uris":"${peer_uris}"}
EOF

  if [[ "$svc_state" != "active" || "$tcp_ok" != "true" || "$udp_ok" != "true" ]]; then
    die "Self-check failed: service=${svc_state}, tcp=${tcp_ok}, udp=${udp_ok}. Inspect: journalctl -u easytier-relay -n 40"
  fi
}

print_dry_run() {
  local et_arch="$1"
  local exec_cmd
  exec_cmd="$(build_exec_start)"
  local mem_kb swap_plan
  mem_kb="$(parse_mem_total_kb "$PROC_MEMINFO")"
  if [[ "$mem_kb" =~ ^[0-9]+$ && "$mem_kb" -gt 0 && "$mem_kb" -le 2306867 ]] && ! has_active_swap "$PROC_SWAPS"; then
    swap_plan="create 2 GiB ${SWAPFILE_PATH} (RAM=$(( mem_kb / 1024 )) MiB <= 2.2 GiB, no active swap)"
  else
    swap_plan="skip (RAM or existing swap sufficient)"
  fi

  cat <<EOF
[DRY-RUN] EasyTier Private Relay Execution Plan
  Arch                : ${et_arch}
  Region Mode         : ${REGION_MODE} -> detected=${DETECTED_REGION}
  EasyTier Version    : v${ET_VERSION}
  Hostname            : ${RELAY_HOSTNAME}
  Install Dir         : ${ET_INSTALL_DIR} (isolated from /usr/local/bin/easytier-core)
  Listen Port         : TCP/UDP ${PORT}${WS_PORT:+ + WS ${WS_PORT}}
  Local RPC Portal    : 127.0.0.1:${RPC_PORT} (isolated from 15888/15890)
  BPS Limit           : ${BPS_LIMIT:-unlimited}
  Relay Mode          : $(if [[ ${#WHITELIST_TOKENS[@]} -gt 0 ]]; then echo "whitelist [${WHITELIST_TOKENS[*]}]"; else echo "private-mode [network=${PRIVATE_NETWORK}, secret=$(redact_secret "$PRIVATE_SECRET")]"; fi)
  Swap Plan           : ${swap_plan}
  Sysctl File         : ${SYSCTL_FILE} (BBR if supported, UDP 16MB buffers, ip_forward=1, nf_conntrack_max if loaded)
  Fail2Ban Jail       : ${F2B_JAIL_FILE} (auto systemd backend if /var/log/auth.log absent)
  Watchdog            : ${WATCHDOG_BIN} + ${WATCHDOG_TIMER_FILE} (every 2m)
  Rendered Unit Preview:
------------------------------------------------------------------------
$(render_service_unit "$exec_cmd")
------------------------------------------------------------------------
EOF
}

main() {
  parse_args "$@"
  validate_config

  local et_arch
  et_arch="$(detect_arch)"
  detect_region

  if [[ "$DRY_RUN" == "1" ]]; then
    print_dry_run "$et_arch"
    exit 0
  fi

  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Please run as root (or via sudo)."

  TMP_DIR="$(mktemp -d /tmp/edge-relay-setup.XXXXXX)"

  install_base_packages
  ensure_low_mem_swap
  apply_sysctl_tuning
  configure_fail2ban_and_firewall
  install_easytier_binary "$et_arch"
  configure_relay_service_and_watchdog
  print_health_report
}

if [[ "${EDGE_RELAY_LIB_ONLY:-0}" != "1" ]]; then
  main "$@"
fi
