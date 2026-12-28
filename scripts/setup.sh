#!/usr/bin/env bash
# ==============================================================================
# Edge Server Unified Controller (setup.sh)
# Orchestrates Private EasyTier Relay (--mode relay), Remote Linux Compute Agent
# (--mode compute), Deployed Health Check (--mode check / --check), and Read-Only
# Pre-Flight Check (--check-only) with SHA-256 verification and redacted JSON.
# Target OS : Debian 12+ / Ubuntu 22.04+/24.04 (x86_64 / aarch64), Bash 3.2+
# Security  : Zero plaintext passwords/tokens/URIs on stdout; single-line JSON_REPORT.
# ==============================================================================
set -euo pipefail

# Verified upstream SHA-256 checksums for sub-installers
RELAY_SCRIPT_NAME="setup-relay.sh"
RELAY_SCRIPT_SHA256="9377a9c89801eb3f0400cba343ad26f25928aeca6abfbb1607f94f6c7987b0fc"

COMPUTE_SCRIPT_NAME="install-compute-agent.sh"
COMPUTE_SCRIPT_SHA256="6f78cd5634081e14f6614325039cfd2a3e236f224792cd60bb231d4cd6e33631"

COS_BASE_URL="${EDGE_COS_BASE_URL:-https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/scripts}"
R2_BASE_URL="${EDGE_R2_BASE_URL:-https://dl.cairnos.net/scripts}"
GH_RAW_BASE_URL="${EDGE_GH_RAW_BASE_URL:-https://raw.githubusercontent.com/getcairnos/apps/main/scripts}"

COS_COMPUTE_BASE_URL="${EDGE_COS_COMPUTE_BASE_URL:-https://cairnos-1251061640.cos.ap-guangzhou.myqcloud.com/apps}"
R2_COMPUTE_BASE_URL="${EDGE_R2_COMPUTE_BASE_URL:-https://dl.cairnos.net/apps}"
GH_RAW_COMPUTE_BASE_URL="${EDGE_GH_RAW_COMPUTE_BASE_URL:-https://raw.githubusercontent.com/getcairnos/desktop/main/scripts}"

# Defaults
MODE=""
WHITELIST=""
HOSTNAME_VAL=""
RELAY_PORT="11010"
DRY_RUN="0"
CHECK_ONLY="0"
INTERACTIVE_TEST="0"

# Remote compute-agent pass-through parameters
ROUTER_URL=""
PAIR_CODE=""
HOST_TOKEN=""
NODE_NAME=""
BIND_IP=""
COMPUTE_PORT="18620"
MESH_NAME=""
MESH_SECRET=""
MESH_PEERS=()
MIRROR_URL=""

LOG_FILE="/tmp/edge-setup-all.log"
TMP_DIR=""
SETUP_START_EPOCH="$(date +%s 2>/dev/null || printf '0')"
DIAG_CODE=""
CACHED_ASN=""
CACHED_REGION=""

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
Usage: sudo bash setup.sh                                              # Interactive menu (TTY)
       sudo bash setup.sh --mode <relay|compute|check> [OPTIONS]
       bash setup.sh --check
       bash setup.sh --check-only

Unified Linux private relay & remote compute deployment controller (SHA-256 verified, redacted output).

Modes / Flags:
  --check                       Shortcut for --mode check (read-only <3s deployed service health check)
  --check-only                  Read-only 10s host pre-flight check (no root, no installs, no writes)
  --mode <mode>                 relay   = Private EasyTier Relay (LAN/site-to-site interconnect)
                                compute = Remote Linux Compute Agent + Private Mesh Join
                                check   = Read-only <3s deployed service health check

Conditional:
  --whitelist <NET_NAME>        Required for relay. Comma-separated network name(s).
                                Wildcards (* or ?) are strictly forbidden to prevent open relays.
  --router <URL>                Required for compute. Router URL (e.g. http://10.144.144.1).
  --pair-code <CODE>            Required for compute (or use --token).

Optional:
  --hostname <NAME>             Relay node hostname (default: edge-relay-<host>)
  --relay-port <PORT>           Relay TCP+UDP port (default: 11010)
  --token <TOKEN>               Existing HostToken for compute (alternative to --pair-code)
  --node-name <NAME>            Compute node display name (default: hostname)
  --bind <IP>                   Compute gateway private bind IP
  --port <PORT>                 Compute gateway local port (default: 18620)
  --mesh-name <NAME>            EasyTier mesh network name (paired with --mesh-secret)
  --mesh-secret <SECRET>        EasyTier mesh secret (never printed to stdout/logs)
  --mesh-peers <PEERS>          EasyTier peer URIs (comma-separated or repeatable)
  --mirror <URL>                Optional mirror override for compute-agent download
  --dry-run                     Validate options and print redacted plan without modifying system
  -h, --help                    Show this help message
EOF
}

require_arg() {
  if [[ $# -lt 2 || -z "${2:-}" ]]; then
    die "Missing value for argument: $1"
  fi
}

validate_no_ctrl() {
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

validate_whitelist() {
  local val="$1"
  validate_no_ctrl "--whitelist" "$val"
  case "$val" in
    *\**|*\?*)
      die "Wildcards (* or ?) are strictly forbidden in --whitelist to prevent open relay."
      ;;
    ,*|*,|*,,*)
      die "Argument --whitelist must not have leading, trailing, or consecutive commas: ${val}"
      ;;
    -*|*\"*|*\'*|*\\*|*\$*|*\`*|*\;*|*\|*|*\&*|*\<*|*\>*)
      die "Argument --whitelist contains forbidden characters: ${val}"
      ;;
  esac
  if [[ ! "$val" =~ ^[A-Za-z0-9._,-]+$ ]]; then
    die "Invalid --whitelist value: '${val}' (allowed: letters, digits, dot, underscore, hyphen, comma)"
  fi
  local old_ifs="$IFS"
  local tok=""
  local count=0
  IFS=','
  for tok in $val; do
    IFS="$old_ifs"
    if [[ -z "$tok" ]]; then
      die "Argument --whitelist contains an empty entry."
    fi
    case "$tok" in
      -*)
        die "Whitelist entry must not start with '-': ${tok}"
        ;;
    esac
    count=$(( count + 1 ))
    IFS=','
  done
  IFS="$old_ifs"
  if [[ "$count" -eq 0 ]]; then
    die "Argument --whitelist must contain at least one network name."
  fi
}

validate_hostname() {
  local val="$1"
  validate_no_ctrl "--hostname" "$val"
  case "$val" in
    -*|*-|.*|*.|*..*)
      die "Invalid --hostname value: '${val}'"
      ;;
  esac
  if [[ ! "$val" =~ ^[A-Za-z0-9.-]+$ ]] || [[ "${#val}" -gt 63 ]]; then
    die "Invalid --hostname value: '${val}' (max 63 chars, [A-Za-z0-9.-] only)"
  fi
}

validate_router_url() {
  local val="$1"
  validate_no_ctrl "--router" "$val"
  case "$val" in
    *\"*|*\'*|*\\*|*\$*|*\`*|*[[:space:]]*)
      die "Argument --router contains forbidden characters."
      ;;
  esac
  if ! printf '%s\n' "$val" | grep -Eq '^https?://(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+)(:[0-9]{1,5})?(/.*)?$'; then
    die "Invalid --router URL: '${val}' (expected http(s)://host[:port])"
  fi
}

validate_pair_code() {
  local val="$1"
  validate_no_ctrl "--pair-code" "$val"
  if [[ ! "$val" =~ ^[A-Za-z0-9-]{4,32}$ ]]; then
    die "Invalid --pair-code format."
  fi
}

validate_node_name() {
  local val="$1"
  validate_no_ctrl "--node-name" "$val"
  case "$val" in
    *\"*|*\'*|*\\*|*\$*|*\`*)
      die "Argument --node-name contains forbidden characters."
      ;;
  esac
  if [[ "${#val}" -gt 64 ]]; then
    die "Argument --node-name exceeds 64 characters."
  fi
}

