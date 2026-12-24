#!/usr/bin/env bash
# ==============================================================================
# CairnOS Server Unified Controller (setup.sh)
# Orchestrates Scenario A (Private Relay), Scenario B (Docker-Free Egress),
# Scenario C (Relay + Egress), Tunnel Mode (EasyTier Private Encrypted Exit
# Tunnel with BBR & optional safe legacy-443 retirement), or Residential Node
# (Egress + Compute Agent + Private-Mesh Auto Slot Registration) with SHA-256
# verification and redacted JSON.
# Target OS : Debian 12+ / Ubuntu 22.04+/24.04 (x86_64 / aarch64), Bash 3.2+
# Security  : Zero plaintext passwords/tokens/URIs on stdout; single-line JSON_REPORT.
# ==============================================================================
set -euo pipefail

# Verified upstream SHA-256 checksums for sub-installers
RELAY_SCRIPT_NAME="setup-cairn-relay.sh"
RELAY_SCRIPT_SHA256="55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338"

EGRESS_SCRIPT_NAME="setup-cairn-egress.sh"
EGRESS_SCRIPT_SHA256="43124a4708058cfffd30b60aa3b9ff02a389901a35d95c18a68b62df06902a08"

COMPUTE_SCRIPT_NAME="install-compute-agent.sh"
COMPUTE_SCRIPT_SHA256="6f78cd5634081e14f6614325039cfd2a3e236f224792cd60bb231d4cd6e33631"

COS_BASE_URL="https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops"
GH_RAW_BASE_URL="https://raw.githubusercontent.com/getcairnos/apps/main/scripts"

COS_COMPUTE_BASE_URL="https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/apps"
GH_RAW_COMPUTE_BASE_URL="https://raw.githubusercontent.com/getcairnos/desktop/main/scripts"

# Defaults
MODE=""
WHITELIST=""
HOSTNAME_VAL=""
RELAY_PORT="11010"
EGRESS_PORT="443"
EGRESS_LABEL="Cairn-Egress"
TUNNEL_PORT="11010"
TUNNEL_RPC_PORT="15888"
TUNNEL_ET_VERSION="2.6.4"
NETWORK_NAME=""
NETWORK_SECRET=""
TUNNEL_PEERS=()
RETIRE_LEGACY_443="0"
DRY_RUN="0"
CHECK_ONLY="0"
INTERACTIVE_TEST="0"

# Residential-node / compute-agent pass-through parameters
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

LOG_FILE="/tmp/cairn-setup-all.log"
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
       sudo bash setup.sh --mode <relay|egress|tunnel|all|residential-node|check> [OPTIONS]
       bash setup.sh --check
       bash setup.sh --check-only

Unified CairnOS server deployment controller (SHA-256 verified, redacted output).

Modes / Flags:
  --check                       Shortcut for --mode check (read-only <3s deployed service health check)
  --check-only                  Read-only 10s host pre-flight check (no root, no installs, no writes)
  --mode <mode>                 relay            = Private EasyTier Relay (Scenario A)
                                egress           = Docker-free HTTPS/TLS Egress Gateway (Scenario B)
                                tunnel           = EasyTier Private Encrypted Exit Tunnel (Direct-Connect)
                                all              = Deploy both A + B on the same host (Scenario C)
                                residential-node = Egress Gateway + Compute Agent + Auto Slot Registration
                                check            = Read-only <3s deployed service health check

Conditional:
  --whitelist <NET_NAME>        Required for relay/all. Comma-separated network name(s).
                                Wildcards (* or ?) are strictly forbidden to prevent open relays.
  --network-name <NAME>         Required for tunnel. EasyTier private network name (no wildcards).
  --network-secret <SECRET>     Required for tunnel. Stored in 0600 env file (never printed/logged).
  --router <URL>                Required for residential-node. Router URL (e.g. http://10.144.144.1).
  --pair-code <CODE>            Required for residential-node (or use --token).

Optional:
  --hostname <NAME>             Node hostname (default: cairn-relay-<host> or cairn-tunnel-<host>)
  --relay-port <PORT>           Relay TCP+UDP port (default: 11010)
  --tunnel-port <PORT>          Tunnel EasyTier TCP+UDP listen port (default: 11010)
  --rpc-port <PORT>             Tunnel local RPC portal port on 127.0.0.1 (default: 15888)
  --peers <PEERS>               Tunnel EasyTier peer URIs (comma-separated or repeatable)
  --retire-legacy-443           Tunnel mode only: after tunnel self-check passes, safely stop/disable
                                CairnOS-managed legacy 443 nginx/squid (never touches third-party 443)
  --egress-port <PORT>          Egress TLS port (default: 443)
  --egress-label <LABEL>        Egress display label (default: Cairn-Egress)
  --token <TOKEN>               Existing HostToken for residential-node (alternative to --pair-code)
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

validate_label() {
  local val="$1"
  validate_no_ctrl "--egress-label" "$val"
  case "$val" in
    *\"*|*\'*|*\\*|*\$*|*\`*)
      die "Argument --egress-label contains forbidden characters."
      ;;
  esac
  if [[ "${#val}" -gt 48 ]]; then
    die "Argument --egress-label exceeds 48 characters."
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

validate_network_name() {
  local val="$1"
  validate_no_ctrl "--network-name" "$val"
  case "$val" in
    *\**|*\?*)
      die "Wildcards (* or ?) are strictly forbidden in --network-name."
      ;;
    -*|*\"*|*\'*|*\\*|*\$*|*\`*|*\;*|*\|*|*\&*|*\<*|*\>*|*[[:space:]]*)
      die "Argument --network-name contains forbidden characters."
      ;;
  esac
  if [[ ! "$val" =~ ^[A-Za-z0-9._-]+$ ]] || [[ "${#val}" -gt 64 ]]; then
    die "Invalid --network-name value (1-64 chars, [A-Za-z0-9._-] only)."
  fi
}

validate_network_secret() {
  local val="$1"
  validate_no_ctrl "--network-secret" "$val"
  if [[ -z "$val" || "${#val}" -gt 128 ]]; then
    die "Invalid --network-secret length (expected 1-128 chars)."
  fi
}

append_tunnel_peers() {
  local raw="$1"
  validate_no_ctrl "--peers" "$raw"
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
        die "Argument --peers contains forbidden characters: ${item}"
        ;;
    esac
    if ! printf '%s\n' "$item" | grep -Eq '^(tcp|udp|wg|ws|wss|quic)://(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+)(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,;=-]*)?$'; then
      if [[ "$had_noglob" != "1" ]]; then set +f; fi
      die "Invalid --peers URI: ${item}"
    fi
    TUNNEL_PEERS+=("$item")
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
成蹊 CairnOS 服务器部署向导
================================================================
  [1] 私有组网中继节点（EasyTier 中继，用于公司/家庭内网互联）[默认推荐]
  [2] EasyTier 私有加密隧道出口（无前置加速直连首选，KCP/UDP + BBR）
  [3] 标准固定出口网关（免 Docker 原生 Nginx TLS 443 + 回环 Squid，适合已有前置中转）
  [4] 私有中继 + 标准固定出口（单机共存）
  [5] 仅执行 10 秒只读环境体检（不修改系统）

提示：如需「固定出口 + 24×7 AI 算力节点」一体化自动并网，请从成蹊 CairnOS
路由器后台「AI 服务 → 算力源与 Key」一键复制带一次性配对码的命令运行。
================================================================
EOF
  local choice=""
  printf '请选择部署模式 [1-5，直接回车默认 1]: ' >&2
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
      MODE="tunnel"
      ;;
    3)
      MODE="egress"
      ;;
    4)
      MODE="all"
      ;;
    5)
      CHECK_ONLY="1"
      return 0
      ;;
    *)
      die "无效选项: '${choice}'（请输入 1-5，或直接回车选择默认项 1）"
      ;;
  esac

  if [[ ( "$MODE" == "relay" || "$MODE" == "all" ) && -z "$WHITELIST" ]]; then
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

  if [[ "$MODE" == "tunnel" ]]; then
    if [[ -z "$NETWORK_NAME" ]]; then
      local t_net=""
      printf '请输入私有隧道网络名称（禁填 * 或 ?）: ' >&2
      if ! IFS= read -r t_net; then
        printf '\n' >&2
        die "Interactive input cancelled."
      fi
      t_net="${t_net%$'\r'}"
      [[ -z "$t_net" ]] && die "网络名称不能为空。"
      validate_network_name "$t_net"
      NETWORK_NAME="$t_net"
    fi
    if [[ -z "$NETWORK_SECRET" ]]; then
      local t_sec=""
      printf '请输入私有隧道密钥（输入不回显）: ' >&2
      if ! IFS= read -r -s t_sec; then
        printf '\n' >&2
        die "Interactive input cancelled."
      fi
      printf '\n' >&2
      t_sec="${t_sec%$'\r'}"
      [[ -z "$t_sec" ]] && die "网络密钥不能为空。"
      validate_network_secret "$t_sec"
      NETWORK_SECRET="$t_sec"
    fi
    if [[ ${#TUNNEL_PEERS[@]} -eq 0 ]]; then
      local t_peers=""
      printf '请输入可选中继/对端节点 URI（逗号分隔，直连模式直接回车跳过）: ' >&2
      if IFS= read -r t_peers; then
        t_peers="${t_peers%$'\r'}"
        if [[ -n "$t_peers" ]]; then
          append_tunnel_peers "$t_peers"
        fi
      fi
    fi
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
      --tunnel-port)
        require_arg "$@"
        validate_port "$1" "$2"
        TUNNEL_PORT="$2"
        shift 2
        ;;
      --rpc-port)
        require_arg "$@"
        validate_port "$1" "$2"
        TUNNEL_RPC_PORT="$2"
        shift 2
        ;;
      --network-name)
        require_arg "$@"
        validate_network_name "$2"
        NETWORK_NAME="$2"
        shift 2
        ;;
      --network-secret)
        require_arg "$@"
        validate_network_secret "$2"
        NETWORK_SECRET="$2"
        shift 2
        ;;
      --peers)
        require_arg "$@"
        append_tunnel_peers "$2"
        shift 2
        ;;
      --retire-legacy-443)
        RETIRE_LEGACY_443="1"
        shift
        ;;
      --egress-port)
        require_arg "$@"
        validate_port "$1" "$2"
        EGRESS_PORT="$2"
        shift 2
        ;;
      --egress-label)
        require_arg "$@"
        validate_label "$2"
        EGRESS_LABEL="$2"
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
    relay|egress|tunnel|all|residential-node|check) ;;
    "")
      die "Missing required argument: --mode <relay|egress|tunnel|all|residential-node|check> (or --check)"
      ;;
    *)
      die "Invalid --mode: '${MODE}' (expected relay, egress, tunnel, all, residential-node, or check)"
      ;;
  esac

  if [[ "$RETIRE_LEGACY_443" == "1" && "$MODE" != "tunnel" ]]; then
    die "--retire-legacy-443 is only valid with --mode tunnel."
  fi

  if [[ "$MODE" == "tunnel" ]]; then
    if [[ -z "$NETWORK_NAME" && -n "$MESH_NAME" ]]; then
      validate_network_name "$MESH_NAME"
      NETWORK_NAME="$MESH_NAME"
    fi
    if [[ -z "$NETWORK_SECRET" && -n "$MESH_SECRET" ]]; then
      validate_network_secret "$MESH_SECRET"
      NETWORK_SECRET="$MESH_SECRET"
    fi
    if [[ ${#TUNNEL_PEERS[@]} -eq 0 && ${#MESH_PEERS[@]} -gt 0 ]]; then
      TUNNEL_PEERS=("${MESH_PEERS[@]}")
    fi
    if [[ -z "$NETWORK_NAME" ]]; then
      die "--network-name <NAME> is required when --mode is 'tunnel'."
    fi
    if [[ -z "$NETWORK_SECRET" ]]; then
      die "--network-secret <SECRET> is required when --mode is 'tunnel'."
    fi
    if [[ "$TUNNEL_PORT" == "$TUNNEL_RPC_PORT" ]]; then
      die "--tunnel-port (${TUNNEL_PORT}) and --rpc-port (${TUNNEL_RPC_PORT}) must differ."
    fi
  fi

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    if [[ -z "$WHITELIST" ]]; then
      die "--whitelist <NET_NAME> is required when --mode is '${MODE}'."
    fi
  fi

  if [[ "$MODE" == "all" && "$RELAY_PORT" == "$EGRESS_PORT" ]]; then
    die "--relay-port (${RELAY_PORT}) and --egress-port (${EGRESS_PORT}) must differ when --mode is 'all'."
  fi

  if [[ "$MODE" == "residential-node" ]]; then
    if [[ -z "$ROUTER_URL" ]]; then
      die "--router <URL> is required when --mode is 'residential-node'."
    fi
    if [[ -z "$PAIR_CODE" && -z "$HOST_TOKEN" ]]; then
      die "--pair-code <CODE> (or --token <TOKEN>) is required when --mode is 'residential-node'."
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
    if [[ "$MODE" == "tunnel" ]]; then
      HOSTNAME_VAL="cairn-tunnel-${short_host}"
    else
      HOSTNAME_VAL="cairn-relay-${short_host}"
    fi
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
    "${GH_RAW_BASE_URL}/${name}" \
    "https://gh-proxy.org/${GH_RAW_BASE_URL}/${name}" \
    "https://cdn.gh-proxy.com/${GH_RAW_BASE_URL}/${name}"
}

download_verified_compute_script() {
  local dest="$1"

  download_verified_from_urls "$COMPUTE_SCRIPT_NAME" "$COMPUTE_SCRIPT_SHA256" "$dest" \
    "${COS_COMPUTE_BASE_URL}/${COMPUTE_SCRIPT_NAME}" \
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
  local fallback="${2:-ERR_EGRESS_HEALTH}"
  case "$raw" in
    "") printf '%s' "" ;;
    ERR_PORT_443_BUSY|ERR_APT_LOCK|ERR_APT_FAILED|ERR_UNSUPPORTED_OS|ERR_NO_IPV4_ROUTE|ERR_MESH_NO_IP|ERR_EGRESS_HEALTH|ERR_TLS_PIN|ERR_RELAY_FAILED)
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
  DIAG_CODE="CRNV-${day_str}-${suffix}"
}

