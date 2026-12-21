#!/usr/bin/env bash
# ==============================================================================
# CairnOS Server Unified Controller (setup.sh)
# Orchestrates Scenario A (Private Relay), Scenario B (Docker-Free Egress),
# Scenario C (Relay + Egress), or Residential Node (Egress + Compute Agent +
# Private-Mesh Auto Slot Registration) with SHA-256 verification and redacted JSON.
# Target OS : Debian 12+ / Ubuntu 22.04+/24.04 (x86_64 / aarch64), Bash 3.2+
# Security  : Zero plaintext passwords/tokens/URIs on stdout; single-line JSON_REPORT.
# ==============================================================================
set -euo pipefail

# Verified upstream SHA-256 checksums for sub-installers
RELAY_SCRIPT_NAME="setup-cairn-relay.sh"
RELAY_SCRIPT_SHA256="55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338"

EGRESS_SCRIPT_NAME="setup-cairn-egress.sh"
EGRESS_SCRIPT_SHA256="deb33a4b9e43f0829dc3660d7766467c14edf67fe8290e5e8f03085c70dbbbe4"

COMPUTE_SCRIPT_NAME="install-compute-agent.sh"
COMPUTE_SCRIPT_SHA256="7d3a0bfce5c5ec7e03c9ff91f6f0d50a5e874af0012145d43c12e00ac33c400b"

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
DRY_RUN="0"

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
Usage: sudo bash setup.sh --mode <relay|egress|all|residential-node> [OPTIONS]

Unified CairnOS server deployment controller (SHA-256 verified, redacted output).

Required:
  --mode <mode>                 relay            = Private EasyTier Relay (Scenario A)
                                egress           = Docker-free HTTPS/TLS Egress Gateway (Scenario B)
                                all              = Deploy both A + B on the same host (Scenario C)
                                residential-node = Egress Gateway + Compute Agent + Auto Slot Registration

Conditional:
  --whitelist <NET_NAME>        Required for relay/all. Comma-separated network name(s).
                                Wildcards (* or ?) are strictly forbidden to prevent open relays.
  --router <URL>                Required for residential-node. Router URL (e.g. http://10.144.144.1).
  --pair-code <CODE>            Required for residential-node (or use --token).

Optional:
  --hostname <NAME>             Relay hostname (default: cairn-relay-<short-host>)
  --relay-port <PORT>           Relay TCP+UDP port (default: 11010)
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

redact_val() {
  if [[ -n "${1:-}" ]]; then
    printf '%s' "****"
  else
    printf '%s' "(not set)"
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
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1 (use --help for usage)"
        ;;
    esac
  done

  case "$MODE" in
    relay|egress|all|residential-node) ;;
    "")
      die "Missing required argument: --mode <relay|egress|all|residential-node>"
      ;;
    *)
      die "Invalid --mode: '${MODE}' (expected relay, egress, all, or residential-node)"
      ;;
  esac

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
    HOSTNAME_VAL="cairn-relay-${short_host}"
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
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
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

  if command -v python3 >/dev/null 2>&1; then
    RELAY_LINE="$relay_line" EGRESS_LINE="$egress_line" \
    COMPUTE_JSON="$compute_json" SLOT_REG_JSON="$slot_reg_json" \
    SETUP_MODE="$MODE" SETUP_LOG="$LOG_FILE" \
    python3 - <<'PYEOF'
import json
import os
import sys

mode = os.environ["SETUP_MODE"]
log_file = os.environ["SETUP_LOG"]
relay_raw = os.environ.get("RELAY_LINE", "").strip()
egress_raw = os.environ.get("EGRESS_LINE", "").strip()
compute_raw = os.environ.get("COMPUTE_JSON", "").strip()
slot_reg_raw = os.environ.get("SLOT_REG_JSON", "").strip()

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
if mode == "residential-node":
    compute_obj = c_src if isinstance(c_src, dict) else {"ok": False, "service": "unknown"}
    slot_reg_obj = s_src if isinstance(s_src, dict) else {"ok": False, "error": "not_run"}