validate_bind_ip() {
  local val="$1"
  validate_no_ctrl "--bind" "$val"
  if [[ ! "$val" =~ ^[0-9A-Fa-f.:]+$ ]]; then
    die "Invalid --bind IP address: '${val}'"
  fi
}

append_mesh_peers() {
  local raw="$1"
  validate_no_ctrl "--mesh-peers" "$raw"
  local had_noglob="0"
  case "$-" in
    *f*) had_noglob="1" ;;
  esac
  set -f
  local old_ifs="$IFS"
  local item=""
  IFS=','
  for item in $raw; do
    IFS="$old_ifs"
    item="$(printf '%s' "$item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [[ -z "$item" ]]; then
      IFS=','
      continue
    fi
    case "$item" in
      *\"*|*\'*|*\\*|*%*|*\$*|*\`*|*[[:space:]]*|*[[:cntrl:]]*)
        if [[ "$had_noglob" != "1" ]]; then set +f; fi
        die "Argument --mesh-peers contains forbidden characters: ${item}"
        ;;
    esac
    if ! printf '%s\n' "$item" | grep -Eq '^(tcp|udp|wg|ws|wss|quic)://(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+)(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=-]*)?$'; then
      if [[ "$had_noglob" != "1" ]]; then set +f; fi
      die "Invalid --mesh-peers URI: ${item}"
    fi
    MESH_PEERS+=("$item")
    IFS=','
  done
  IFS="$old_ifs"
  if [[ "$had_noglob" != "1" ]]; then
    set +f
  fi
}

redact_val() {
  if [[ -n "${1:-}" ]]; then
    printf '%s' "****"
  else
    printf '%s' "(not set)"
  fi
}

interactive_menu() {
  cat >&2 <<'EOF'
================================================================
Linux 服务器组网中继与体检向导
================================================================
  [1] 私有组网中继节点（EasyTier 中继，用于公司/家庭内网互联）[默认推荐]
  [2] 仅执行 10 秒只读环境体检（不修改系统）
  [3] 查看已部署服务运行状态（只读快检）

提示：如需接入「24×7 远端 Linux 算力节点」，请从路由器管理后台
「AI 服务 → 算力源与 Key」一键复制带一次性配对码的命令运行。
================================================================
EOF
  local choice=""
  printf '请选择部署模式 [1-3，直接回车默认 1]: ' >&2
  if ! IFS= read -r choice; then
    printf '\n' >&2
    die "Interactive input cancelled."
  fi
  choice="$(printf '%s' "$choice" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [[ -z "$choice" ]] && choice="1"

  case "$choice" in
    1)
      MODE="relay"
      ;;
    2)
      CHECK_ONLY="1"
      return 0
      ;;
    3)
      MODE="check"
      return 0
      ;;
    *)
      die "无效选项: '${choice}'（请输入 1-3，或直接回车选择默认项 1）"
      ;;
  esac

  if [[ "$MODE" == "relay" && -z "$WHITELIST" ]]; then
    local net_input=""
    printf '请输入组网名称（路由器「异地组网 → 网络名称」，禁填 * 或 ?）: ' >&2
    if ! IFS= read -r net_input; then
      printf '\n' >&2
      die "Interactive input cancelled."
    fi
    net_input="${net_input%$'\r'}"
    if [[ -z "$net_input" ]]; then
      die "组网名称不能为空。"
    fi
    validate_whitelist "$net_input"
    WHITELIST="$net_input"
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode)
        require_arg "$@"
        MODE="$2"
        shift 2
        ;;
      --whitelist)
        require_arg "$@"
        validate_whitelist "$2"
        WHITELIST="$2"
        shift 2
        ;;
      --hostname)
        require_arg "$@"
        validate_hostname "$2"
        HOSTNAME_VAL="$2"
        shift 2
        ;;
      --relay-port)
        require_arg "$@"
        validate_port "$1" "$2"
        RELAY_PORT="$2"
        shift 2
        ;;
      --router)
        require_arg "$@"
        validate_router_url "$2"
        ROUTER_URL="$2"
        shift 2
        ;;
      --pair-code)
        require_arg "$@"
        validate_pair_code "$2"
        PAIR_CODE="$2"
        shift 2
        ;;
      --token)
        require_arg "$@"
        validate_no_ctrl "$1" "$2"
        HOST_TOKEN="$2"
        shift 2
        ;;
      --node-name)
        require_arg "$@"
        validate_node_name "$2"
        NODE_NAME="$2"
        shift 2
        ;;
      --bind)
        require_arg "$@"
        validate_bind_ip "$2"
        BIND_IP="$2"
        shift 2
        ;;
      --port)
        require_arg "$@"
        validate_port "$1" "$2"
        COMPUTE_PORT="$2"
        shift 2
        ;;
      --mesh-name)
        require_arg "$@"
        validate_no_ctrl "$1" "$2"
        MESH_NAME="$2"
        shift 2
        ;;
      --mesh-secret)
        require_arg "$@"
        validate_no_ctrl "$1" "$2"
        MESH_SECRET="$2"
        shift 2
        ;;
      --mesh-peers)
        require_arg "$@"
        append_mesh_peers "$2"
        shift 2
        ;;
      --mirror)
        require_arg "$@"
        validate_no_ctrl "$1" "$2"
        MIRROR_URL="$2"
        shift 2
        ;;
      --dry-run)
        DRY_RUN="1"
        shift
        ;;
      --check-only)
        CHECK_ONLY="1"
        shift
        ;;
      --check)
        MODE="check"
        shift
        ;;
      --interactive-test)
        INTERACTIVE_TEST="1"
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1 (use --help for usage)"
        ;;
    esac
  done

  if [[ -z "$MODE" && "$CHECK_ONLY" != "1" ]]; then
    if [[ -t 0 || "$INTERACTIVE_TEST" == "1" ]]; then
      interactive_menu
    fi
  fi

  if [[ "$CHECK_ONLY" == "1" ]]; then
    return 0
  fi

  case "$MODE" in
    relay|compute|check) ;;
    "")
      die "Missing required argument: --mode <relay|compute|check> (or --check / --check-only)"
      ;;
    *)
      die "Invalid --mode: '${MODE}' (expected relay, compute, or check)"
      ;;
  esac

  if [[ "$MODE" == "relay" ]]; then
    if [[ -z "$WHITELIST" ]]; then
      die "--whitelist <NET_NAME> is required when --mode is 'relay'."
    fi
  fi

  if [[ "$MODE" == "compute" ]]; then
    if [[ -z "$ROUTER_URL" ]]; then
      die "--router <URL> is required when --mode is 'compute'."
    fi
    if [[ -z "$PAIR_CODE" && -z "$HOST_TOKEN" ]]; then
      die "--pair-code <CODE> (or --token <TOKEN>) is required when --mode is 'compute'."
    fi
    if [[ -n "$MESH_NAME" && -z "$MESH_SECRET" ]] || [[ -z "$MESH_NAME" && -n "$MESH_SECRET" ]]; then
      die "--mesh-name and --mesh-secret must be provided together."
    fi
  fi

  if [[ -z "$HOSTNAME_VAL" ]]; then
    local short_host=""
    short_host="$(hostname -s 2>/dev/null || hostname 2>/dev/null || printf 'node')"
    short_host="$(printf '%s' "$short_host" | tr -cd 'A-Za-z0-9-' | cut -c1-32)"
    [[ -z "$short_host" ]] && short_host="node"
    HOSTNAME_VAL="edge-relay-${short_host}"
  fi
}

calc_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  else
    die "Neither sha256sum nor shasum is available for integrity verification."
  fi
}