generate_diag_code() {
  ensure_diag_code
  printf '%s' "$DIAG_CODE"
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

extract_cairn_err_field() {
  local log_path="$1"
  local key="$2"
  if [[ ! -r "$log_path" ]]; then
    return 0
  fi
  grep "^${key}=" "$log_path" 2>/dev/null | tail -n 1 | cut -d'=' -f2- | tr -d '\r\n' || true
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

check_port_443_free() {
  if command -v ss >/dev/null 2>&1; then
    if ss -tln 2>/dev/null | awk 'NR>1 {print $4}' | grep -Eq '(:|\.)443$'; then
      printf '%s' "false"
      return 0
    fi
    printf '%s' "true"
    return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    if netstat -tln 2>/dev/null | awk 'NR>2 {print $4}' | grep -Eq '(:|\.)443$'; then
      printf '%s' "false"
      return 0
    fi
    printf '%s' "true"
    return 0
  fi
  local tcp_files=()
  [[ -r /proc/net/tcp ]] && tcp_files+=(/proc/net/tcp)
  [[ -r /proc/net/tcp6 ]] && tcp_files+=(/proc/net/tcp6)
  if [[ ${#tcp_files[@]} -gt 0 ]]; then
    if awk 'FNR>1 && $4=="0A" && toupper($2) ~ /:01BB$/ { found=1; exit } END { exit !found }' "${tcp_files[@]}" 2>/dev/null; then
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

  local port_443_free=""
  port_443_free="$(check_port_443_free)"

  ensure_diag_code
  local diag_code="$DIAG_CODE"
  local fp_os fp_virt fp_ram fp_v6 fp_iface
  fp_os="$(detect_os_slug)"
  fp_virt="$(printf '%s' "$virt_val" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9._-' | cut -c1-16)"
  [[ -z "$fp_virt" ]] && fp_virt="unknown"
  fp_ram="$(detect_ram_tier)"
  fp_v6="$(detect_has_ipv6)"
  fp_iface="$(detect_default_iface)"

  if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    CHK_OS="$os_label" CHK_ARCH="$arch_val" CHK_VIRT="$virt_val" \
    CHK_RAM_TOTAL="$ram_total_mb" CHK_RAM_AVAIL="$ram_avail_mb" \
    CHK_DISK_FREE="$disk_free_gb" CHK_P443_FREE="$port_443_free" \
    CHK_DIAG_CODE="$diag_code" CHK_FP_OS="$fp_os" CHK_FP_VIRT="$fp_virt" \
    CHK_FP_RAM="$fp_ram" CHK_FP_V6="$fp_v6" CHK_FP_IFACE="$fp_iface" \
    CHK_START_EPOCH="$SETUP_START_EPOCH" \
    python3 - <<'PYEOF'
import concurrent.futures
import json
import os
import re
import subprocess
import time

def run_curl(args, timeout=4):
    try:
        proc = subprocess.run(
            ["curl", "-sS", "--connect-timeout", "2", "--max-time", "3"] + args,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            text=True,
        )
        return proc.returncode, proc.stdout.strip()
    except Exception:
        return 1, ""

def sanitize_asn(val):
    s = re.sub(r"[^A-Z0-9]", "", str(val or "").upper())
    return s if re.fullmatch(r"AS[0-9]{1,10}", s) else "unknown"

def sanitize_region(cc, reg):
    c = re.sub(r"[^A-Z]", "", str(cc or "").upper())[:2]
    r = re.sub(r"[^A-Z0-9]", "", str(reg or "").upper())[:12]
    if len(c) == 2 and r:
        cand = f"{c}-{r}"[:16]
    elif len(c) == 2:
        cand = c
    else:
        return "unknown"
    return cand if re.fullmatch(r"[A-Z]{2}(-[A-Z0-9]{1,12})?", cand) else "unknown"

def probe_geo():
    info = {
        "public_ip": "",
        "country": "",
        "country_code": "",
        "region_code": "",
        "city": "",
        "asn": "",
        "org": "",
        "proxy": None,
        "hosting": None,
    }
    rc, out = run_curl(["http://ip-api.com/json/?fields=status,query,country,countryCode,region,city,as,org,isp,proxy,hosting"])
    if rc == 0 and out:
        try:
            d = json.loads(out)
            if d.get("status") == "success":
                as_raw = str(d.get("as", "") or "").strip()
                asn = as_raw.split()[0] if as_raw else ""
                org = str(d.get("org", "") or d.get("isp", "") or "").strip()
                if not org and as_raw:
                    parts = as_raw.split(None, 1)
                    org = parts[1] if len(parts) > 1 else as_raw
                info["public_ip"] = str(d.get("query", "") or "").strip()
                info["country"] = str(d.get("country", "") or "").strip()
                info["country_code"] = str(d.get("countryCode", "") or "").strip()
                info["region_code"] = str(d.get("region", "") or "").strip()
                info["city"] = str(d.get("city", "") or "").strip()
                info["asn"] = asn
                info["org"] = org
                info["proxy"] = bool(d.get("proxy")) if "proxy" in d else None
                info["hosting"] = bool(d.get("hosting")) if "hosting" in d else None
                return info
        except Exception:
            pass
    rc2, out2 = run_curl(["https://ipinfo.io/json"])
    if rc2 == 0 and out2:
        try:
            d2 = json.loads(out2)
            org_raw = str(d2.get("org", "") or "").strip()
            parts = org_raw.split(None, 1)
            asn = parts[0] if parts and parts[0].upper().startswith("AS") else ""
            org = parts[1] if asn and len(parts) > 1 else org_raw
            info["public_ip"] = str(d2.get("ip", "") or "").strip()
            info["country"] = str(d2.get("country", "") or "").strip()
            info["country_code"] = str(d2.get("country", "") or "").strip()
            info["region_code"] = str(d2.get("region", "") or "").strip()
            info["city"] = str(d2.get("city", "") or "").strip()
            info["asn"] = asn
            info["org"] = org
            return info
        except Exception:
            pass
    rc3, out3 = run_curl(["https://api.ipify.org"])
    if rc3 == 0 and out3:
        info["public_ip"] = out3.splitlines()[0].strip()
    return info

def probe_ai(url):
    rc, out = run_curl(["-o", "/dev/null", "-w", "%{http_code}", url])
    code = 0
    if out.isdigit():
        code = int(out)
    ip_ok = (code > 0 and code not in (403, 451))
    return {"http_code": code, "ip_ok": ip_ok}

with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
    f_geo = ex.submit(probe_geo)
    f_oai = ex.submit(probe_ai, "https://api.openai.com/v1/models")
    f_ant = ex.submit(probe_ai, "https://api.anthropic.com/v1/messages")
    f_xai = ex.submit(probe_ai, "https://api.x.ai/v1/models")
    geo = f_geo.result()
    ai_endpoints = {
        "openai": f_oai.result(),
        "anthropic": f_ant.result(),
        "xai": f_xai.result(),
    }

try:
    ram_total = int(os.environ.get("CHK_RAM_TOTAL", "0"))
except Exception:
    ram_total = 0
try:
    ram_avail = int(os.environ.get("CHK_RAM_AVAIL", "0"))
except Exception:
    ram_avail = 0
try:
    disk_free = float(os.environ.get("CHK_DISK_FREE", "0.0"))
except Exception:
    disk_free = 0.0
try:
    start_ep = int(os.environ.get("CHK_START_EPOCH", "0"))
    now_ep = int(time.time())
    duration_sec = max(0, now_ep - start_ep) if start_ep > 0 else 0
except Exception:
    duration_sec = 0

env_fp = {
    "os": os.environ.get("CHK_FP_OS", "unknown") or "unknown",
    "virt": os.environ.get("CHK_FP_VIRT", "unknown") or "unknown",
    "ram_tier": os.environ.get("CHK_FP_RAM", "unknown") or "unknown",
    "has_ipv6": os.environ.get("CHK_FP_V6", "false") == "true",
    "default_iface": os.environ.get("CHK_FP_IFACE", "unknown") or "unknown",
    "asn": sanitize_asn(geo.get("asn", "")),
    "region": sanitize_region(geo.get("country_code", ""), geo.get("region_code", "")),
}

report = {
    "mode": "check-only",
    "ok": True,
    "diag_code": os.environ.get("CHK_DIAG_CODE", ""),
    "env_fingerprint": env_fp,
    "error_code": "",
    "error_detail": "",
    "duration_sec": duration_sec,
    "public_ip": geo["public_ip"],
    "country": geo["country"],
    "city": geo["city"],
    "asn": geo["asn"],
    "org": geo["org"],
    "proxy": geo["proxy"],
    "hosting": geo["hosting"],
    "virt": os.environ.get("CHK_VIRT", "unknown"),
    "os": os.environ.get("CHK_OS", "unknown"),
    "arch": os.environ.get("CHK_ARCH", "unknown"),
    "ram_total_mb": ram_total,
    "ram_avail_mb": ram_avail,
    "disk_free_gb": disk_free,
    "port_443_free": os.environ.get("CHK_P443_FREE", "true") == "true",
    "ai_endpoints": ai_endpoints,
}
print("JSON_REPORT=" + json.dumps(report, separators=(",", ":"), ensure_ascii=False))
PYEOF
    return $?
  fi

  # Pure-shell fallback when python3 is absent (still strictly read-only & no ICMP ping)
  local geo_json=""
  local pub_ip="" country="" country_code="" region_code="" city="" asn="" org="" proxy_val="null" hosting_val="null"
  local oai_code="0" ant_code="0" xai_code="0"
  if command -v curl >/dev/null 2>&1; then
    geo_json="$(curl -sS --connect-timeout 3 --max-time 4 "http://ip-api.com/json/?fields=status,query,country,countryCode,region,city,as,org,isp,proxy,hosting" 2>/dev/null || true)"
    if [[ -n "$geo_json" ]]; then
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
      local p_raw h_raw
      p_raw="$(extract_json_raw "$geo_json" "proxy")"
      h_raw="$(extract_json_raw "$geo_json" "hosting")"
      [[ "$p_raw" == "true" || "$p_raw" == "false" ]] && proxy_val="$p_raw"
      [[ "$h_raw" == "true" || "$h_raw" == "false" ]] && hosting_val="$h_raw"
    fi
    [[ -z "$pub_ip" ]] && pub_ip="$(curl -sS --connect-timeout 2 --max-time 3 "https://api.ipify.org" 2>/dev/null | tr -d '\r\n' || true)"
    oai_code="$(curl -sS --connect-timeout 2 --max-time 3 -o /dev/null -w '%{http_code}' "https://api.openai.com/v1/models" 2>/dev/null || true)"
    ant_code="$(curl -sS --connect-timeout 2 --max-time 3 -o /dev/null -w '%{http_code}' "https://api.anthropic.com/v1/messages" 2>/dev/null || true)"
    xai_code="$(curl -sS --connect-timeout 2 --max-time 3 -o /dev/null -w '%{http_code}' "https://api.x.ai/v1/models" 2>/dev/null || true)"
  fi
  case "$oai_code" in [1-9][0-9][0-9]) ;; *) oai_code="0" ;; esac
  case "$ant_code" in [1-9][0-9][0-9]) ;; *) ant_code="0" ;; esac
  case "$xai_code" in [1-9][0-9][0-9]) ;; *) xai_code="0" ;; esac
  local oai_ok="false" ant_ok="false" xai_ok="false"
  [[ "$oai_code" -gt 0 && "$oai_code" -ne 403 && "$oai_code" -ne 451 ]] && oai_ok="true"
  [[ "$ant_code" -gt 0 && "$ant_code" -ne 403 && "$ant_code" -ne 451 ]] && ant_ok="true"
  [[ "$xai_code" -gt 0 && "$xai_code" -ne 403 && "$xai_code" -ne 451 ]] && xai_ok="true"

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

  printf 'JSON_REPORT={"mode":"check-only","ok":true,"diag_code":"%s","env_fingerprint":%s,"error_code":"","error_detail":"","duration_sec":%s,"public_ip":"%s","country":"%s","city":"%s","asn":"%s","org":"%s","proxy":%s,"hosting":%s,"virt":"%s","os":"%s","arch":"%s","ram_total_mb":%s,"ram_avail_mb":%s,"disk_free_gb":%s,"port_443_free":%s,"ai_endpoints":{"openai":{"http_code":%s,"ip_ok":%s},"anthropic":{"http_code":%s,"ip_ok":%s},"xai":{"http_code":%s,"ip_ok":%s}}}\n' \
    "$(json_escape "$diag_code")" \
    "$env_fp_json" \
    "$dur_sec" \
    "$(json_escape "$pub_ip")" \
    "$(json_escape "$country")" \
    "$(json_escape "$city")" \
    "$(json_escape "$asn")" \
    "$(json_escape "$org")" \
    "$proxy_val" \
    "$hosting_val" \
    "$(json_escape "$virt_val")" \
    "$(json_escape "$os_label")" \
    "$(json_escape "$arch_val")" \
    "$ram_total_mb" \
    "$ram_avail_mb" \
    "$disk_free_gb" \
    "$port_443_free" \
    "$oai_code" "$oai_ok" \
    "$ant_code" "$ant_ok" \
    "$xai_code" "$xai_ok"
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