public_ip = ""
if r_src and r_src.get("public_ip"):
    public_ip = r_src["public_ip"]
elif e_src and e_src.get("public_ip"):
    public_ip = e_src["public_ip"]

overall_ok = True
if relay_obj is not None and not relay_obj.get("ok"):
    overall_ok = False
if egress_obj is not None and not egress_obj.get("ok"):
    overall_ok = False
if compute_obj is not None and not compute_obj.get("ok"):
    overall_ok = False
if slot_reg_obj is not None and not slot_reg_obj.get("ok"):
    overall_ok = False

report = {
    "mode": mode,
    "ok": overall_ok,
    "public_ip": public_ip,
    "relay": relay_obj,
    "egress": egress_obj,
    "log_file": log_file,
}
if mode == "residential-node":
    report["compute"] = compute_obj
    report["slot_register"] = slot_reg_obj

print("JSON_REPORT=" + json.dumps(report, separators=(",", ":")))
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

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    local r_ip r_port r_uris r_svc r_tcp r_udp r_ok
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
    local e_ip e_port e_pin e_ngx e_sqd e_listen e_n407 e_auth e_cred e_ok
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

  if [[ "$MODE" == "residential-node" ]]; then
    local c_frag="${compute_json:-{\"ok\":false}}"
    local s_frag="${slot_reg_json:-{\"ok\":false}}"
    local c_ok s_ok
    c_ok="$(extract_json_raw "$c_frag" "ok")"
    s_ok="$(extract_json_raw "$s_frag" "ok")"
    [[ "$c_ok" != "true" || "$s_ok" != "true" ]] && overall_ok="false"
    printf 'JSON_REPORT={"mode":"%s","ok":%s,"public_ip":"%s","relay":%s,"egress":%s,"compute":%s,"slot_register":%s,"log_file":"%s"}\n' \
      "$(json_escape "$MODE")" \
      "$overall_ok" \
      "$(json_escape "$pub_ip")" \
      "$relay_fragment" \
      "$egress_fragment" \
      "$c_frag" \
      "$s_frag" \
      "$(json_escape "$LOG_FILE")"
  else
    printf 'JSON_REPORT={"mode":"%s","ok":%s,"public_ip":"%s","relay":%s,"egress":%s,"log_file":"%s"}\n' \
      "$(json_escape "$MODE")" \
      "$overall_ok" \
      "$(json_escape "$pub_ip")" \
      "$relay_fragment" \
      "$egress_fragment" \
      "$(json_escape "$LOG_FILE")"
  fi

  [[ "$overall_ok" == "true" ]]
}