download_verified_from_urls() {
  local name="$1"
  local expected_sha="$2"
  local dest="$3"
  shift 3

  local u=""
  local actual_sha=""
  local first_line=""
  for u in "$@"; do
    rm -f "$dest"
    if ! curl -fsSL --connect-timeout 10 --max-time 45 "$u" -o "$dest" >> "$LOG_FILE" 2>&1; then
      printf '[setup.sh] mirror failed: %s\n' "$u" >> "$LOG_FILE"
      continue
    fi
    if [[ ! -s "$dest" ]]; then
      printf '[setup.sh] empty download from: %s\n' "$u" >> "$LOG_FILE"
      continue
    fi
    first_line="$(head -n 1 "$dest" 2>/dev/null | tr -d '\r' || true)"
    case "$first_line" in
      '#!'/*) ;;
      *)
        printf '[setup.sh] invalid shebang from %s: %s\n' "$u" "$first_line" >> "$LOG_FILE"
        continue
        ;;
    esac
    actual_sha="$(calc_sha256 "$dest")"
    if [[ "$actual_sha" == "$expected_sha" ]]; then
      printf '[setup.sh] verified %s (%s) from %s\n' "$name" "$actual_sha" "$u" >> "$LOG_FILE"
      chmod 0700 "$dest"
      return 0
    fi
    printf '[setup.sh] sha256 mismatch from %s (got=%s want=%s)\n' "$u" "$actual_sha" "$expected_sha" >> "$LOG_FILE"
  done

  rm -f "$dest"
  return 1
}

download_verified_script() {
  local name="$1"
  local expected_sha="$2"
  local dest="$3"

  download_verified_from_urls "$name" "$expected_sha" "$dest" \
    "${COS_BASE_URL}/${name}" \
    "${R2_BASE_URL}/${name}" \
    "${GH_RAW_BASE_URL}/${name}" \
    "https://gh-proxy.org/${GH_RAW_BASE_URL}/${name}" \
    "https://cdn.gh-proxy.com/${GH_RAW_BASE_URL}/${name}"
}

download_verified_compute_script() {
  local dest="$1"

  download_verified_from_urls "$COMPUTE_SCRIPT_NAME" "$COMPUTE_SCRIPT_SHA256" "$dest" \
    "${COS_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}" \
    "${R2_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}" \
    "${GH_RAW_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}" \
    "https://gh-proxy.org/${GH_RAW_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}" \
    "https://cdn.gh-proxy.com/${GH_RAW_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}"
}

fail_with_log_tail() {
  local msg="$1"
  printf '[ERROR] %s\n' "$msg" >&2
  if [[ -r "$LOG_FILE" ]]; then
    printf -- '--- Last 15 lines of %s ---\n' "$LOG_FILE" >&2
    tail -n 15 "$LOG_FILE" >&2 || true
  fi
  exit 1
}

json_escape() {
  printf '%s' "${1:-}" | tr -d '[:cntrl:]' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

sanitize_error_detail() {
  local raw="${1:-}"
  printf '%s' "$raw" | tr -cd 'A-Za-z0-9._-' | cut -c1-32
}

normalize_error_code() {
  local raw="${1:-}"
  local fallback="${2:-ERR_RELAY_FAILED}"
  case "$raw" in
    "") printf '%s' "" ;;
    ERR_APT_LOCK|ERR_APT_FAILED|ERR_UNSUPPORTED_OS|ERR_NO_IPV4_ROUTE|ERR_MESH_NO_IP|ERR_RELAY_FAILED)
      printf '%s' "$raw"
      ;;
    *)
      printf '%s' "$fallback"
      ;;
  esac
}

calc_duration_sec() {
  local now_epoch=""
  now_epoch="$(date +%s 2>/dev/null || printf '0')"
  case "$SETUP_START_EPOCH" in ''|*[!0-9]*) SETUP_START_EPOCH=0 ;; esac
  case "$now_epoch" in ''|*[!0-9]*) now_epoch=0 ;; esac
  if [[ "$SETUP_START_EPOCH" -gt 0 && "$now_epoch" -ge "$SETUP_START_EPOCH" ]]; then
    printf '%s' "$(( now_epoch - SETUP_START_EPOCH ))"
  else
    printf '%s' "0"
  fi
}

ensure_diag_code() {
  if [[ -n "${DIAG_CODE:-}" ]]; then
    return 0
  fi
  local day_str=""
  day_str="$(date -u +%Y%m%d 2>/dev/null || date +%Y%m%d 2>/dev/null || printf '19700101')"
  local suffix=""
  if command -v openssl >/dev/null 2>&1; then
    suffix="$(openssl rand -hex 3 2>/dev/null | tr 'a-f' 'A-F' | tr -cd 'A-F0-9' | cut -c1-6 || true)"
  fi
  if [[ "${#suffix}" -lt 6 && -r /dev/urandom ]] && command -v od >/dev/null 2>&1; then
    suffix="$(od -An -N3 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' | tr 'a-f' 'A-F' | tr -cd 'A-F0-9' | cut -c1-6 || true)"
  fi
  if [[ "${#suffix}" -lt 6 ]]; then
    suffix="$(printf '%02X%04X' "$(( ${RANDOM:-0} % 256 ))" "$(( ($$ + ${RANDOM:-0}) % 65536 ))" | cut -c1-6)"
  fi
  DIAG_CODE="EDGV-${day_str}-${suffix}"
}

detect_os_slug() {
  local os_id="" os_ver="" slug=""
  if [[ -r /etc/os-release ]]; then
    os_id="$(awk -F= '/^ID=/{v=$2; gsub(/^"|"$/, "", v); print tolower(v); exit}' /etc/os-release 2>/dev/null || true)"
    os_ver="$(awk -F= '/^VERSION_ID=/{v=$2; gsub(/^"|"$/, "", v); print tolower(v); exit}' /etc/os-release 2>/dev/null || true)"
  fi
  if [[ -n "$os_id" && -n "$os_ver" ]]; then
    slug="${os_id}-${os_ver}"
  elif [[ -n "$os_id" ]]; then
    slug="$os_id"
  else
    slug="$(uname -s 2>/dev/null | tr '[:upper:]' '[:lower:]' || printf 'unknown')"
  fi
  slug="$(printf '%s' "$slug" | tr -cd 'a-z0-9._-' | cut -c1-32)"
  [[ -z "$slug" ]] && slug="unknown"
  printf '%s' "$slug"
}

detect_ram_tier() {
  local cores="0"
  if command -v nproc >/dev/null 2>&1; then
    cores="$(nproc 2>/dev/null | tr -cd '0-9' || printf '0')"
  elif [[ -r /proc/cpuinfo ]]; then
    cores="$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || printf '0')"
  fi
  case "$cores" in ''|*[!0-9]*) cores=0 ;; esac

  local mem_kb="0"
  if [[ -r /proc/meminfo ]]; then
    mem_kb="$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null || printf '0')"
  fi
  case "$mem_kb" in ''|*[!0-9]*) mem_kb=0 ;; esac

  if [[ "$cores" -le 0 || "$mem_kb" -le 0 ]]; then
    printf '%s' "unknown"
    return 0
  fi

  local mem_mb=$(( mem_kb / 1024 ))
  local mem_lbl=""
  if [[ "$mem_mb" -lt 768 ]]; then
    mem_lbl="512m"
  elif [[ "$mem_mb" -lt 1536 ]]; then
    mem_lbl="1g"
  elif [[ "$mem_mb" -lt 3072 ]]; then
    mem_lbl="2g"
  elif [[ "$mem_mb" -lt 6144 ]]; then
    mem_lbl="4g"
  elif [[ "$mem_mb" -lt 12288 ]]; then
    mem_lbl="8g"
  else
    mem_lbl="$(( (mem_mb + 512) / 1024 ))g"
  fi
  printf '%sc%s' "$cores" "$mem_lbl"
}

detect_has_ipv6() {
  if command -v ip >/dev/null 2>&1; then
    if ip -6 addr show scope global 2>/dev/null | grep -q 'inet6 '; then
      printf '%s' "true"
      return 0
    fi
  elif [[ -r /proc/net/if_inet6 ]]; then
    if awk '$4 == "00" { found=1; exit } END { exit !found }' /proc/net/if_inet6 2>/dev/null; then
      printf '%s' "true"
      return 0
    fi
  fi
  printf '%s' "false"
}

detect_default_iface() {
  local iface=""
  if command -v ip >/dev/null 2>&1; then
    iface="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev" && (i+1)<=NF){print $(i+1); exit}}' || true)"
  fi
  if [[ -z "$iface" && -r /proc/net/route ]]; then
    iface="$(awk 'NR>1 && $2=="00000000" {print $1; exit}' /proc/net/route 2>/dev/null || true)"
  fi
  iface="$(printf '%s' "$iface" | tr -cd 'A-Za-z0-9._-' | cut -c1-16)"
  [[ -z "$iface" ]] && iface="unknown"
  printf '%s' "$iface"
}

sanitize_asn() {
  local raw=""
  raw="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9')"
  if [[ "$raw" =~ ^AS[0-9]{1,10}$ ]]; then
    printf '%s' "$raw"
  else
    printf '%s' "unknown"
  fi
}

sanitize_region() {
  local raw=""
  raw="$(printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9-' | sed 's/^-*//;s/-*$//' | cut -c1-16)"
  if [[ "$raw" =~ ^[A-Z]{2}(-[A-Z0-9]{1,12})?$ ]]; then
    printf '%s' "$raw"
  else
    printf '%s' "unknown"
  fi
}