register_egress_slot() {
  local cfg_path="/etc/cairn-compute-agent/config.json"
  local uri_file="/etc/cairn-egress/import-uri.txt"
  local out_file="$1"

  local cfg_router=""
  local cfg_token=""
  local cfg_node_id=""
  cfg_router="$(read_agent_config_field "$cfg_path" "router_url" 2>/dev/null || true)"
  cfg_token="$(read_agent_config_field "$cfg_path" "host_token" 2>/dev/null || true)"
  cfg_node_id="$(read_agent_config_field "$cfg_path" "node_id" 2>/dev/null || true)"
  [[ -z "$cfg_router" ]] && cfg_router="$ROUTER_URL"

  if [[ -z "$cfg_router" || -z "$cfg_token" ]]; then
    printf '{"ok":false,"error":"missing_agent_config","http_code":0}\n' > "$out_file"
    return 1
  fi

  if [[ ! -r "$uri_file" ]]; then
    printf '{"ok":false,"error":"missing_import_uri_file","http_code":0}\n' > "$out_file"
    return 1
  fi

  local payload_file="${TMP_DIR}/register-egress-payload.json"
  local curl_cfg="${TMP_DIR}/register-egress-curl.cfg"
  local resp_file="${TMP_DIR}/register-egress-resp.json"

  rm -f "$payload_file" "$curl_cfg" "$resp_file"

  if command -v python3 >/dev/null 2>&1; then
    (
      umask 077
      URI_FILE="$uri_file" EGRESS_LBL="$EGRESS_LABEL" AGENT_NODE_ID="$cfg_node_id" \
      PAYLOAD_FILE="$payload_file" python3 - <<'PYEOF'
import json
import os
import sys

uri_val = ""
with open(os.environ["URI_FILE"], "r", encoding="utf-8") as fh:
    for line in fh:
        s = line.strip()
        if s.startswith("cairntransit://v1/"):
            uri_val = s
            break
if not uri_val:
    sys.exit(2)

payload = {
    "import_uri": uri_val,
    "label": os.environ.get("EGRESS_LBL", "").strip(),
    "node_id": os.environ.get("AGENT_NODE_ID", "").strip(),
}
with open(os.environ["PAYLOAD_FILE"], "w", encoding="utf-8") as out:
    json.dump(payload, out, separators=(",", ":"))
PYEOF
    ) || {
      rm -f "$payload_file"
      printf '{"ok":false,"error":"invalid_import_uri_file","http_code":0}\n' > "$out_file"
      return 1
    }
  else
    local raw_uri=""
    raw_uri="$(grep -m1 '^cairntransit://v1/' "$uri_file" 2>/dev/null | tr -d '\r\n' || true)"
    if [[ -z "$raw_uri" ]]; then
      printf '{"ok":false,"error":"invalid_import_uri_file","http_code":0}\n' > "$out_file"
      return 1
    fi
    (
      umask 077
      printf '{"import_uri":"%s","label":"%s","node_id":"%s"}' \
        "$(json_escape "$raw_uri")" \
        "$(json_escape "$EGRESS_LABEL")" \
        "$(json_escape "$cfg_node_id")" > "$payload_file"
    )
    unset raw_uri
  fi
  chmod 0600 "$payload_file"

  local endpoint="${cfg_router%/}/api/ai-bus/compute-node/register-egress"
  (
    umask 077
    {
      printf 'header = "Authorization: Bearer %s"\n' "$cfg_token"
      printf 'header = "Content-Type: application/json"\n'
      printf 'header = "Accept: application/json"\n'
    } > "$curl_cfg"
  )
  chmod 0600 "$curl_cfg"
  unset cfg_token

  local attempt=1
  local http_code="0"
  while [[ "$attempt" -le 3 ]]; do
    rm -f "$resp_file"
    http_code="$(curl -sS --connect-timeout 8 --max-time 20 \
      -K "$curl_cfg" \
      -X POST \
      --data-binary "@${payload_file}" \
      -o "$resp_file" \
      -w '%{http_code}' \
      "$endpoint" 2>> "$LOG_FILE" || true)"
    if [[ ! "$http_code" =~ ^[1-9][0-9]{2}$ ]]; then
      http_code="0"
    fi
    if [[ "$http_code" == "200" ]]; then
      break
    fi
    printf '[setup.sh] register-egress attempt %d returned HTTP %s\n' "$attempt" "$http_code" >> "$LOG_FILE"
    if [[ "$attempt" -lt 3 ]]; then
      sleep 2
    fi
    attempt=$(( attempt + 1 ))
  done

  rm -f "$payload_file" "$curl_cfg"

  if [[ "$http_code" == "200" && -s "$resp_file" ]]; then
    if command -v python3 >/dev/null 2>&1; then
      RESP_FILE="$resp_file" HTTP_CODE="$http_code" python3 - <<'PYEOF' > "$out_file"
import json
import os
import sys

try:
    with open(os.environ["RESP_FILE"], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    ok = bool(data.get("ok"))
    out = {
        "ok": ok,
        "slot_id": str(data.get("slot_id", "")),
        "slot_name": str(data.get("slot_name", "")),
        "action": str(data.get("action", "")),
        "host": str(data.get("host", "")),
        "port": data.get("port"),
        "http_code": int(os.environ["HTTP_CODE"]),
    }
    print(json.dumps(out, separators=(",", ":")))
    sys.exit(0 if ok else 1)
except Exception:
    print(json.dumps({"ok": False, "error": "invalid_router_response", "http_code": int(os.environ["HTTP_CODE"])}, separators=(",", ":")))
    sys.exit(1)
PYEOF
      local py_rc=$?
      rm -f "$resp_file"
      return "$py_rc"
    else
      local r_body
      r_body="$(cat "$resp_file" 2>/dev/null || true)"
      rm -f "$resp_file"
      local r_ok r_sid r_sname r_act r_host r_port
      r_ok="$(extract_json_raw "$r_body" "ok")"
      r_sid="$(extract_json_str "$r_body" "slot_id")"
      r_sname="$(extract_json_str "$r_body" "slot_name")"
      r_act="$(extract_json_str "$r_body" "action")"
      r_host="$(extract_json_str "$r_body" "host")"
      r_port="$(extract_json_raw "$r_body" "port")"
      [[ -z "$r_port" ]] && r_port="null"
      if [[ "$r_ok" == "true" ]]; then
        printf '{"ok":true,"slot_id":"%s","slot_name":"%s","action":"%s","host":"%s","port":%s,"http_code":200}\n' \
          "$(json_escape "$r_sid")" \
          "$(json_escape "$r_sname")" \
          "$(json_escape "$r_act")" \
          "$(json_escape "$r_host")" \
          "$r_port" > "$out_file"
        return 0
      fi
      printf '{"ok":false,"error":"router_rejected","http_code":200}\n' > "$out_file"
      return 1
    fi
  fi

  rm -f "$resp_file"
  printf '{"ok":false,"error":"http_request_failed","http_code":%s}\n' "${http_code:-0}" > "$out_file"
  return 1
}

emit_combined_json() {
  local relay_line="$1"
  local egress_line="$2"
  local compute_json="${3:-}"
  local slot_reg_json="${4:-}"
  local error_code="${5:-}"
  local error_hint="${6:-}"
  local error_detail="${7:-}"
  local tunnel_json="${8:-}"

  probe_asn_region_fast
  ensure_diag_code
  local diag_code="$DIAG_CODE"
  local env_fp_json=""
  env_fp_json="$(build_env_fingerprint_json "$CACHED_ASN" "$CACHED_REGION")"
  local dur_sec=""
  dur_sec="$(calc_duration_sec)"
  error_detail="$(sanitize_error_detail "$error_detail")"

  if command -v python3 >/dev/null 2>&1; then
    RELAY_LINE="$relay_line" EGRESS_LINE="$egress_line" \
    COMPUTE_JSON="$compute_json" SLOT_REG_JSON="$slot_reg_json" \
    TUNNEL_JSON="$tunnel_json" \
    SETUP_MODE="$MODE" SETUP_LOG="$LOG_FILE" \
    SETUP_ERR_CODE="$error_code" SETUP_ERR_HINT="$error_hint" \
    SETUP_ERR_DETAIL="$error_detail" \
    SETUP_DIAG_CODE="$diag_code" SETUP_ENV_FP="$env_fp_json" \
    SETUP_DURATION_SEC="$dur_sec" \
    python3 - <<'PYEOF'
import json
import os
import re
import sys

VALID_ERROR_CODES = {
    "ERR_PORT_443_BUSY",
    "ERR_APT_LOCK",
    "ERR_APT_FAILED",
    "ERR_UNSUPPORTED_OS",
    "ERR_NO_IPV4_ROUTE",
    "ERR_MESH_NO_IP",
    "ERR_EGRESS_HEALTH",
    "ERR_TLS_PIN",
    "ERR_RELAY_FAILED",
}

mode = os.environ["SETUP_MODE"]
log_file = os.environ["SETUP_LOG"]
relay_raw = os.environ.get("RELAY_LINE", "").strip()
egress_raw = os.environ.get("EGRESS_LINE", "").strip()
compute_raw = os.environ.get("COMPUTE_JSON", "").strip()
slot_reg_raw = os.environ.get("SLOT_REG_JSON", "").strip()
tunnel_raw = os.environ.get("TUNNEL_JSON", "").strip()
diag_code = os.environ.get("SETUP_DIAG_CODE", "").strip()

try:
    env_fp = json.loads(os.environ.get("SETUP_ENV_FP", "{}"))
    if not isinstance(env_fp, dict):
        env_fp = {}
except Exception:
    env_fp = {}
for k, dv in (
    ("os", "unknown"),
    ("virt", "unknown"),
    ("ram_tier", "unknown"),
    ("has_ipv6", False),
    ("default_iface", "unknown"),
    ("asn", "unknown"),
    ("region", "unknown"),
):
    env_fp.setdefault(k, dv)

try:
    duration_sec = max(0, int(os.environ.get("SETUP_DURATION_SEC", "0")))
except Exception:
    duration_sec = 0

def parse_report(line):
    if not line:
        return None
    if line.startswith("JSON_REPORT="):
        line = line[len("JSON_REPORT="):]
    try:
        return json.loads(line)
    except Exception:
        return None

r_src = parse_report(relay_raw)
e_src = parse_report(egress_raw)
c_src = parse_report(compute_raw)
s_src = parse_report(slot_reg_raw)
t_src = parse_report(tunnel_raw)

relay_obj = None
if mode in ("relay", "all"):
    if r_src:
        r_ok = (
            r_src.get("service") == "active"
            and bool(r_src.get("tcp_listen"))
            and bool(r_src.get("udp_listen"))
        )
        relay_obj = {
            "ok": r_ok,
            "port": r_src.get("port"),
            "peer_uris": r_src.get("peer_uris", ""),
            "service": r_src.get("service", "unknown"),
        }
    else:
        relay_obj = {"ok": False, "port": None, "peer_uris": "", "service": "unknown"}

egress_obj = None
if mode in ("egress", "all", "residential-node"):
    if e_src:
        e_ok = (
            e_src.get("nginx") == "active"
            and e_src.get("squid") == "active"
            and bool(e_src.get("port_listen"))
            and bool(e_src.get("no_407_ok"))
            and bool(e_src.get("auth_ok"))
        )
        egress_obj = {
            "ok": e_ok,
            "port": e_src.get("port"),
            "tls_pin_sha256": e_src.get("tls_pin_sha256", ""),
            "nginx": e_src.get("nginx", "unknown"),
            "squid": e_src.get("squid", "unknown"),
            "no_407_ok": bool(e_src.get("no_407_ok")),
            "auth_ok": bool(e_src.get("auth_ok")),
            "cred_file": e_src.get("cred_file", "/etc/cairn-egress/import-uri.txt"),
        }
    else:
        egress_obj = {
            "ok": False,
            "port": None,
            "tls_pin_sha256": "",
            "nginx": "unknown",
            "squid": "unknown",
            "no_407_ok": False,
            "auth_ok": False,
            "cred_file": "/etc/cairn-egress/import-uri.txt",
        }

compute_obj = None
slot_reg_obj = None
tunnel_obj = None
if mode == "residential-node":
    compute_obj = c_src if isinstance(c_src, dict) else {"ok": False, "service": "unknown"}
    slot_reg_obj = s_src if isinstance(s_src, dict) else {"ok": False, "error": "not_run"}
if mode == "tunnel":
    tunnel_obj = t_src if isinstance(t_src, dict) else {"ok": False, "service": "unknown", "retired_legacy_443": False}

public_ip = ""
if r_src and r_src.get("public_ip"):
    public_ip = r_src["public_ip"]
elif e_src and e_src.get("public_ip"):
    public_ip = e_src["public_ip"]
elif isinstance(t_src, dict) and t_src.get("public_ip"):
    public_ip = t_src["public_ip"]

overall_ok = True
if relay_obj is not None and not relay_obj.get("ok"):
    overall_ok = False
if egress_obj is not None and not egress_obj.get("ok"):
    overall_ok = False
if compute_obj is not None and not compute_obj.get("ok"):
    overall_ok = False
if slot_reg_obj is not None and not slot_reg_obj.get("ok"):
    overall_ok = False
if tunnel_obj is not None and not tunnel_obj.get("ok"):
    overall_ok = False

err_code = os.environ.get("SETUP_ERR_CODE", "").strip()
err_hint = os.environ.get("SETUP_ERR_HINT", "").strip()
err_detail = re.sub(r"[^A-Za-z0-9._-]", "", os.environ.get("SETUP_ERR_DETAIL", "").strip())[:32]

if overall_ok:
    err_code = ""
    err_detail = ""
    err_hint = ""
else:
    if err_code not in VALID_ERROR_CODES:
        if relay_obj is not None and not relay_obj.get("ok"):
            err_code = "ERR_RELAY_FAILED"
            if not err_hint:
                err_hint = "私有中继部署或自检失败，请检查 11010 TCP/UDP 端口放行与 /tmp/cairn-setup-all.log。"
        elif egress_obj is not None and not egress_obj.get("ok"):
            err_code = "ERR_EGRESS_HEALTH"
            if not err_hint:
                err_hint = "固定出口网关（443）部署或自检失败，请检查 443 端口占用、防火墙放行规则及 /tmp/cairn-setup-all.log。"
        elif compute_obj is not None and not compute_obj.get("ok"):
            err_code = "ERR_MESH_NO_IP"
            if not err_hint:
                err_hint = "算力节点并网或服务启动失败：请确认一次性配对码未过期、路由器地址内网可达后重试。"
        elif slot_reg_obj is not None and not slot_reg_obj.get("ok"):
            err_code = "ERR_EGRESS_HEALTH"
            if not err_detail:
                err_detail = "slot-register"
            if not err_hint:
                err_hint = "固定出口槽位自动入库路由器失败：请检查路由器版本与私网连通性，或查看 /tmp/cairn-setup-all.log。"
        elif tunnel_obj is not None and not tunnel_obj.get("ok"):
            err_code = "ERR_RELAY_FAILED"
            if not err_detail:
                err_detail = "tunnel-health"
            if not err_hint:
                err_hint = "EasyTier 隧道出口部署或自检失败，请检查 11010 TCP/UDP 端口放行与 /tmp/cairn-setup-all.log。"
        else:
            err_code = "ERR_EGRESS_HEALTH"

report = {
    "mode": mode,
    "ok": overall_ok,
    "diag_code": diag_code,
    "env_fingerprint": env_fp,
    "error_code": err_code,
    "error_detail": err_detail,
    "duration_sec": duration_sec,
    "public_ip": public_ip,
    "relay": relay_obj,
    "egress": egress_obj,
    "log_file": log_file,
}
if mode == "tunnel":
    t_out = dict(tunnel_obj)
    t_out.pop("public_ip", None)
    report["tunnel"] = t_out
    report["retired_legacy_443"] = bool(tunnel_obj.get("retired_legacy_443", False))
if mode == "residential-node":
    report["compute"] = compute_obj
    report["slot_register"] = slot_reg_obj
if not overall_ok and err_hint:
    report["error_hint"] = err_hint

print("JSON_REPORT=" + json.dumps(report, separators=(",", ":"), ensure_ascii=False))
sys.exit(0 if overall_ok else 1)
PYEOF
    return $?
  fi

  # Pure shell JSON fallback when python3 is absent
  local r_json="${relay_line#JSON_REPORT=}"
  local e_json="${egress_line#JSON_REPORT=}"
  local pub_ip=""
  local relay_fragment="null"
  local egress_fragment="null"
  local overall_ok="true"
  local r_ok="true"
  local e_ok="true"

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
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

  if [[ "$MODE" == "egress" || "$MODE" == "all" || "$MODE" == "residential-node" ]]; then
    local e_ip e_port e_pin e_ngx e_sqd e_listen e_n407 e_auth e_cred
    e_ip="$(extract_json_str "$e_json" "public_ip")"
    e_port="$(extract_json_raw "$e_json" "port")"
    e_pin="$(extract_json_str "$e_json" "tls_pin_sha256")"
    e_ngx="$(extract_json_str "$e_json" "nginx")"
    e_sqd="$(extract_json_str "$e_json" "squid")"
    e_listen="$(extract_json_raw "$e_json" "port_listen")"
    e_n407="$(extract_json_raw "$e_json" "no_407_ok")"
    e_auth="$(extract_json_raw "$e_json" "auth_ok")"
    e_cred="$(extract_json_str "$e_json" "cred_file")"
    [[ -z "$pub_ip" && -n "$e_ip" ]] && pub_ip="$e_ip"
    [[ -z "$e_port" ]] && e_port="null"
    [[ -z "$e_ngx" ]] && e_ngx="unknown"
    [[ -z "$e_sqd" ]] && e_sqd="unknown"
    [[ "$e_n407" != "true" ]] && e_n407="false"
    [[ "$e_auth" != "true" ]] && e_auth="false"
    [[ -z "$e_cred" ]] && e_cred="/etc/cairn-egress/import-uri.txt"
    e_ok="false"
    if [[ "$e_ngx" == "active" && "$e_sqd" == "active" && "$e_listen" == "true" && "$e_n407" == "true" && "$e_auth" == "true" ]]; then
      e_ok="true"
    else
      overall_ok="false"
    fi
    egress_fragment="{\"ok\":${e_ok},\"port\":${e_port},\"tls_pin_sha256\":\"$(json_escape "$e_pin")\",\"nginx\":\"$(json_escape "$e_ngx")\",\"squid\":\"$(json_escape "$e_sqd")\",\"no_407_ok\":${e_n407},\"auth_ok\":${e_auth},\"cred_file\":\"$(json_escape "$e_cred")\"}"
  fi

  local c_frag="" s_frag="" c_ok="true" s_ok="true"
  if [[ "$MODE" == "residential-node" ]]; then
    c_frag="$compute_json"
    [[ -z "$c_frag" ]] && c_frag='{"ok":false}'
    s_frag="$slot_reg_json"
    [[ -z "$s_frag" ]] && s_frag='{"ok":false}'
    c_ok="$(extract_json_raw "$c_frag" "ok")"
    s_ok="$(extract_json_raw "$s_frag" "ok")"
    [[ "$c_ok" != "true" || "$s_ok" != "true" ]] && overall_ok="false"
  fi

  local t_frag="" t_ok="true" t_retired="false"
  if [[ "$MODE" == "tunnel" ]]; then
    t_frag="$tunnel_json"
    [[ -z "$t_frag" ]] && t_frag='{"ok":false,"service":"unknown","retired_legacy_443":false}'
    t_ok="$(extract_json_raw "$t_frag" "ok")"
    t_retired="$(extract_json_raw "$t_frag" "retired_legacy_443")"
    [[ "$t_retired" != "true" ]] && t_retired="false"
    local t_ip=""
    t_ip="$(extract_json_str "$t_frag" "public_ip")"
    [[ -z "$pub_ip" && -n "$t_ip" ]] && pub_ip="$t_ip"
    [[ "$t_ok" != "true" ]] && overall_ok="false"
  fi

  local hint_extra=""
  if [[ "$overall_ok" == "true" ]]; then
    error_code=""
    error_detail=""
    error_hint=""
  else
    local fallback_code="ERR_EGRESS_HEALTH"
    if [[ ( "$MODE" == "relay" || "$MODE" == "all" ) && "$r_ok" != "true" ]]; then
      fallback_code="ERR_RELAY_FAILED"
      [[ -z "$error_hint" ]] && error_hint="私有中继部署或自检失败，请检查 11010 端口放行与 /tmp/cairn-setup-all.log。"
    elif [[ "$MODE" == "tunnel" && "$t_ok" != "true" ]]; then
      fallback_code="ERR_RELAY_FAILED"
      [[ -z "$error_detail" ]] && error_detail="tunnel-health"
      [[ -z "$error_hint" ]] && error_hint="EasyTier 隧道出口部署或自检失败，请检查 11010 TCP/UDP 端口放行与 /tmp/cairn-setup-all.log。"
    elif [[ "$e_ok" != "true" ]]; then
      fallback_code="ERR_EGRESS_HEALTH"
      [[ -z "$error_hint" ]] && error_hint="固定出口网关（443）部署或自检失败，请检查 443 端口占用与 /tmp/cairn-setup-all.log。"
    elif [[ "$MODE" == "residential-node" && "$c_ok" != "true" ]]; then
      fallback_code="ERR_MESH_NO_IP"
      [[ -z "$error_hint" ]] && error_hint="算力节点并网或服务启动失败，请确认配对码未过期并重试。"
    elif [[ "$MODE" == "residential-node" && "$s_ok" != "true" ]]; then
      fallback_code="ERR_EGRESS_HEALTH"
      [[ -z "$error_detail" ]] && error_detail="slot-register"
      [[ -z "$error_hint" ]] && error_hint="固定出口槽位自动入库路由器失败，请检查路由器私网连通性与 /tmp/cairn-setup-all.log。"
    fi
    error_code="$(normalize_error_code "$error_code" "$fallback_code")"
    [[ -z "$error_code" ]] && error_code="$fallback_code"
    error_detail="$(sanitize_error_detail "$error_detail")"
    [[ -n "$error_hint" ]] && hint_extra=",\"error_hint\":\"$(json_escape "$error_hint")\""
  fi

  if [[ "$MODE" == "residential-node" ]]; then
    printf 'JSON_REPORT={"mode":"%s","ok":%s,"diag_code":"%s","env_fingerprint":%s,"error_code":"%s","error_detail":"%s","duration_sec":%s,"public_ip":"%s","relay":%s,"egress":%s,"compute":%s,"slot_register":%s,"log_file":"%s"%s}\n' \
      "$(json_escape "$MODE")" \
      "$overall_ok" \
      "$(json_escape "$diag_code")" \
      "$env_fp_json" \
      "$(json_escape "$error_code")" \
      "$(json_escape "$error_detail")" \
      "$dur_sec" \
      "$(json_escape "$pub_ip")" \
      "$relay_fragment" \
      "$egress_fragment" \
      "$c_frag" \
      "$s_frag" \
      "$(json_escape "$LOG_FILE")" \
      "$hint_extra"
  elif [[ "$MODE" == "tunnel" ]]; then
    printf 'JSON_REPORT={"mode":"%s","ok":%s,"diag_code":"%s","env_fingerprint":%s,"error_code":"%s","error_detail":"%s","duration_sec":%s,"public_ip":"%s","relay":%s,"egress":%s,"tunnel":%s,"retired_legacy_443":%s,"log_file":"%s"%s}\n' \
      "$(json_escape "$MODE")" \
      "$overall_ok" \
      "$(json_escape "$diag_code")" \
      "$env_fp_json" \
      "$(json_escape "$error_code")" \
      "$(json_escape "$error_detail")" \
      "$dur_sec" \
      "$(json_escape "$pub_ip")" \
      "$relay_fragment" \
      "$egress_fragment" \
      "$t_frag" \
      "$t_retired" \
      "$(json_escape "$LOG_FILE")" \
      "$hint_extra"
  else
    printf 'JSON_REPORT={"mode":"%s","ok":%s,"diag_code":"%s","env_fingerprint":%s,"error_code":"%s","error_detail":"%s","duration_sec":%s,"public_ip":"%s","relay":%s,"egress":%s,"log_file":"%s"%s}\n' \
      "$(json_escape "$MODE")" \
      "$overall_ok" \
      "$(json_escape "$diag_code")" \
      "$env_fp_json" \
      "$(json_escape "$error_code")" \
      "$(json_escape "$error_detail")" \
      "$dur_sec" \
      "$(json_escape "$pub_ip")" \
      "$relay_fragment" \
      "$egress_fragment" \
      "$(json_escape "$LOG_FILE")" \
      "$hint_extra"
  fi

  [[ "$overall_ok" == "true" ]]
}

print_dry_run() {
  local retire_label="false"
  [[ "$RETIRE_LEGACY_443" == "1" ]] && retire_label="true (only after tunnel self-check passes, CairnOS-managed 443 only)"
  cat <<EOF
[setup.sh] DRY-RUN PLAN (no changes made)
  Mode              : ${MODE}
  Whitelist         : ${WHITELIST:-"(not used)"}
  Node Hostname     : ${HOSTNAME_VAL}
  Relay Port        : TCP+UDP ${RELAY_PORT}
  Tunnel Port       : TCP+UDP ${TUNNEL_PORT}
  Tunnel RPC Portal : 127.0.0.1:${TUNNEL_RPC_PORT}
  Tunnel Network    : ${NETWORK_NAME:-"(not used)"}
  Tunnel Secret     : $(redact_val "$NETWORK_SECRET")
  Tunnel Peers      : ${#TUNNEL_PEERS[@]} peer(s)
  Retire Legacy 443 : ${retire_label}
  Egress Port       : TCP ${EGRESS_PORT}
  Egress Label      : ${EGRESS_LABEL}
  Router URL        : ${ROUTER_URL:-"(not used)"}
  Pair Code         : $(redact_val "$PAIR_CODE")
  Host Token        : $(redact_val "$HOST_TOKEN")
  Node Name         : ${NODE_NAME:-"(auto)"}
  Mesh Name         : ${MESH_NAME:-"(not used)"}
  Mesh Secret       : $(redact_val "$MESH_SECRET")
  Mesh Peers        : ${#MESH_PEERS[@]} peer(s)
  Relay SHA-256     : ${RELAY_SCRIPT_SHA256}
  Egress SHA-256    : ${EGRESS_SCRIPT_SHA256}
  Compute SHA-256   : ${COMPUTE_SCRIPT_SHA256}
  Mirrors (4-tier)  : COS -> GitHub Raw -> gh-proxy.org -> cdn.gh-proxy.com
  Log File          : ${LOG_FILE}
  Stdout Policy     : Single-line redacted JSON_REPORT only (zero plaintext secrets)
EOF
}

escape_systemd_env_val() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

detect_tunnel_arch() {
  local raw=""
  raw="$(uname -m 2>/dev/null || printf 'unknown')"
  case "$raw" in
    x86_64|amd64)   printf '%s' "x86_64" ;;
    aarch64|arm64)  printf '%s' "aarch64" ;;
    *)              return 1 ;;
  esac
}