print_dry_run() {
  cat <<EOF
[setup.sh] DRY-RUN PLAN (no changes made)
  Mode            : ${MODE}
  Whitelist       : ${WHITELIST:-"(not used)"}
  Relay Hostname  : ${HOSTNAME_VAL}
  Relay Port      : TCP+UDP ${RELAY_PORT}
  Egress Port     : TCP ${EGRESS_PORT}
  Egress Label    : ${EGRESS_LABEL}
  Router URL      : ${ROUTER_URL:-"(not used)"}
  Pair Code       : $(redact_val "$PAIR_CODE")
  Host Token      : $(redact_val "$HOST_TOKEN")
  Node Name       : ${NODE_NAME:-"(auto)"}
  Mesh Name       : ${MESH_NAME:-"(not used)"}
  Mesh Secret     : $(redact_val "$MESH_SECRET")
  Mesh Peers      : ${#MESH_PEERS[@]} peer(s)
  Relay SHA-256   : ${RELAY_SCRIPT_SHA256}
  Egress SHA-256  : ${EGRESS_SCRIPT_SHA256}
  Compute SHA-256 : ${COMPUTE_SCRIPT_SHA256}
  Mirrors (4-tier): COS -> GitHub Raw -> gh-proxy.org -> cdn.gh-proxy.com
  Log File        : ${LOG_FILE}
  Stdout Policy   : Single-line redacted JSON_REPORT only (zero plaintext secrets)
EOF
}

main() {
  parse_args "$@"

  if [[ "$DRY_RUN" == "1" ]]; then
    print_dry_run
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

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    local relay_script="${TMP_DIR}/${RELAY_SCRIPT_NAME}"
    local relay_log="${TMP_DIR}/relay.log"
    if ! download_verified_script "$RELAY_SCRIPT_NAME" "$RELAY_SCRIPT_SHA256" "$relay_script"; then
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
      fail_with_log_tail "Relay installer failed (exit=${rc})."
    fi
  fi

  if [[ "$MODE" == "egress" || "$MODE" == "all" || "$MODE" == "residential-node" ]]; then
    local egress_script="${TMP_DIR}/${EGRESS_SCRIPT_NAME}"
    local egress_log="${TMP_DIR}/egress.log"
    if ! download_verified_script "$EGRESS_SCRIPT_NAME" "$EGRESS_SCRIPT_SHA256" "$egress_script"; then
      fail_with_log_tail "Failed to download or verify ${EGRESS_SCRIPT_NAME} from all 4 mirrors."
    fi
    local rc=0
    bash "$egress_script" \
      --port "$EGRESS_PORT" \
      --label "$EGRESS_LABEL" > "$egress_log" 2>&1 || rc=$?
    cat "$egress_log" >> "$LOG_FILE"
    egress_report="$(grep '^JSON_REPORT=' "$egress_log" | tail -n 1 || true)"
    if [[ "$rc" -ne 0 ]]; then
      fail_with_log_tail "Egress installer failed (exit=${rc})."
    fi
  fi

  if [[ "$MODE" == "residential-node" ]]; then
    local compute_script="${TMP_DIR}/${COMPUTE_SCRIPT_NAME}"
    local compute_log="${TMP_DIR}/compute.log"
    if ! download_verified_compute_script "$compute_script"; then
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
    if [[ "$c_rc" -ne 0 ]]; then
      fail_with_log_tail "Compute agent installer failed (exit=${c_rc})."
    fi

    local agent_svc="unknown"
    local et_svc="skipped"
    agent_svc="$(wait_for_systemd_active "cairn-compute-agent.service" 15)"
    if [[ -n "$MESH_NAME" ]]; then
      et_svc="$(wait_for_systemd_active "cairn-easytier.service" 15)"
    fi

    local cfg_path="/etc/cairn-compute-agent/config.json"
    local cfg_node_id=""
    local cfg_node_name=""
    local cfg_router_url=""
    cfg_node_id="$(read_agent_config_field "$cfg_path" "node_id" 2>/dev/null || true)"
    cfg_node_name="$(read_agent_config_field "$cfg_path" "node_name" 2>/dev/null || true)"
    cfg_router_url="$(read_agent_config_field "$cfg_path" "router_url" 2>/dev/null || true)"
    [[ -z "$cfg_router_url" ]] && cfg_router_url="$ROUTER_URL"

    local c_ok="false"
    if [[ "$agent_svc" == "active" && ( "$et_svc" == "active" || "$et_svc" == "skipped" ) ]]; then
      c_ok="true"
    fi
    compute_json="{\"ok\":${c_ok},\"service\":\"$(json_escape "$agent_svc")\",\"easytier\":\"$(json_escape "$et_svc")\",\"node_id\":\"$(json_escape "$cfg_node_id")\",\"node_name\":\"$(json_escape "$cfg_node_name")\",\"router_url\":\"$(json_escape "$cfg_router_url")\"}"

    local slot_reg_file="${TMP_DIR}/slot-register.json"
    register_egress_slot "$slot_reg_file" || true
    slot_reg_json="$(cat "$slot_reg_file" 2>/dev/null || printf '{"ok":false,"error":"read_failed"}')"
    rm -f "$slot_reg_file"
  fi

  if ! emit_combined_json "$relay_report" "$egress_report" "$compute_json" "$slot_reg_json"; then
    fail_with_log_tail "One or more post-install health checks reported not-ok."
  fi
}

main "$@"