extract_json_str() {
  local json="$1"
  local key="$2"
  printf '%s' "$json" | sed -n "s/.*\"${key}\":[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}

extract_json_raw() {
  local json="$1"
  local key="$2"
  printf '%s' "$json" | sed -n "s/.*\"${key}\":[[:space:]]*\([^,}]*\).*/\1/p" | head -n 1
}

probe_asn_region_fast() {
  if [[ -n "$CACHED_ASN" || -n "$CACHED_REGION" ]]; then
    return 0
  fi
  CACHED_ASN="unknown"
  CACHED_REGION="unknown"
  if ! command -v curl >/dev/null 2>&1; then
    return 0
  fi
  local raw=""
  raw="$(curl -sS --connect-timeout 1 --max-time 2 "http://ip-api.com/json/?fields=status,countryCode,region,as" 2>/dev/null || true)"
  if [[ -n "$raw" ]] && printf '%s' "$raw" | grep -q '"status"[[:space:]]*:[[:space:]]*"success"'; then
    local as_raw="" cc="" reg=""
    as_raw="$(extract_json_str "$raw" "as")"
    cc="$(extract_json_str "$raw" "countryCode")"
    reg="$(extract_json_str "$raw" "region")"
    CACHED_ASN="$(sanitize_asn "$(printf '%s' "$as_raw" | awk '{print $1}')")"
    if [[ -n "$cc" && -n "$reg" ]]; then
      CACHED_REGION="$(sanitize_region "${cc}-${reg}")"
    elif [[ -n "$cc" ]]; then
      CACHED_REGION="$(sanitize_region "$cc")"
    fi
  fi
}

detect_virt_type() {
  local raw=""
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    raw="$(systemd-detect-virt 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr -d '\r\n' || true)"
    case "$raw" in
      kvm|qemu)  printf '%s' "KVM"; return 0 ;;
      openvz)    printf '%s' "OpenVZ"; return 0 ;;
      lxc)       printf '%s' "LXC"; return 0 ;;
      vmware)    printf '%s' "VMware"; return 0 ;;
      microsoft) printf '%s' "Hyper-V"; return 0 ;;
      xen)       printf '%s' "Xen"; return 0 ;;
      none)      printf '%s' "bare-metal"; return 0 ;;
      "")        ;;
      *)         printf '%s' "$raw"; return 0 ;;
    esac
  fi
  if [[ -e /proc/user_beancounters ]]; then
    printf '%s' "OpenVZ"
    return 0
  fi
  if [[ -r /sys/class/dmi/id/product_name ]]; then
    raw="$(cat /sys/class/dmi/id/product_name 2>/dev/null | tr -d '\r\n' || true)"
    case "$raw" in
      *KVM*|*QEMU*|*Bochs*) printf '%s' "KVM"; return 0 ;;
      *VMware*)             printf '%s' "VMware"; return 0 ;;
      *VirtualBox*)         printf '%s' "VirtualBox"; return 0 ;;
      *Hyper-V*)            printf '%s' "Hyper-V"; return 0 ;;
      *Xen*)                printf '%s' "Xen"; return 0 ;;
    esac
  fi
  printf '%s' "unknown"
}

build_env_fingerprint_json() {
  local asn_in="${1:-unknown}"
  local region_in="${2:-unknown}"
  local fp_os fp_virt fp_ram fp_v6 fp_iface fp_asn fp_reg
  fp_os="$(detect_os_slug)"
  fp_virt="$(detect_virt_type | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9._-' | cut -c1-16)"
  [[ -z "$fp_virt" ]] && fp_virt="unknown"
  fp_ram="$(detect_ram_tier)"
  fp_v6="$(detect_has_ipv6)"
  fp_iface="$(detect_default_iface)"
  fp_asn="$(sanitize_asn "$asn_in")"
  fp_reg="$(sanitize_region "$region_in")"
  printf '{"os":"%s","virt":"%s","ram_tier":"%s","has_ipv6":%s,"default_iface":"%s","asn":"%s","region":"%s"}' \
    "$(json_escape "$fp_os")" \
    "$(json_escape "$fp_virt")" \
    "$(json_escape "$fp_ram")" \
    "$fp_v6" \
    "$(json_escape "$fp_iface")" \
    "$(json_escape "$fp_asn")" \
    "$(json_escape "$fp_reg")"
}

extract_err_field() {
  local log_path="$1"
  local key="$2"
  if [[ ! -r "$log_path" ]]; then
    return 0
  fi
  grep "^${key}=" "$log_path" 2>/dev/null | tail -n 1 | cut -d'=' -f2- | tr -d '\r\n' || true
}

wait_for_systemd_active() {
  local unit="$1"
  local max_sec="${2:-15}"
  if ! command -v systemctl >/dev/null 2>&1; then
    printf '%s' "unknown"
    return 0
  fi
  local elapsed=0
  local st="unknown"
  while [[ "$elapsed" -lt "$max_sec" ]]; do
    st="$(systemctl is-active "$unit" 2>/dev/null || true)"
    if [[ "$st" == "active" ]]; then
      printf '%s' "active"
      return 0
    fi
    sleep 1
    elapsed=$(( elapsed + 1 ))
  done
  printf '%s' "${st:-inactive}"
  return 0
}

detect_mesh_ip() {
  if ! command -v ip >/dev/null 2>&1; then
    return 0
  fi
  ip -4 -o addr show 2>/dev/null | awk '
    {
      iface = $2
      ip = ""
      for (i = 1; i <= NF; i++) {
        if ($i == "inet" && (i + 1) <= NF) {
          ip = $(i + 1)
          sub(/\/.*/, "", ip)
          break
        }
      }
      if (ip == "") next
      split(ip, oct, ".")
      is_mesh_ip = (oct[1] == 10) || (oct[1] == 100 && oct[2] >= 64 && oct[2] <= 127)
      is_mesh_if = (iface ~ /^(tun|utun|easytier|et)/)
      if (is_mesh_if && is_mesh_ip) {
        print ip
        exit
      }
    }
  ' || true
}