is_not_html_archive() {
  local f="$1"
  if [[ ! -s "$f" ]]; then
    return 1
  fi
  if head -c 256 "$f" 2>/dev/null | grep -Eiq '<!doctype|<html|<head|<title'; then
    return 1
  fi
  return 0
}

extract_zip_safe() {
  local zip_path="$1"
  local dest_dir="$2"
  mkdir -p "$dest_dir"
  if command -v unzip >/dev/null 2>&1; then
    unzip -tq "$zip_path" >/dev/null 2>&1 || return 1
    unzip -oq "$zip_path" -d "$dest_dir" >/dev/null 2>&1 || return 1
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    ZIP_PATH="$zip_path" DEST_DIR="$dest_dir" python3 - <<'PYEOF'
import os, sys, zipfile
zp = os.environ["ZIP_PATH"]
dd = os.environ["DEST_DIR"]
with zipfile.ZipFile(zp, "r") as zf:
    if zf.testzip() is not None:
        sys.exit(1)
    for info in zf.infolist():
        target = os.path.realpath(os.path.join(dd, info.filename))
        base = os.path.realpath(dd)
        if not (target == base or target.startswith(base + os.sep)):
            sys.exit(1)
    zf.extractall(dd)
PYEOF
    return $?
  fi
  return 1
}

