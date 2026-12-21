#!/usr/bin/env bash
# ==============================================================================
# CairnOS Server Unified Controller (setup.sh)
# Orchestrates Scenario A (Private Relay), Scenario B (Docker-Free Egress),
# or Scenario C (Both co-hosted) with SHA-256 verification and redacted JSON.
# Target OS : Debian 12+ / Ubuntu 22.04+/24.04 (x86_64 / aarch64), Bash 3.2+
# Security  : Zero plaintext passwords/URIs on stdout; single-line JSON_REPORT.
# ==============================================================================
set -euo pipefail

# Verified upstream SHA-256 checksums for sub-installers
RELAY_SCRIPT_NAME="setup-cairn-relay.sh"
RELAY_SCRIPT_SHA256="55ad3d03ea8c964020f953a50d158b264d21d52cf2c546d99f0f78412d18f338"

EGRESS_SCRIPT_NAME="setup-cairn-egress.sh"
EGRESS_SCRIPT_SHA256="deb33a4b9e43f0829dc3660d7766467c14edf67fe8290e5e8f03085c70dbbbe4"

COS_BASE_URL="https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/cairn-relay-ops"
GH_RAW_BASE_URL="https://raw.githubusercontent.com/getcairnos/apps/main/scripts"

# Defaults
MODE=""
WHITELIST=""
HOSTNAME_VAL=""
RELAY_PORT="11010"
EGRESS_PORT="443"
EGRESS_LABEL="Cairn-Egress"
DRY_RUN="0"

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
Usage: sudo bash setup.sh --mode <relay|egress|all> [OPTIONS]

Unified CairnOS server deployment controller (SHA-256 verified, redacted output).

Required:
  --mode <relay|egress|all>     relay  = Private EasyTier Relay (Scenario A)
                                egress = Docker-free HTTPS/TLS Egress Gateway (Scenario B)
                                all    = Deploy both A + B on the same host (Scenario C)

Conditional:
  --whitelist <NET_NAME>        Required for relay/all. Comma-separated network name(s).
                                Wildcards (* or ?) are strictly forbidden to prevent open relays.

Optional:
  --hostname <NAME>             Relay hostname (default: cairn-relay-<short-host>)
  --relay-port <PORT>           Relay TCP+UDP port (default: 11010)
  --egress-port <PORT>          Egress TLS port (default: 443)
  --egress-label <LABEL>        Egress display label (default: Cairn-Egress)
  --dry-run                     Validate options and print execution plan without modifying system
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
    relay|egress|all) ;;
    "")
      die "Missing required argument: --mode <relay|egress|all>"
      ;;
    *)
      die "Invalid --mode: '${MODE}' (expected relay, egress, or all)"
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

download_verified_script() {
  local name="$1"
  local expected_sha="$2"
  local dest="$3"

  local urls=(
    "${COS_BASE_URL}/${name}"
    "${GH_RAW_BASE_URL}/${name}"
    "https://gh-proxy.org/${GH_RAW_BASE_URL}/${name}"
    "https://cdn.gh-proxy.com/${GH_RAW_BASE_URL}/${name}"
  )

  local u=""
  local actual_sha=""
  local first_line=""
  for u in "${urls[@]}"; do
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

fail_with_log_tail() {
  local msg="$1"
  printf '[ERROR] %s\n' "$msg" >&2
  if [[ -r "$LOG_FILE" ]]; then
    printf '--- Last 15 lines of %s ---\n' "$LOG_FILE" >&2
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
  printf '%s' "$json" | sed -n "s/.*\"${key}\":\"\([^\"]*\)\".*/\1/p" | head -n 1
}

extract_json_raw() {
  local json="$1"
  local key="$2"
  printf '%s' "$json" | sed -n "s/.*\"${key}\":\([^,}]*\).*/\1/p" | head -n 1
}

emit_combined_json() {
  local relay_line="$1"
  local egress_line="$2"

  if command -v python3 >/dev/null 2>&1; then
    RELAY_LINE="$relay_line" EGRESS_LINE="$egress_line" \
    SETUP_MODE="$MODE" SETUP_LOG="$LOG_FILE" \
    python3 - <<'PYEOF'
import json
import os
import sys

mode = os.environ["SETUP_MODE"]
log_file = os.environ["SETUP_LOG"]
relay_raw = os.environ.get("RELAY_LINE", "").strip()
egress_raw = os.environ.get("EGRESS_LINE", "").strip()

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
if mode in ("egress", "all"):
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

public_ip = ""
if r_src and r_src.get("public_ip"):
    public_ip = r_src["public_ip"]
elif e_src and e_src.get("public_ip"):
    public_ip = e_src["public_ip"]

overall_ok = True
if relay_obj is not None and not relay_obj["ok"]:
    overall_ok = False
if egress_obj is not None and not egress_obj["ok"]:
    overall_ok = False

report = {
    "mode": mode,
    "ok": overall_ok,
    "public_ip": public_ip,
    "relay": relay_obj,
    "egress": egress_obj,
    "log_file": log_file,
}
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

  if [[ "$MODE" == "egress" || "$MODE" == "all" ]]; then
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

  printf 'JSON_REPORT={"mode":"%s","ok":%s,"public_ip":"%s","relay":%s,"egress":%s,"log_file":"%s"}\n' \
    "$(json_escape "$MODE")" \
    "$overall_ok" \
    "$(json_escape "$pub_ip")" \
    "$relay_fragment" \
    "$egress_fragment" \
    "$(json_escape "$LOG_FILE")"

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
  Relay SHA-256   : ${RELAY_SCRIPT_SHA256}
  Egress SHA-256  : ${EGRESS_SCRIPT_SHA256}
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
  (
    umask 077
    : > "$LOG_FILE"
  )
  chmod 0600 "$LOG_FILE"

  local relay_report=""
  local egress_report=""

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

  if [[ "$MODE" == "egress" || "$MODE" == "all" ]]; then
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

  if ! emit_combined_json "$relay_report" "$egress_report"; then
    fail_with_log_tail "One or more post-install health checks reported not-ok."
  fi
}

main "$@"