wait_for_mesh_ip_brief() {
  local max_sec="${1:-5}"
  local elapsed=0
  local found=""
  while [[ "$elapsed" -lt "$max_sec" ]]; do
    found="$(detect_mesh_ip)"
    if [[ -n "$found" ]]; then
      printf '%s' "$found"
      return 0
    fi
    sleep 1
    elapsed=$(( elapsed + 1 ))
  done
  printf '%s' ""
  return 0
}

check_port_free() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    if ss -tln 2>/dev/null | awk 'NR>1 {print $4}' | grep -Eq "(:|\\.)${port}\$"; then
      printf '%s' "false"
      return 0
    fi
    printf '%s' "true"
    return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    if netstat -tln 2>/dev/null | awk 'NR>2 {print $4}' | grep -Eq "(:|\\.)${port}\$"; then
      printf '%s' "false"
      return 0
    fi
    printf '%s' "true"
    return 0
  fi
  printf '%s' "true"
}

run_check_only() {
  # Strictly read-only pre-flight check: no root required, no installs, no disk writes, no ICMP ping.
  local os_label=""
  if [[ -r /etc/os-release ]]; then
    os_label="$(awk -F= '/^PRETTY_NAME=/{v=$2; gsub(/^"|"$/, "", v); print v; exit}' /etc/os-release 2>/dev/null || true)"
  fi
  if [[ -z "$os_label" ]]; then
    os_label="$(uname -sr 2>/dev/null || printf 'unknown')"
  fi

  local arch_val=""
  arch_val="$(uname -m 2>/dev/null || printf 'unknown')"

  local virt_val=""
  virt_val="$(detect_virt_type)"

  local ram_total_mb="0"
  local ram_avail_mb="0"
  if [[ -r /proc/meminfo ]]; then
    local mem_pair=""
    mem_pair="$(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^MemFree:/{f=$2} END{if(!a)a=f; printf "%d %d", int(t/1024), int(a/1024)}' /proc/meminfo 2>/dev/null || printf '0 0')"
    ram_total_mb="$(printf '%s' "$mem_pair" | awk '{print $1}')"
    ram_avail_mb="$(printf '%s' "$mem_pair" | awk '{print $2}')"
  fi

  local disk_free_gb="0.0"
  if command -v df >/dev/null 2>&1; then
    disk_free_gb="$(df -Pk / 2>/dev/null | awk 'NR==2 { printf "%.1f", $4/1048576 }' || printf '0.0')"
  fi
  [[ -z "$disk_free_gb" ]] && disk_free_gb="0.0"

  local port_11010_free=""
  port_11010_free="$(check_port_free 11010)"

  ensure_diag_code
  local diag_code="$DIAG_CODE"
  local fp_os fp_virt fp_ram fp_v6 fp_iface
  fp_os="$(detect_os_slug)"
  fp_virt="$(printf '%s' "$virt_val" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9._-' | cut -c1-16)"
  [[ -z "$fp_virt" ]] && fp_virt="unknown"
  fp_ram="$(detect_ram_tier)"
  fp_v6="$(detect_has_ipv6)"
  fp_iface="$(detect_default_iface)"

  local pub_ip="" country="" country_code="" region_code="" city="" asn="" org=""
  if command -v curl >/dev/null 2>&1; then
    local geo_json=""
    geo_json="$(curl -sS --connect-timeout 3 --max-time 4 "http://ip-api.com/json/?fields=status,query,country,countryCode,region,city,as,org,isp" 2>/dev/null || true)"
    if [[ -n "$geo_json" ]] && printf '%s' "$geo_json" | grep -q '"status"[[:space:]]*:[[:space:]]*"success"'; then
      pub_ip="$(extract_json_str "$geo_json" "query")"
      country="$(extract_json_str "$geo_json" "country")"
      country_code="$(extract_json_str "$geo_json" "countryCode")"
      region_code="$(extract_json_str "$geo_json" "region")"
      city="$(extract_json_str "$geo_json" "city")"
      local as_raw=""
      as_raw="$(extract_json_str "$geo_json" "as")"
      asn="$(printf '%s' "$as_raw" | awk '{print $1}')"
      org="$(extract_json_str "$geo_json" "org")"
      [[ -z "$org" ]] && org="$(extract_json_str "$geo_json" "isp")"
    fi
    [[ -z "$pub_ip" ]] && pub_ip="$(curl -4fsS --connect-timeout 2 --max-time 3 "https://myip.ipip.net/s" 2>/dev/null | tr -d '[:space:]' || true)"
  fi

  local reg_combined=""
  if [[ -n "$country_code" && -n "$region_code" ]]; then
    reg_combined="${country_code}-${region_code}"
  elif [[ -n "$country_code" ]]; then
    reg_combined="$country_code"
  fi
  local env_fp_json=""
  env_fp_json="$(build_env_fingerprint_json "$asn" "$reg_combined")"
  local dur_sec=""
  dur_sec="$(calc_duration_sec)"

  printf 'JSON_REPORT={"mode":"check-only","ok":true,"diag_code":"%s","env_fingerprint":%s,"error_code":"","error_detail":"","duration_sec":%s,"public_ip":"%s","country":"%s","city":"%s","asn":"%s","org":"%s","virt":"%s","os":"%s","arch":"%s","ram_total_mb":%s,"ram_avail_mb":%s,"disk_free_gb":%s,"port_11010_free":%s}\n' \
    "$(json_escape "$diag_code")" \
    "$env_fp_json" \
    "$dur_sec" \
    "$(json_escape "$pub_ip")" \
    "$(json_escape "$country")" \
    "$(json_escape "$city")" \
    "$(json_escape "$asn")" \
    "$(json_escape "$org")" \
    "$(json_escape "$virt_val")" \
    "$(json_escape "$os_label")" \
    "$(json_escape "$arch_val")" \
    "$ram_total_mb" \
    "$ram_avail_mb" \
    "$disk_free_gb" \
    "$port_11010_free"
  return 0
}