install_or_reuse_easytier_for_tunnel() {
  local install_dir="${CAIRN_TUNNEL_INSTALL_DIR:-/opt/easytier}"
  local cand=""
  for cand in "${CAIRN_EASYTIER_CORE_BIN:-}" "${install_dir}/easytier-core" "/usr/local/bin/easytier-core"; do
    if [[ -n "$cand" && -f "$cand" && -x "$cand" ]]; then
      if "$cand" --version >> "$LOG_FILE" 2>&1; then
        printf '[setup.sh] reusing existing easytier-core: %s\n' "$cand" >> "$LOG_FILE"
        printf '%s' "$cand"
        return 0
      fi
    fi
  done
  local from_path=""
  from_path="$(command -v easytier-core 2>/dev/null || true)"
  if [[ -n "$from_path" && -f "$from_path" && -x "$from_path" ]]; then
    if "$from_path" --version >> "$LOG_FILE" 2>&1; then
      printf '[setup.sh] reusing PATH easytier-core: %s\n' "$from_path" >> "$LOG_FILE"
      printf '%s' "$from_path"
      return 0
    fi
  fi

  local et_arch=""
  et_arch="$(detect_tunnel_arch)" || return 2

  local gh_url="https://github.com/EasyTier/EasyTier/releases/download/v${TUNNEL_ET_VERSION}/easytier-linux-${et_arch}-v${TUNNEL_ET_VERSION}.zip"
  local cos_url="${COS_COMPUTE_BASE_URL}/easytier-linux-${et_arch}-v${TUNNEL_ET_VERSION}.zip"
  local urls=()
  if curl -fsSIL --connect-timeout 3 --max-time 3 "https://github.com" >/dev/null 2>&1; then
    urls=("$gh_url" "$cos_url" "https://gh-proxy.org/${gh_url}" "https://cdn.gh-proxy.com/${gh_url}")
  else
    urls=("$cos_url" "https://gh-proxy.org/${gh_url}" "https://cdn.gh-proxy.com/${gh_url}" "$gh_url")
  fi

  local archive="${TMP_DIR}/easytier-tunnel.zip"
  local extract_dir="${TMP_DIR}/easytier-tunnel-extract"
  local downloaded="0"
  local u=""
  for u in "${urls[@]}"; do
    rm -f "$archive"
    rm -rf "$extract_dir"
    printf '[setup.sh] downloading EasyTier v%s (%s) from %s\n' "$TUNNEL_ET_VERSION" "$et_arch" "$u" >> "$LOG_FILE"
    if curl -fsSL --connect-timeout 8 --max-time 180 -o "$archive" "$u" >> "$LOG_FILE" 2>&1; then
      if is_not_html_archive "$archive" && extract_zip_safe "$archive" "$extract_dir"; then
        downloaded="1"
        break
      fi
    fi
  done
  [[ "$downloaded" == "1" ]] || return 1

  local core_found="" cli_found=""
  core_found="$(find "$extract_dir" -type f -name 'easytier-core' | head -n 1 || true)"
  [[ -n "$core_found" ]] || return 1
  is_not_html_archive "$core_found" || return 1

  mkdir -p "$install_dir"
  chmod 0755 "$install_dir"
  local et_bin="${install_dir}/easytier-core"
  local et_cli="${install_dir}/easytier-cli"
  install -m 0755 "$core_found" "${et_bin}.new"
  if ! "${et_bin}.new" --version >> "$LOG_FILE" 2>&1; then
    rm -f "${et_bin}.new"
    return 1
  fi
  mv -f "${et_bin}.new" "$et_bin"

  cli_found="$(find "$extract_dir" -type f -name 'easytier-cli' | head -n 1 || true)"
  if [[ -n "$cli_found" ]] && is_not_html_archive "$cli_found"; then
    install -m 0755 "$cli_found" "${et_cli}.new"
    mv -f "${et_cli}.new" "$et_cli"
  fi
  printf '%s' "$et_bin"
  return 0
}

apply_tunnel_bbr_sysctl() {
  local sysctl_file="${CAIRN_TUNNEL_SYSCTL_FILE:-/etc/sysctl.d/99-cairn-bbr.conf}"
  local bbr_supported="0"
  if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    bbr_supported="1"
  elif command -v modprobe >/dev/null 2>&1 && modprobe tcp_bbr >> "$LOG_FILE" 2>&1 && grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    bbr_supported="1"
  fi

  local tmp_sysctl="${TMP_DIR}/99-cairn-bbr.conf"
  {
    printf '# Managed by CairnOS setup.sh --mode tunnel (idempotent)\n'
    if [[ "$bbr_supported" == "1" ]]; then
      printf 'net.core.default_qdisc = fq\n'
      printf 'net.ipv4.tcp_congestion_control = bbr\n'
    else
      printf '# tcp_bbr not advertised by kernel; degraded safely\n'
    fi
    printf 'net.core.rmem_max = 16777216\n'
    printf 'net.core.wmem_max = 16777216\n'
    printf 'net.core.rmem_default = 2097152\n'
    printf 'net.core.wmem_default = 2097152\n'
    printf 'net.ipv4.ip_forward = 1\n'
  } > "$tmp_sysctl"

  local sysctl_dir=""
  sysctl_dir="$(dirname "$sysctl_file")"
  if mkdir -p "$sysctl_dir" 2>> "$LOG_FILE" && install -m 0644 "$tmp_sysctl" "$sysctl_file" 2>> "$LOG_FILE"; then
    if command -v sysctl >/dev/null 2>&1; then
      sysctl -p "$sysctl_file" >> "$LOG_FILE" 2>&1 || printf '[setup.sh] WARN: sysctl -p partial apply (restricted/container kernel)\n' >> "$LOG_FILE"
    fi
  else
    printf '[setup.sh] WARN: unable to write %s (restricted environment); continuing safely\n' "$sysctl_file" >> "$LOG_FILE"
  fi
}

configure_tunnel_firewall() {
  local port="$1"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    ufw allow "${port}/tcp" comment "CairnOS EasyTier Tunnel TCP" >> "$LOG_FILE" 2>&1 || true
    ufw allow "${port}/udp" comment "CairnOS EasyTier Tunnel UDP" >> "$LOG_FILE" 2>&1 || true
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && [[ "$(firewall-cmd --state 2>/dev/null || true)" == "running" ]]; then
    firewall-cmd --permanent --add-port="${port}/tcp" >> "$LOG_FILE" 2>&1 || true
    firewall-cmd --permanent --add-port="${port}/udp" >> "$LOG_FILE" 2>&1 || true
    firewall-cmd --reload >> "$LOG_FILE" 2>&1 || true
  fi
}

detect_tunnel_public_ip() {
  local ip=""
  local u=""
  for u in "https://api.ipify.org" "https://myip.ipip.net/s" "https://ifconfig.me/ip"; do
    ip="$(curl -4fsS --connect-timeout 2 --max-time 3 "$u" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf '%s' "$ip"
      return 0
    fi
  done
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}' || true)"
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf '%s' "$ip"
  else
    printf '%s' ""
  fi
}

is_cairn_managed_legacy_nginx() {
  local cred_dir="${CAIRN_EGRESS_CRED_DIR:-/etc/cairn-egress}"
  local nginx_conf="${CAIRN_NGINX_CONF:-/etc/nginx/nginx.conf}"
  [[ -f "${cred_dir}/.initialized" ]] && [[ -f "$nginx_conf" ]] && grep -qs 'Managed by CairnOS setup-cairn-egress.sh' "$nginx_conf"
}

is_cairn_managed_legacy_squid() {
  local cred_dir="${CAIRN_EGRESS_CRED_DIR:-/etc/cairn-egress}"
  local squid_conf="${CAIRN_SQUID_CONF:-/etc/squid/squid.conf}"
  [[ -f "${cred_dir}/.initialized" ]] && [[ -f "$squid_conf" ]] && grep -qs 'Managed by CairnOS setup-cairn-egress.sh' "$squid_conf"
}

retire_cairn_legacy_443() {
  local retired_any="0"
  local still_active="0"

  if is_cairn_managed_legacy_nginx; then
    printf '[setup.sh] Retiring CairnOS-managed legacy 443 nginx service...\n' >> "$LOG_FILE"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl disable --now nginx >> "$LOG_FILE" 2>&1 || true
      if [[ "$(check_systemd_state "nginx")" == "active" ]]; then
        still_active="1"
      else
        retired_any="1"
      fi
    fi
  else
    if [[ "$(check_systemd_state "nginx")" == "active" ]]; then
      printf '[setup.sh] WARN: nginx is active but NOT managed by CairnOS setup-cairn-egress.sh; leaving untouched.\n' >> "$LOG_FILE"
    fi
  fi

  if is_cairn_managed_legacy_squid; then
    printf '[setup.sh] Retiring CairnOS-managed legacy squid service...\n' >> "$LOG_FILE"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl disable --now squid >> "$LOG_FILE" 2>&1 || true
      if [[ "$(check_systemd_state "squid")" == "active" ]]; then
        still_active="1"
      else
        retired_any="1"
      fi
    fi
  else
    if [[ "$(check_systemd_state "squid")" == "active" ]]; then
      printf '[setup.sh] WARN: squid is active but NOT managed by CairnOS setup-cairn-egress.sh; leaving untouched.\n' >> "$LOG_FILE"
    fi
  fi

  if [[ "$retired_any" == "1" && "$still_active" == "0" ]]; then
    printf '%s' "true"
  else
    printf '%s' "false"
  fi
}