read_agent_config_field() {
  local cfg_path="$1"
  local field="$2"
  if [[ ! -r "$cfg_path" ]]; then
    return 1
  fi
  if command -v python3 >/dev/null 2>&1; then
    CFG_PATH="$cfg_path" CFG_FIELD="$field" python3 - <<'PYEOF'
import json
import os
import sys

try:
    with open(os.environ["CFG_PATH"], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    val = data.get(os.environ["CFG_FIELD"], "")
    if val is None:
        val = ""
    sys.stdout.write(str(val).strip())
except Exception:
    sys.exit(1)
PYEOF
    return $?
  fi
  sed -n "s/.*\"${field}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$cfg_path" | head -n 1
}

emit_combined_json() {
  local relay_line="$1"
  local compute_json="${2:-}"
  local error_code="${3:-}"
  local error_hint="${4:-}"
  local error_detail="${5:-}"

  probe_asn_region_fast
  ensure_diag_code
  local diag_code="$DIAG_CODE"
  local env_fp_json=""
  env_fp_json="$(build_env_fingerprint_json "$CACHED_ASN" "$CACHED_REGION")"
  local dur_sec=""
  dur_sec="$(calc_duration_sec)"
  error_detail="$(sanitize_error_detail "$error_detail")"

  local r_json="${relay_line#JSON_REPORT=}"
  local pub_ip=""
  local relay_fragment="null"
  local overall_ok="true"
  local r_ok="true"

  if [[ "$MODE" == "relay" ]]; then
    local r_ip r_port r_uris r_svc r_tcp r_udp
    r_ip="$(extract_json_str "$r_json" "public_ip")"
    r_port="$(extract_json_raw "$r_json" "port")"
    r_uris="$(extract_json_str "$r_json" "peer_uris")"
    r_svc="$(extract_json_str "$r_json" "service")"
    r_tcp="$(extract_json_raw "$r_json" "tcp_listen")"
    r_udp="$(extract_json_raw "$r_json" "udp_listen")"
    [[ -n "$r_ip" ]] && pub_ip="$r_ip"
    [[ -z "$r_port" ]] && r_port="null"
    [[ -z "$r_svc" ]] && r_svc="unknown"
    r_ok="false"
    if [[ "$r_svc" == "active" && "$r_tcp" == "true" && "$r_udp" == "true" ]]; then
      r_ok="true"
    else
      overall_ok="false"
    fi
    relay_fragment="{\"ok\":${r_ok},\"port\":${r_port},\"peer_uris\":\"$(json_escape "$r_uris")\",\"service\":\"$(json_escape "$r_svc")\"}"
  fi

  local c_frag="null" c_ok="true"
  if [[ "$MODE" == "compute" ]]; then
    c_frag="$compute_json"
    [[ -z "$c_frag" ]] && c_frag='{"ok":false}'
    c_ok="$(extract_json_raw "$c_frag" "ok")"
    [[ "$c_ok" != "true" ]] && overall_ok="false"
  fi

  local hint_extra=""
  if [[ "$overall_ok" == "true" ]]; then
    error_code=""
    error_detail=""
    error_hint=""
  else
    local fallback_code="ERR_RELAY_FAILED"
    if [[ "$MODE" == "relay" && "$r_ok" != "true" ]]; then
      fallback_code="ERR_RELAY_FAILED"
      [[ -z "$error_hint" ]] && error_hint="私有中继部署或自检失败，请检查 11010 端口放行与 /tmp/edge-setup-all.log。"
    elif [[ "$MODE" == "compute" && "$c_ok" != "true" ]]; then
      fallback_code="ERR_MESH_NO_IP"
      [[ -z "$error_hint" ]] && error_hint="算力节点并网或服务启动失败，请确认配对码未过期并重试。"
    fi
    error_code="$(normalize_error_code "$error_code" "$fallback_code")"
    [[ -z "$error_code" ]] && error_code="$fallback_code"
    error_detail="$(sanitize_error_detail "$error_detail")"
    [[ -n "$error_hint" ]] && hint_extra=",\"error_hint\":\"$(json_escape "$error_hint")\""
  fi

  printf 'JSON_REPORT={"mode":"%s","ok":%s,"diag_code":"%s","env_fingerprint":%s,"error_code":"%s","error_detail":"%s","duration_sec":%s,"public_ip":"%s","relay":%s,"compute":%s,"log_file":"%s"%s}\n' \
    "$(json_escape "$MODE")" \
    "$overall_ok" \
    "$(json_escape "$diag_code")" \
    "$env_fp_json" \
    "$(json_escape "$error_code")" \
    "$(json_escape "$error_detail")" \
    "$dur_sec" \
    "$(json_escape "$pub_ip")" \
    "$relay_fragment" \
    "$c_frag" \
    "$(json_escape "$LOG_FILE")" \
    "$hint_extra"

  [[ "$overall_ok" == "true" ]]
}

print_dry_run() {
  cat <<EOF
[setup.sh] DRY-RUN PLAN (no changes made)
  Mode              : ${MODE}
  Whitelist         : ${WHITELIST:-"(not used)"}
  Node Hostname     : ${HOSTNAME_VAL}
  Relay Port        : TCP+UDP ${RELAY_PORT}
  Router URL        : ${ROUTER_URL:-"(not used)"}
  Pair Code         : $(redact_val "$PAIR_CODE")
  Host Token        : $(redact_val "$HOST_TOKEN")
  Node Name         : ${NODE_NAME:-"(auto)"}
  Mesh Name         : ${MESH_NAME:-"(not used)"}
  Mesh Secret       : $(redact_val "$MESH_SECRET")
  Mesh Peers        : ${#MESH_PEERS[@]} peer(s)
  Relay SHA-256     : ${RELAY_SCRIPT_SHA256}
  Compute SHA-256   : ${COMPUTE_SCRIPT_SHA256}
  Mirrors (5-tier)  : COS -> R2 -> GitHub Raw -> gh-proxy.org -> cdn.gh-proxy.com
  Log File          : ${LOG_FILE}
  Stdout Policy     : Single-line redacted JSON_REPORT only (zero plaintext secrets)
EOF
}

check_systemd_state() {
  local unit="$1"
  if ! command -v systemctl >/dev/null 2>&1; then
    printf '%s' "unknown"
    return 0
  fi
  local st=""
  st="$(systemctl is-active "$unit" 2>/dev/null || true)"
  st="$(printf '%s' "$st" | tr -d '\r\n' | awk '{print $1}')"
  if [[ -z "$st" ]]; then
    printf '%s' "inactive"
  else
    printf '%s' "$st"
  fi
}

ss_has_port() {
  local ss_text="$1"
  local proto="$2"
  local target_port="$3"
  local loopback_only="${4:-0}"
  if [[ -z "$ss_text" ]]; then
    printf '%s' "false"
    return 0
  fi
  local matched=""
  matched="$(printf '%s\n' "$ss_text" | awk -v pr="$proto" -v tp="$target_port" -v lo="$loopback_only" '
    {
      netid = tolower($1)
      if (pr == "tcp" && netid !~ /^tcp/) next
      if (pr == "udp" && netid !~ /^udp/) next
      addr = $5
      if (addr == "" || addr == "Local") next
      port = addr
      sub(/.*:/, "", port)
      if (port != tp) next
      if (lo == "1") {
        host = tolower(addr)
        sub(/:[^:]*$/, "", host)
        sub(/%[^]]*/, "", host)
        sub(/%.*/, "", host)
        if (host != "127.0.0.1" && host != "[::1]" && host != "::1" && host != "[::ffff:127.0.0.1]" && host != "::ffff:127.0.0.1") next
      }
      print "true"
      exit
    }
  ' 2>/dev/null || true)"
  if [[ "$matched" == "true" ]]; then
    printf '%s' "true"
  else
    printf '%s' "false"
  fi
}

check_port_conflicts_from_ss() {
  local ss_text="$1"
  if [[ -z "$ss_text" ]]; then
    printf '%s' "false"
    return 0
  fi
  local conflict=""
  conflict="$(printf '%s\n' "$ss_text" | awk '
    {
      line = $0
      if (line !~ /users:\(\(/) next
      addr = $5
      if (addr == "" || addr == "Local") next
      port = addr
      sub(/.*:/, "", port)
      if ((port == "11010" || port == "15898" || port == "15888") && line !~ /easytier/) {
        print "true"; exit
      }
      if (port == "18620" && line !~ /compute-agent/) {
        print "true"; exit
      }
    }
  ' 2>/dev/null || true)"
  if [[ "$conflict" == "true" ]]; then
    printf '%s' "true"
  else
    printf '%s' "false"
  fi
}

find_easytier_cli_readonly() {
  local cand=""
  for cand in "${EDGE_EASYTIER_CLI_BIN:-}" "/opt/easytier/easytier-cli" "/usr/local/bin/easytier-cli"; do
    if [[ -n "$cand" && -f "$cand" && -x "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  local from_path=""
  from_path="$(command -v easytier-cli 2>/dev/null || true)"
  if [[ -n "$from_path" && -f "$from_path" && -x "$from_path" ]]; then
    printf '%s' "$from_path"
    return 0
  fi
  return 1
}

count_easytier_peers_from_output() {
  local raw="$1"
  if [[ -z "$raw" ]]; then
    printf '%s' "0"
    return 0
  fi
  printf '%s\n' "$raw" | awk '
    BEGIN { FS = "|"; c = 0; seen_hdr = 0 }
    /^\|/ {
      if (seen_hdr == 0) {
        if (tolower($0) ~ /ipv4|hostname|cost/) {
          seen_hdr = 1
        }
        next
      }
      row = tolower($0)
      if (row ~ /local/) next
      if (row ~ /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/ || row ~ /direct|relay|p2p/) {
        c++
      }
    }
    END { print c + 0 }
  ' 2>/dev/null || printf '%s' "0"
}

probe_easytier_peer_count() {
  local p15888="$1"
  local p15898="$2"
  local et_cli=""
  et_cli="$(find_easytier_cli_readonly || true)"
  if [[ -z "$et_cli" ]]; then
    printf '%s' "0"
    return 0
  fi
  local max_peers=0
  local port=""
  for port in 15888 15898; do
    if [[ "$port" == "15888" && "$p15888" != "true" ]]; then
      continue
    fi
    if [[ "$port" == "15898" && "$p15898" != "true" ]]; then
      continue
    fi
    local out=""
    if command -v timeout >/dev/null 2>&1; then
      out="$(timeout 1 "$et_cli" -p "127.0.0.1:${port}" peer 2>/dev/null || true)"
    else
      out="$("$et_cli" -p "127.0.0.1:${port}" peer 2>/dev/null || true)"
    fi
    local cnt="0"
    cnt="$(count_easytier_peers_from_output "$out")"
    case "$cnt" in ''|*[!0-9]*) cnt=0 ;; esac
    if [[ "$cnt" -gt "$max_peers" ]]; then
      max_peers="$cnt"
    fi
  done
  printf '%s' "$max_peers"
}

resolve_compute_agent_unit() {
  local systemd_dir="${EDGE_SYSTEMD_DIR:-/etc/systemd/system}"
  if [[ -f "${systemd_dir}/compute-agent.service" ]]; then
    printf '%s' "compute-agent.service"
    return 0
  fi
  local candidate=""
  for candidate in "${systemd_dir}"/*-compute-agent.service; do
    if [[ -f "$candidate" ]]; then
      basename "$candidate"
      return 0
    fi
  done
  printf '%s' "compute-agent.service"
}

resolve_compute_easytier_unit() {
  local systemd_dir="${EDGE_SYSTEMD_DIR:-/etc/systemd/system}"
  if [[ -f "${systemd_dir}/edge-easytier.service" ]]; then
    printf '%s' "edge-easytier.service"
    return 0
  fi
  local candidate=""
  local bname=""
  for candidate in "${systemd_dir}"/*-easytier.service; do
    [[ -f "$candidate" ]] || continue
    bname="$(basename "$candidate")"
    if [[ "$bname" != "easytier-relay.service" ]]; then
      printf '%s' "$bname"
      return 0
    fi
  done
  printf '%s' "edge-easytier.service"
}

resolve_compute_config_path() {
  local etc_dir="${EDGE_ETC_DIR:-/etc}"
  if [[ -r "${etc_dir}/compute-agent/config.json" ]]; then
    printf '%s' "${etc_dir}/compute-agent/config.json"
    return 0
  fi
  local candidate=""
  for candidate in "${etc_dir}"/*-compute-agent/config.json; do
    if [[ -r "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  printf '%s' "${etc_dir}/compute-agent/config.json"
}

run_readonly_check() {
  local ss_out=""
  if command -v ss >/dev/null 2>&1; then
    ss_out="$(ss -H -lntup 2>/dev/null || ss -H -lntu 2>/dev/null || ss -lntu 2>/dev/null || true)"
  fi

  local relay_svc relay_wd p11010_tcp p11010_udp p15898 relay_ok
  relay_svc="$(check_systemd_state "easytier-relay")"
  relay_wd="$(check_systemd_state "edge-relay-watchdog.timer")"
  p11010_tcp="$(ss_has_port "$ss_out" "tcp" "11010" "0")"
  p11010_udp="$(ss_has_port "$ss_out" "udp" "11010" "0")"
  p15898="$(ss_has_port "$ss_out" "tcp" "15898" "0")"
  relay_ok="false"
  if [[ "$relay_svc" == "active" && "$p11010_tcp" == "true" && "$p11010_udp" == "true" ]]; then
    relay_ok="true"
  fi

  local comp_et_unit comp_agent_unit comp_et_svc comp_agent_svc p15888 p18620 comp_ok
  comp_et_unit="$(resolve_compute_easytier_unit)"
  comp_agent_unit="$(resolve_compute_agent_unit)"
  comp_et_svc="$(check_systemd_state "$comp_et_unit")"
  comp_agent_svc="$(check_systemd_state "$comp_agent_unit")"
  p15888="$(ss_has_port "$ss_out" "tcp" "15888" "0")"
  p18620="$(ss_has_port "$ss_out" "tcp" "18620" "0")"
  comp_ok="false"
  if [[ "$comp_agent_svc" == "active" ]]; then
    comp_ok="true"
  fi

  local bbr_ok="false"
  local cc_val=""
  if [[ -r /proc/sys/net/ipv4/tcp_congestion_control ]]; then
    cc_val="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null | tr -d '\r\n' || true)"
  elif command -v sysctl >/dev/null 2>&1; then
    cc_val="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | tr -d '\r\n' || true)"
  fi
  [[ "$cc_val" == "bbr" ]] && bbr_ok="true"

  local swap_ok="false"
  if [[ -r /proc/swaps ]]; then
    local sw_lines="0"
    sw_lines="$(awk 'NF > 0 { c++ } END { print c + 0 }' /proc/swaps 2>/dev/null || printf '0')"
    [[ "$sw_lines" -gt 1 ]] && swap_ok="true"
  elif command -v swapon >/dev/null 2>&1; then
    local sw_active=""
    sw_active="$(swapon --show --noheadings 2>/dev/null || true)"
    [[ -n "$sw_active" ]] && swap_ok="true"
  fi

  local f2b_ok="false"
  [[ "$(check_systemd_state "fail2ban")" == "active" ]] && f2b_ok="true"

  local unzip_ok="false"
  command -v unzip >/dev/null 2>&1 && unzip_ok="true"

  local port_conflicts="false"
  port_conflicts="$(check_port_conflicts_from_ss "$ss_out")"

  local et_peers="0"
  et_peers="$(probe_easytier_peer_count "$p15888" "$p15898")"

  ensure_diag_code
  local diag_code="$DIAG_CODE"
  local env_fp_json=""
  env_fp_json="$(build_env_fingerprint_json "unknown" "unknown")"
  local dur_sec=""
  dur_sec="$(calc_duration_sec)"

  printf 'JSON_REPORT={"mode":"check","readonly":true,"diag_code":"%s","env_fingerprint":%s,"error_code":"","error_detail":"","duration_sec":%s,"relay":{"ok":%s,"service":"%s","watchdog_timer":"%s","port_11010_tcp":%s,"port_11010_udp":%s,"port_15898_listen":%s},"compute":{"ok":%s,"easytier_service":"%s","agent_service":"%s","port_15888_listen":%s,"port_18620_listen":%s},"bbr":%s,"swap":%s,"fail2ban":%s,"unzip":%s,"port_conflicts":%s,"easytier_peers":%s}\n' \
    "$(json_escape "$diag_code")" "$env_fp_json" "$dur_sec" \
    "$relay_ok" "$(json_escape "$relay_svc")" "$(json_escape "$relay_wd")" "$p11010_tcp" "$p11010_udp" "$p15898" \
    "$comp_ok" "$(json_escape "$comp_et_svc")" "$(json_escape "$comp_agent_svc")" "$p15888" "$p18620" \
    "$bbr_ok" "$swap_ok" "$f2b_ok" "$unzip_ok" "$port_conflicts" "$et_peers"
}

main() {
  parse_args "$@"

  if [[ "$CHECK_ONLY" == "1" ]]; then
    run_check_only
    exit $?
  fi

  if [[ "$DRY_RUN" == "1" ]]; then
    print_dry_run
    exit 0
  fi

  if [[ "$MODE" == "check" ]]; then
    run_readonly_check
    exit 0
  fi

  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Please run as root (or via sudo)."
  fi

  command -v curl >/dev/null 2>&1 || die "curl is required."

  TMP_DIR="$(mktemp -d /tmp/edge-setup-ctrl.XXXXXX)"
  chmod 0700 "$TMP_DIR"
  (
    umask 077
    : > "$LOG_FILE"
  )
  chmod 0600 "$LOG_FILE"

  local relay_report=""
  local compute_json=""
  local err_code=""
  local err_hint=""
  local err_detail=""

  if [[ "$MODE" == "relay" ]]; then
    local relay_script="${TMP_DIR}/${RELAY_SCRIPT_NAME}"
    local relay_log="${TMP_DIR}/relay.log"
    if ! download_verified_script "$RELAY_SCRIPT_NAME" "$RELAY_SCRIPT_SHA256" "$relay_script"; then
      err_code="ERR_RELAY_FAILED"
      err_detail="download-relay"
      err_hint="私有中继安装脚本下载或 SHA-256 校验失败，请检查服务器网络连通性与 /tmp/edge-setup-all.log。"
      emit_combined_json "$relay_report" "" "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Failed to download or verify ${RELAY_SCRIPT_NAME} from all mirrors."
    fi
    local rc=0
    bash "$relay_script" \
      --whitelist "$WHITELIST" \
      --hostname "$HOSTNAME_VAL" \
      --port "$RELAY_PORT" > "$relay_log" 2>&1 || rc=$?
    cat "$relay_log" >> "$LOG_FILE"
    relay_report="$(grep '^JSON_REPORT=' "$relay_log" | tail -n 1 || true)"
    if [[ "$rc" -ne 0 ]]; then
      err_code="$(extract_err_field "$relay_log" "EDGE_ERR_CODE")"
      err_detail="$(extract_err_field "$relay_log" "EDGE_ERR_DETAIL")"
      err_hint="$(extract_err_field "$relay_log" "EDGE_ERR_HINT")"
      err_code="$(normalize_error_code "$err_code" "ERR_RELAY_FAILED")"
      [[ -z "$err_code" ]] && err_code="ERR_RELAY_FAILED"
      [[ -z "$err_detail" ]] && err_detail="relay-exit-${rc}"
      [[ -z "$err_hint" ]] && err_hint="私有中继部署失败（exit=${rc}），请检查 11010 TCP/UDP 端口及 /tmp/edge-setup-all.log。"
      emit_combined_json "$relay_report" "" "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Relay installer failed (exit=${rc})."
    fi
  fi

  if [[ "$MODE" == "compute" ]]; then
    local compute_script="${TMP_DIR}/${COMPUTE_SCRIPT_NAME}"
    local compute_log="${TMP_DIR}/compute.log"
    if ! download_verified_compute_script "$compute_script"; then
      err_code="ERR_MESH_NO_IP"
      err_detail="download-compute"
      err_hint="算力节点安装脚本下载或 SHA-256 校验失败，请检查服务器网络连通性与 /tmp/edge-setup-all.log。"
      emit_combined_json "" '{"ok":false,"service":"not_installed"}' "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Failed to download or verify ${COMPUTE_SCRIPT_NAME} from all mirrors."
    fi

    local comp_args=(--router "$ROUTER_URL" --port "$COMPUTE_PORT")
    [[ -n "$PAIR_CODE" ]] && comp_args+=(--pair-code "$PAIR_CODE")
    [[ -n "$HOST_TOKEN" ]] && comp_args+=(--token "$HOST_TOKEN")
    [[ -n "$NODE_NAME" ]] && comp_args+=(--node-name "$NODE_NAME")
    [[ -n "$BIND_IP" ]] && comp_args+=(--bind "$BIND_IP")
    [[ -n "$MESH_NAME" ]] && comp_args+=(--mesh-name "$MESH_NAME")
    [[ -n "$MESH_SECRET" ]] && comp_args+=(--mesh-secret "$MESH_SECRET")
    if [[ ${#MESH_PEERS[@]} -gt 0 ]]; then
      local peer=""
      for peer in "${MESH_PEERS[@]}"; do
        comp_args+=(--mesh-peers "$peer")
      done
    fi
    [[ -n "$MIRROR_URL" ]] && comp_args+=(--mirror "$MIRROR_URL")

    local c_rc=0
    bash "$compute_script" "${comp_args[@]}" > "$compute_log" 2>&1 || c_rc=$?
    cat "$compute_log" >> "$LOG_FILE"

    local mesh_ip=""
    if [[ -n "$MESH_NAME" ]]; then
      if [[ "$c_rc" -eq 0 ]]; then
        mesh_ip="$(wait_for_mesh_ip_brief 5)"
      else
        mesh_ip="$(detect_mesh_ip)"
      fi
    fi

    local agent_unit=""
    local et_unit=""
    agent_unit="$(resolve_compute_agent_unit)"
    et_unit="$(resolve_compute_easytier_unit)"

    local agent_svc="unknown"
    local et_svc="skipped"
    if [[ "$c_rc" -eq 0 ]]; then
      agent_svc="$(wait_for_systemd_active "$agent_unit" 15)"
      if [[ -n "$MESH_NAME" ]]; then
        et_svc="$(wait_for_systemd_active "$et_unit" 15)"
      fi
    else
      agent_svc="$(wait_for_systemd_active "$agent_unit" 1)"
      if [[ -n "$MESH_NAME" ]]; then
        et_svc="$(wait_for_systemd_active "$et_unit" 1)"
      fi
    fi

    local cfg_path=""
    cfg_path="$(resolve_compute_config_path)"
    local cfg_node_id=""
    local cfg_node_name=""
    local cfg_router_url=""
    cfg_node_id="$(read_agent_config_field "$cfg_path" "node_id" 2>/dev/null || true)"
    cfg_node_name="$(read_agent_config_field "$cfg_path" "node_name" 2>/dev/null || true)"
    cfg_router_url="$(read_agent_config_field "$cfg_path" "router_url" 2>/dev/null || true)"
    [[ -z "$cfg_router_url" ]] && cfg_router_url="$ROUTER_URL"

    if [[ -n "$MESH_NAME" && -z "$mesh_ip" ]]; then
      err_code="ERR_MESH_NO_IP"
      err_detail="tun-no-ip"
      err_hint="等待 EasyTier 虚拟网卡 (tun0) 分配内网 IP 超时：请检查路由器「异地组网」中继白名单是否放行对应网络名、中继节点是否在线。"
    elif [[ "$c_rc" -ne 0 || "$agent_svc" != "active" || -z "$cfg_node_id" ]]; then
      err_code="ERR_MESH_NO_IP"
      err_detail="compute-pair"
      err_hint="算力节点配对或服务启动失败：请确认一次性配对码未过期（10 分钟有效）、路由器地址内网可达，重新生成配对码后重试。"
    fi

    local c_ok="false"
    if [[ "$c_rc" -eq 0 && "$agent_svc" == "active" && -n "$cfg_node_id" && ( "$et_svc" == "active" || "$et_svc" == "skipped" ) && ( -z "$MESH_NAME" || -n "$mesh_ip" ) ]]; then
      c_ok="true"
    fi
    compute_json="{\"ok\":${c_ok},\"service\":\"$(json_escape "$agent_svc")\",\"easytier\":\"$(json_escape "$et_svc")\",\"mesh_ip\":\"$(json_escape "$mesh_ip")\",\"node_id\":\"$(json_escape "$cfg_node_id")\",\"node_name\":\"$(json_escape "$cfg_node_name")\",\"router_url\":\"$(json_escape "$cfg_router_url")\"}"
  fi

  if ! emit_combined_json "$relay_report" "$compute_json" "$err_code" "$err_hint" "$err_detail"; then
    fail_with_log_tail "One or more post-install health checks reported not-ok."
  fi
}

if [[ "${EDGE_SETUP_LIB_ONLY:-0}" != "1" ]]; then
  main "$@"
fi