render_tunnel_service_unit() {
  local et_bin="$1"
  local env_file="$2"
  local exec_cmd="\"${et_bin}\" --dhcp --enable-exit-node --enable-kcp-proxy --compression none --hostname \"${HOSTNAME_VAL}\" --listeners \"tcp://0.0.0.0:${TUNNEL_PORT}\" \"udp://0.0.0.0:${TUNNEL_PORT}\" --rpc-portal 127.0.0.1:${TUNNEL_RPC_PORT} --rpc-portal-whitelist 127.0.0.1/32,::1/128"
  if [[ ${#TUNNEL_PEERS[@]} -gt 0 ]]; then
    local peer=""
    for peer in "${TUNNEL_PEERS[@]}"; do
      exec_cmd="${exec_cmd} --peers \"${peer}\""
    done
  fi
  cat <<EOF
[Unit]
Description=CairnOS EasyTier Private Encrypted Exit Tunnel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${env_file}
ExecStart=${exec_cmd}
Restart=always
RestartSec=3
LimitNOFILE=65536
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
}

run_tunnel_mode() {
  local config_dir="${CAIRN_TUNNEL_CONFIG_DIR:-/etc/cairn-tunnel}"
  local env_file="${config_dir}/easytier.env"
  local service_file="${CAIRN_TUNNEL_SERVICE_FILE:-/etc/systemd/system/cairn-tunnel.service}"

  local et_bin=""
  local et_rc=0
  et_bin="$(install_or_reuse_easytier_for_tunnel)" || et_rc=$?
  if [[ "$et_rc" -eq 2 ]]; then
    local bad_t_json='{"ok":false,"service":"not_installed","retired_legacy_443":false}'
    emit_combined_json "" "" "" "" "ERR_UNSUPPORTED_OS" "当前 CPU 架构不受支持（仅支持 x86_64 / aarch64）。" "unsupported-arch" "$bad_t_json" || true
    fail_with_log_tail "Unsupported CPU architecture for EasyTier tunnel."
  elif [[ "$et_rc" -ne 0 || -z "$et_bin" ]]; then
    local bad_t_json='{"ok":false,"service":"not_installed","retired_legacy_443":false}'
    emit_combined_json "" "" "" "" "ERR_RELAY_FAILED" "EasyTier 二进制下载或校验失败，请检查网络连通性与 /tmp/cairn-setup-all.log。" "easytier-download" "$bad_t_json" || true
    fail_with_log_tail "Failed to install or verify easytier-core."
  fi

  apply_tunnel_bbr_sysctl
  configure_tunnel_firewall "$TUNNEL_PORT"

  mkdir -p "$config_dir"
  chmod 0700 "$config_dir"
  local esc_net="" esc_sec=""
  esc_net="$(escape_systemd_env_val "$NETWORK_NAME")"
  esc_sec="$(escape_systemd_env_val "$NETWORK_SECRET")"
  (
    umask 077
    printf 'ET_NETWORK_NAME="%s"\nET_NETWORK_SECRET="%s"\n' "$esc_net" "$esc_sec" > "$env_file"
  )
  chmod 0600 "$env_file"
  unset esc_net esc_sec NETWORK_SECRET

  render_tunnel_service_unit "$et_bin" "$env_file" > "$service_file"
  chmod 0644 "$service_file"

  if ! command -v systemctl >/dev/null 2>&1; then
    local no_sd_json="{\"ok\":false,\"service\":\"no_systemd\",\"port\":${TUNNEL_PORT},\"rpc_port\":${TUNNEL_RPC_PORT},\"retired_legacy_443\":false}"
    emit_combined_json "" "" "" "" "ERR_UNSUPPORTED_OS" "系统缺少 systemd，无法自动托管 cairn-tunnel.service。" "no-systemd" "$no_sd_json" || true
    fail_with_log_tail "systemctl is required to start cairn-tunnel.service."
  fi

  systemctl daemon-reload >> "$LOG_FILE" 2>&1 || true
  systemctl enable cairn-tunnel.service >> "$LOG_FILE" 2>&1 || true
  systemctl restart cairn-tunnel.service >> "$LOG_FILE" 2>&1 || true

  local t_svc=""
  t_svc="$(wait_for_systemd_active "cairn-tunnel.service" 15)"

  local t_tcp="false" t_udp="false" t_rpc="false"
  local poll=0
  while [[ "$poll" -lt 15 ]]; do
    local ss_now=""
    if command -v ss >/dev/null 2>&1; then
      ss_now="$(ss -H -lntu 2>/dev/null || ss -lntu 2>/dev/null || true)"
    fi
    t_tcp="$(ss_has_port "$ss_now" "tcp" "$TUNNEL_PORT" "0")"
    t_udp="$(ss_has_port "$ss_now" "udp" "$TUNNEL_PORT" "0")"
    t_rpc="$(ss_has_port "$ss_now" "tcp" "$TUNNEL_RPC_PORT" "1")"
    if [[ "$t_rpc" != "true" ]]; then
      if command -v timeout >/dev/null 2>&1; then
        if timeout 1 bash -c ":</dev/tcp/127.0.0.1/${TUNNEL_RPC_PORT}" >/dev/null 2>&1; then
          t_rpc="true"
        fi
      elif ( exec 3<>"/dev/tcp/127.0.0.1/${TUNNEL_RPC_PORT}" ) >/dev/null 2>&1; then
        t_rpc="true"
      fi
    fi
    if [[ "$t_tcp" == "true" && "$t_udp" == "true" && "$t_rpc" == "true" ]]; then
      break
    fi
    sleep 1
    poll=$(( poll + 1 ))
  done

  local t_mesh_ip=""
  if [[ "$t_svc" == "active" ]]; then
    t_mesh_ip="$(wait_for_mesh_ip_brief 5)"
  fi

  local bbr_active="false"
  local cc_now=""
  if [[ -r /proc/sys/net/ipv4/tcp_congestion_control ]]; then
    cc_now="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null | tr -d '\r\n' || true)"
  fi
  [[ "$cc_now" == "bbr" ]] && bbr_active="true"

  local t_pub_ip=""
  t_pub_ip="$(detect_tunnel_public_ip)"

  local t_ok="false"
  if [[ "$t_svc" == "active" && "$t_tcp" == "true" && "$t_udp" == "true" && "$t_rpc" == "true" ]]; then
    t_ok="true"
  fi

  local retired_443="false"
  if [[ "$RETIRE_LEGACY_443" == "1" ]]; then
    if [[ "$t_ok" == "true" ]]; then
      retired_443="$(retire_cairn_legacy_443)"
    else
      printf '[setup.sh] Skipping --retire-legacy-443 because tunnel self-check did not pass.\n' >> "$LOG_FILE"
    fi
  fi

  local t_peer_uris=""
  if [[ -n "$t_pub_ip" ]]; then
    t_peer_uris="udp://${t_pub_ip}:${TUNNEL_PORT},tcp://${t_pub_ip}:${TUNNEL_PORT}"
  fi

  local tunnel_json=""
  tunnel_json="{\"ok\":${t_ok},\"service\":\"$(json_escape "$t_svc")\",\"port\":${TUNNEL_PORT},\"rpc_port\":${TUNNEL_RPC_PORT},\"tcp_listen\":${t_tcp},\"udp_listen\":${t_udp},\"rpc_listen\":${t_rpc},\"mesh_ip\":\"$(json_escape "$t_mesh_ip")\",\"peer_uris\":\"$(json_escape "$t_peer_uris")\",\"bbr\":${bbr_active},\"compression\":\"none\",\"exit_node\":true,\"retired_legacy_443\":${retired_443},\"public_ip\":\"$(json_escape "$t_pub_ip")\"}"

  local t_err_code="" t_err_hint="" t_err_detail=""
  if [[ "$t_ok" != "true" ]]; then
    local diag_ss="" diag_journal="" t_reason=""
    if command -v ss >/dev/null 2>&1; then
      diag_ss="$(ss -H -lntup 2>/dev/null | grep -E ":(${TUNNEL_PORT}|${TUNNEL_RPC_PORT})([^0-9]|$)" || true)"
    fi
    if command -v journalctl >/dev/null 2>&1; then
      diag_journal="$(journalctl -u cairn-tunnel.service -n 20 --no-pager 2>/dev/null || true)"
    fi
    {
      printf '[setup.sh] Tunnel self-check failed (service=%s, tcp=%s, udp=%s, rpc=%s)\n' "$t_svc" "$t_tcp" "$t_udp" "$t_rpc"
      printf '[setup.sh] --- ss -H -lntup (%s|%s) ---\n' "$TUNNEL_PORT" "$TUNNEL_RPC_PORT"
      printf '%s\n' "${diag_ss:-<none>}"
      printf '[setup.sh] --- journalctl -u cairn-tunnel.service -n 20 ---\n'
      printf '%s\n' "${diag_journal:-<none>}"
    } >> "$LOG_FILE" 2>&1 || true

    local svc_now="$t_svc"
    if command -v systemctl >/dev/null 2>&1; then
      svc_now="$(systemctl is-active cairn-tunnel.service 2>/dev/null | tr -d '\r\n' | awk '{print $1}' || true)"
      [[ -z "$svc_now" ]] && svc_now="$t_svc"
    fi
    if printf '%s\n' "$diag_journal" | grep -qiE 'address already in use|port.*already|bind.*failed' || \
       printf '%s\n' "$diag_ss" | awk '/users:\(\(/ && $0 !~ /easytier/ {found=1} END{exit !found}'; then
      t_reason="疑似端口冲突"
    elif [[ "$svc_now" != "active" ]]; then
      t_reason="进程已退出(${svc_now})"
    elif [[ "$t_rpc" != "true" && "$t_tcp" == "true" && "$t_udp" == "true" ]]; then
      t_reason="RPC 端口 ${TUNNEL_RPC_PORT} 未就绪"
    else
      t_reason="端口监听超时"
    fi

    t_err_code="ERR_RELAY_FAILED"
    t_err_detail="tunnel-selfcheck"
    t_err_hint="EasyTier 隧道出口服务未完全就绪（原因：${t_reason}；service=${t_svc}, tcp=${t_tcp}, udp=${t_udp}, rpc=${t_rpc}），旧 443 服务未被触碰，请检查 /tmp/cairn-setup-all.log。"
  fi

  if ! emit_combined_json "" "" "" "" "$t_err_code" "$t_err_hint" "$t_err_detail" "$tunnel_json"; then
    fail_with_log_tail "Tunnel post-install health check reported not-ok."
  fi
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

  TMP_DIR="$(mktemp -d /tmp/cairn-setup-ctrl.XXXXXX)"
  chmod 0700 "$TMP_DIR"
  (
    umask 077
    : > "$LOG_FILE"
  )
  chmod 0600 "$LOG_FILE"

  local relay_report=""
  local egress_report=""
  local compute_json=""
  local slot_reg_json=""
  local err_code=""
  local err_hint=""
  local err_detail=""

  if [[ "$MODE" == "tunnel" ]]; then
    run_tunnel_mode
    return 0
  fi

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    local relay_script="${TMP_DIR}/${RELAY_SCRIPT_NAME}"
    local relay_log="${TMP_DIR}/relay.log"
    if ! download_verified_script "$RELAY_SCRIPT_NAME" "$RELAY_SCRIPT_SHA256" "$relay_script"; then
      err_code="ERR_RELAY_FAILED"
      err_detail="download-relay"
      err_hint="私有中继安装脚本下载或 SHA-256 校验失败，请检查服务器外网连通性与 /tmp/cairn-setup-all.log。"
      emit_combined_json "$relay_report" "$egress_report" "" "" "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Failed to download or verify ${RELAY_SCRIPT_NAME} from all 4 mirrors."
    fi
    local rc=0
    bash "$relay_script" \
      --whitelist "$WHITELIST" \
      --hostname "$HOSTNAME_VAL" \
      --port "$RELAY_PORT" > "$relay_log" 2>&1 || rc=$?
    cat "$relay_log" >> "$LOG_FILE"
    relay_report="$(grep '^JSON_REPORT=' "$relay_log" | tail -n 1 || true)"
    if [[ "$rc" -ne 0 ]]; then
      err_code="$(extract_cairn_err_field "$relay_log" "CAIRN_ERR_CODE")"
      err_detail="$(extract_cairn_err_field "$relay_log" "CAIRN_ERR_DETAIL")"
      err_hint="$(extract_cairn_err_field "$relay_log" "CAIRN_ERR_HINT")"
      err_code="$(normalize_error_code "$err_code" "ERR_RELAY_FAILED")"
      [[ -z "$err_code" ]] && err_code="ERR_RELAY_FAILED"
      [[ -z "$err_detail" ]] && err_detail="relay-exit-${rc}"
      [[ -z "$err_hint" ]] && err_hint="私有中继部署失败（exit=${rc}），请检查 11010 TCP/UDP 端口及 /tmp/cairn-setup-all.log。"
      emit_combined_json "$relay_report" "$egress_report" "" "" "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Relay installer failed (exit=${rc})."
    fi
  fi

  if [[ "$MODE" == "egress" || "$MODE" == "all" || "$MODE" == "residential-node" ]]; then
    local egress_script="${TMP_DIR}/${EGRESS_SCRIPT_NAME}"
    local egress_log="${TMP_DIR}/egress.log"
    if ! download_verified_script "$EGRESS_SCRIPT_NAME" "$EGRESS_SCRIPT_SHA256" "$egress_script"; then
      err_code="ERR_EGRESS_HEALTH"
      err_detail="download-egress"
      err_hint="固定出口网关安装脚本下载或 SHA-256 校验失败，请检查服务器外网连通性与 /tmp/cairn-setup-all.log。"
      if [[ "$MODE" == "residential-node" ]]; then
        emit_combined_json "$relay_report" "$egress_report" '{"ok":false,"service":"skipped"}' '{"ok":false,"error":"skipped","http_code":0}' "$err_code" "$err_hint" "$err_detail" || true
      else
        emit_combined_json "$relay_report" "$egress_report" "" "" "$err_code" "$err_hint" "$err_detail" || true
      fi
      fail_with_log_tail "Failed to download or verify ${EGRESS_SCRIPT_NAME} from all 4 mirrors."
    fi
    local rc=0
    bash "$egress_script" \
      --port "$EGRESS_PORT" \
      --label "$EGRESS_LABEL" > "$egress_log" 2>&1 || rc=$?
    cat "$egress_log" >> "$LOG_FILE"
    egress_report="$(grep '^JSON_REPORT=' "$egress_log" | tail -n 1 || true)"
    if [[ "$rc" -ne 0 ]]; then
      err_code="$(extract_cairn_err_field "$egress_log" "CAIRN_ERR_CODE")"
      err_detail="$(extract_cairn_err_field "$egress_log" "CAIRN_ERR_DETAIL")"
      err_hint="$(extract_cairn_err_field "$egress_log" "CAIRN_ERR_HINT")"
      err_code="$(normalize_error_code "$err_code" "ERR_EGRESS_HEALTH")"
      [[ -z "$err_code" ]] && err_code="ERR_EGRESS_HEALTH"
      [[ -z "$err_detail" ]] && err_detail="egress-exit-${rc}"
      [[ -z "$err_hint" ]] && err_hint="固定出口网关（${EGRESS_PORT}）部署或自检失败，请检查端口占用、防火墙放行规则及 /tmp/cairn-setup-all.log。"
      if [[ "$MODE" == "residential-node" ]]; then
        emit_combined_json "$relay_report" "$egress_report" '{"ok":false,"service":"skipped"}' '{"ok":false,"error":"skipped","http_code":0}' "$err_code" "$err_hint" "$err_detail" || true
      else
        emit_combined_json "$relay_report" "$egress_report" "" "" "$err_code" "$err_hint" "$err_detail" || true
      fi
      fail_with_log_tail "Egress installer failed (exit=${rc})."
    fi
  fi

  if [[ "$MODE" == "residential-node" ]]; then
    local compute_script="${TMP_DIR}/${COMPUTE_SCRIPT_NAME}"
    local compute_log="${TMP_DIR}/compute.log"
    if ! download_verified_compute_script "$compute_script"; then
      err_code="ERR_MESH_NO_IP"
      err_detail="download-compute"
      err_hint="算力节点安装脚本下载或 SHA-256 校验失败，请检查服务器外网连通性与 /tmp/cairn-setup-all.log。"
      emit_combined_json "$relay_report" "$egress_report" '{"ok":false,"service":"not_installed"}' '{"ok":false,"error":"skipped","http_code":0}' "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Failed to download or verify ${COMPUTE_SCRIPT_NAME} from all 4 mirrors."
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

    local agent_svc="unknown"
    local et_svc="skipped"
    if [[ "$c_rc" -eq 0 ]]; then
      agent_svc="$(wait_for_systemd_active "cairn-compute-agent.service" 15)"
      if [[ -n "$MESH_NAME" ]]; then
        et_svc="$(wait_for_systemd_active "cairn-easytier.service" 15)"
      fi
    else
      agent_svc="$(wait_for_systemd_active "cairn-compute-agent.service" 1)"
      if [[ -n "$MESH_NAME" ]]; then
        et_svc="$(wait_for_systemd_active "cairn-easytier.service" 1)"
      fi
    fi

    local cfg_path="/etc/cairn-compute-agent/config.json"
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
      err_hint="等待 EasyTier 虚拟网卡 (tun0) 分配内网 IP 超时：请检查路由器「异地组网」中继白名单是否放行对应网络名、中继节点是否在线，或是否需要开启公共中转池。"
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

    if [[ "$c_ok" != "true" ]]; then
      slot_reg_json='{"ok":false,"error":"skipped_due_to_compute_error","http_code":0}'
      emit_combined_json "$relay_report" "$egress_report" "$compute_json" "$slot_reg_json" "$err_code" "$err_hint" "$err_detail" || true
      fail_with_log_tail "Compute agent installer or mesh setup failed (exit=${c_rc}, error_code=${err_code})."
    fi

    local slot_reg_file="${TMP_DIR}/slot-register.json"
    register_egress_slot "$slot_reg_file" || true
    slot_reg_json="$(cat "$slot_reg_file" 2>/dev/null || printf '{"ok":false,"error":"read_failed","http_code":0}')"
    rm -f "$slot_reg_file"
    if [[ "$(extract_json_raw "$slot_reg_json" "ok")" != "true" && -z "$err_code" ]]; then
      err_code="ERR_EGRESS_HEALTH"
      err_detail="slot-register"
      err_hint="固定出口槽位自动入库路由器失败：请检查路由器是否运行最新版本且允许私网注册接口，或查看 /tmp/cairn-setup-all.log 中的 HTTP 状态码。"
    fi
  fi

  if ! emit_combined_json "$relay_report" "$egress_report" "$compute_json" "$slot_reg_json" "$err_code" "$err_hint" "$err_detail"; then
    fail_with_log_tail "One or more post-install health checks reported not-ok."
  fi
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
      if (port == "443" && line !~ /nginx/) {
        print "true"; exit
      }
      if (port == "3128" && line !~ /squid/) {
        print "true"; exit
      }
      if (port == "18620" && line !~ /cairn-compute/) {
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
  for cand in "${CAIRN_EASYTIER_CLI_BIN:-}" "/opt/easytier/easytier-cli" "/usr/local/bin/easytier-cli"; do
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

run_readonly_check() {
  local ss_out=""
  if command -v ss >/dev/null 2>&1; then
    ss_out="$(ss -H -lntup 2>/dev/null || ss -H -lntu 2>/dev/null || ss -lntu 2>/dev/null || true)"
  fi

  local relay_svc relay_wd p11010_tcp p11010_udp p15898 relay_ok
  relay_svc="$(check_systemd_state "easytier-relay")"
  relay_wd="$(check_systemd_state "cairn-relay-watchdog.timer")"
  p11010_tcp="$(ss_has_port "$ss_out" "tcp" "11010" "0")"
  p11010_udp="$(ss_has_port "$ss_out" "udp" "11010" "0")"
  p15898="$(ss_has_port "$ss_out" "tcp" "15898" "0")"
  relay_ok="false"
  if [[ "$relay_svc" == "active" && "$p11010_tcp" == "true" && "$p11010_udp" == "true" ]]; then
    relay_ok="true"
  fi

  local ngx_svc sqd_svc p443 p3128 egress_ok
  ngx_svc="$(check_systemd_state "nginx")"
  sqd_svc="$(check_systemd_state "squid")"
  p443="$(ss_has_port "$ss_out" "tcp" "443" "0")"
  p3128="$(ss_has_port "$ss_out" "tcp" "3128" "1")"
  egress_ok="false"
  if [[ "$ngx_svc" == "active" && "$sqd_svc" == "active" && "$p443" == "true" && "$p3128" == "true" ]]; then
    egress_ok="true"
  fi

  local comp_et_svc comp_agent_svc p15888 p18620 comp_ok
  comp_et_svc="$(check_systemd_state "cairn-easytier")"
  comp_agent_svc="$(check_systemd_state "cairn-compute-agent")"
  p15888="$(ss_has_port "$ss_out" "tcp" "15888" "0")"
  p18620="$(ss_has_port "$ss_out" "tcp" "18620" "0")"
  comp_ok="false"
  if [[ "$comp_agent_svc" == "active" ]]; then
    comp_ok="true"
  fi

  local tunnel_svc tunnel_ok
  tunnel_svc="$(check_systemd_state "cairn-tunnel")"
  tunnel_ok="false"
  if [[ "$tunnel_svc" == "active" && "$p11010_tcp" == "true" && "$p11010_udp" == "true" && "$p15888" == "true" ]]; then
    tunnel_ok="true"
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

  printf 'JSON_REPORT={"mode":"check","readonly":true,"diag_code":"%s","env_fingerprint":%s,"error_code":"","error_detail":"","duration_sec":%s,"relay":{"ok":%s,"service":"%s","watchdog_timer":"%s","port_11010_tcp":%s,"port_11010_udp":%s,"port_15898_listen":%s},"egress":{"ok":%s,"nginx":"%s","squid":"%s","port_443_listen":%s,"port_3128_loopback":%s},"tunnel":{"ok":%s,"service":"%s","port_11010_tcp":%s,"port_11010_udp":%s,"port_15888_listen":%s},"compute":{"ok":%s,"easytier_service":"%s","agent_service":"%s","port_15888_listen":%s,"port_18620_listen":%s},"bbr":%s,"swap":%s,"fail2ban":%s,"unzip":%s,"port_conflicts":%s,"easytier_peers":%s}\n' \
    "$(json_escape "$diag_code")" "$env_fp_json" "$dur_sec" \
    "$relay_ok" "$(json_escape "$relay_svc")" "$(json_escape "$relay_wd")" "$p11010_tcp" "$p11010_udp" "$p15898" \
    "$egress_ok" "$(json_escape "$ngx_svc")" "$(json_escape "$sqd_svc")" "$p443" "$p3128" \
    "$tunnel_ok" "$(json_escape "$tunnel_svc")" "$p11010_tcp" "$p11010_udp" "$p15888" \
    "$comp_ok" "$(json_escape "$comp_et_svc")" "$(json_escape "$comp_agent_svc")" "$p15888" "$p18620" \
    "$bbr_ok" "$swap_ok" "$f2b_ok" "$unzip_ok" "$port_conflicts" "$et_peers"
}

if [[ "${CAIRN_SETUP_LIB_ONLY:-0}" != "1" ]]; then
  main "$@"
fi
