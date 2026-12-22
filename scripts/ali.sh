#!/usr/bin/env bash
# ==============================================================================
# CairnOS Alibaba Cloud CloudShell 1-Line Orchestrator (ali.sh)
# Automates SWAS instance discovery, idempotent firewall rules, remote setup.sh
# execution via RunCommand, and polling + Base64 decoding of JSON_REPORT.
# Usage : ali.sh [--mode <relay|egress|all|check|compute>] [NET_NAME] [REGION] [INSTANCE_ID] [--cmd-file <PATH>] [--dry-run]
# ==============================================================================
unset ALIBABA_CLOUD_CLI_AI_MODE
set +H
set -euo pipefail

COS_SETUP_URL="https://cairn-test-1251061640.cos.ap-guangzhou.myqcloud.com/setup.sh"
GH_SETUP_URL="https://raw.githubusercontent.com/getcairnos/apps/main/scripts/setup.sh"
DEFAULT_REGIONS=(
  "cn-shenzhen"
  "cn-guangzhou"
  "cn-hangzhou"
  "cn-shanghai"
  "cn-beijing"
  "cn-hongkong"
  "ap-southeast-1"
)

MODE=""
NET_NAME=""
REGION="auto"
INSTANCE_ID=""
CMD_FILE=""
DRY_RUN="0"
RAW_COMPUTE_CMD=""

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

info() {
  printf '[ali] %s\n' "$*" >&2
}

usage() {
  cat <<'EOF'
Usage: ali.sh [--dry-run] [--mode] <relay|egress|all|check|compute> [NET_NAME] [REGION] [INSTANCE_ID] [--cmd-file <PATH>]

Alibaba Cloud CloudShell 1-line deterministic orchestrator for CairnOS.

Modes:
  relay         Deploy Private EasyTier Relay (requires NET_NAME)
  egress        Deploy Docker-free HTTPS/TLS Egress Gateway
  all           Deploy Relay + Egress on the same host (requires NET_NAME)
  check         Read-only health check via remote setup.sh --check
  compute       Execute router-copied 1-line compute join command safely (no echo/plaintext logs)

Options:
  --mode <M>          Explicit mode (relay|egress|all|check|compute)
  --cmd-file <PATH>   File containing router-copied compute join command (for --mode compute)
  --region <REGION>   Explicit Alibaba Cloud region (default: auto-scan 7 common regions)
  --instance-id <ID>  Explicit SWAS InstanceId (optional; required if multiple instances exist)
  --dry-run           Validate arguments and print execution plan without calling aliyun API
  -h, --help          Show this help message
EOF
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

validate_net_name() {
  local val="$1"
  validate_no_ctrl "NET_NAME" "$val"
  case "$val" in
    *\**|*\?*)
      die "Wildcards (* or ?) are strictly forbidden in NET_NAME to prevent open relay."
      ;;
    ,*|*,|*,,*)
      die "Argument NET_NAME must not have leading, trailing, or consecutive commas: ${val}"
      ;;
    -*|*\"*|*\'*|*\\*|*\$*|*\`*|*\;*|*\|*|*\&*|*\<*|*\>*)
      die "Argument NET_NAME contains forbidden characters: ${val}"
      ;;
  esac
  if [[ ! "$val" =~ ^[A-Za-z0-9._,-]+$ ]]; then
    die "Invalid NET_NAME: '${val}' (allowed: letters, digits, dot, underscore, hyphen, comma)"
  fi
  local old_ifs="$IFS"
  local tok=""
  local count=0
  IFS=','
  for tok in $val; do
    IFS="$old_ifs"
    if [[ -z "$tok" ]]; then
      die "NET_NAME contains an empty comma-separated entry."
    fi
    case "$tok" in
      -*)
        die "NET_NAME entry must not start with '-': ${tok}"
        ;;
    esac
    count=$(( count + 1 ))
    IFS=','
  done
  IFS="$old_ifs"
  if [[ "$count" -eq 0 ]]; then
    die "NET_NAME must contain at least one network name."
  fi
}

validate_region() {
  local val="$1"
  validate_no_ctrl "REGION" "$val"
  if [[ "$val" != "auto" && ! "$val" =~ ^[a-z0-9-]+$ ]]; then
    die "Invalid REGION: '${val}'"
  fi
}

validate_instance_id() {
  local val="$1"
  validate_no_ctrl "INSTANCE_ID" "$val"
  if [[ -n "$val" && ! "$val" =~ ^[A-Za-z0-9_-]+$ ]]; then
    die "Invalid INSTANCE_ID: '${val}'"
  fi
}

parse_args() {
  local pos=()
  local mode_flag=""
  local region_flag=""
  local iid_flag=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode)
        [[ $# -lt 2 || -z "${2:-}" ]] && die "Missing value for --mode"
        mode_flag="$2"
        shift 2
        ;;
      --cmd-file)
        [[ $# -lt 2 || -z "${2:-}" ]] && die "Missing value for --cmd-file"
        validate_no_ctrl "--cmd-file" "$2"
        CMD_FILE="$2"
        shift 2
        ;;
      --region)
        [[ $# -lt 2 || -z "${2:-}" ]] && die "Missing value for --region"
        region_flag="$2"
        shift 2
        ;;
      --instance-id)
        [[ $# -lt 2 || -z "${2:-}" ]] && die "Missing value for --instance-id"
        iid_flag="$2"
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
      --)
        shift
        while [[ $# -gt 0 ]]; do
          pos+=("$1")
          shift
        done
        ;;
      -*)
        if [[ "$1" == "-" ]]; then
          pos+=("$1")
          shift
        else
          die "Unknown option: $1 (use --help for usage)"
        fi
        ;;
      *)
        pos+=("$1")
        shift
        ;;
    esac
  done

  local idx_offset=0
  if [[ -n "$mode_flag" ]]; then
    MODE="$mode_flag"
    idx_offset=0
  else
    if [[ "${#pos[@]}" -lt 1 ]]; then
      usage >&2
      die "Missing required argument: MODE (relay|egress|all|check|compute)"
    fi
    MODE="${pos[0]}"
    idx_offset=1
  fi

  case "$MODE" in
    relay|egress|all|check|compute) ;;
    *)
      die "Invalid MODE: '${MODE}' (expected relay, egress, all, check, or compute)"
      ;;
  esac

  local p1="${pos[$idx_offset]:-}"
  local p2="${pos[$((idx_offset + 1))]:-}"
  local p3="${pos[$((idx_offset + 2))]:-}"

  if [[ "$MODE" == "check" || "$MODE" == "compute" ]]; then
    NET_NAME=""
    if [[ -n "$p1" && "$p1" != "-" ]]; then
      REGION="$p1"
      INSTANCE_ID="${p2:-}"
    else
      REGION="${p2:-auto}"
      INSTANCE_ID="${p3:-}"
    fi
  elif [[ "$MODE" == "egress" ]]; then
    if [[ -z "$p1" || "$p1" == "-" ]]; then
      NET_NAME=""
      REGION="${p2:-auto}"
      INSTANCE_ID="${p3:-}"
    elif [[ "$p1" == "auto" || "$p1" =~ ^(cn|ap|us|eu|me)-[a-z0-9-]+$ ]]; then
      NET_NAME=""
      REGION="$p1"
      INSTANCE_ID="${p2:-}"
    else
      NET_NAME=""
      REGION="${p2:-auto}"
      INSTANCE_ID="${p3:-}"
    fi
  else
    NET_NAME="$p1"
    REGION="${p2:-auto}"
    INSTANCE_ID="${p3:-}"
    if [[ -z "$NET_NAME" || "$NET_NAME" == "-" ]]; then
      die "NET_NAME is required when MODE is '${MODE}'."
    fi
    validate_net_name "$NET_NAME"
  fi

  [[ -n "$region_flag" ]] && REGION="$region_flag"
  [[ -n "$iid_flag" ]] && INSTANCE_ID="$iid_flag"

  validate_region "$REGION"
  validate_instance_id "$INSTANCE_ID"
}

redact_output_text() {
  sed -E \
    -e 's/(--(mesh-secret|pair-code|token)[[:space:]=]+)"[^"]*"/\1"****"/g' \
    -e "s/(--(mesh-secret|pair-code|token)[[:space:]=]+)'[^']*'/\1'****'/g" \
    -e 's/(--(mesh-secret|pair-code|token)[[:space:]=]+)[^[:space:]"'\'']+/\1****/g' \
    -e 's/(cairntransit:\/\/)[^[:space:]"'\'']+/\1****/g' \
    -e 's/(ET_NETWORK_SECRET=)"[^"]*"/\1"****"/g' \
    -e "s/(ET_NETWORK_SECRET=)'[^']*'/\1'****'/g" \
    -e 's/(ET_NETWORK_SECRET=)[^[:space:]]+/\1****/g' \
    -e 's/(Bearer[[:space:]]+)[^[:space:]"'\'']+/\1****/g'
}

encode_b64() {
  local raw="$1"
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$raw" | python3 -c 'import sys,base64; print(base64.b64encode(sys.stdin.buffer.read()).decode("ascii"), end="")'
  else
    printf '%s' "$raw" | base64 | tr -d '\r\n'
  fi
}

_ALI_STTY_SAVED=""
restore_tty_echo() {
  if [[ -n "${_ALI_STTY_SAVED:-}" ]]; then
    stty "$_ALI_STTY_SAVED" 2>/dev/null || true
    _ALI_STTY_SAVED=""
  else
    stty echo 2>/dev/null || true
  fi
}

read_compute_command_secret() {
  local cmd_text=""
  if [[ -n "$CMD_FILE" ]]; then
    [[ -r "$CMD_FILE" ]] || die "Cannot read --cmd-file: ${CMD_FILE}"
    cmd_text="$(tr -d '\r' < "$CMD_FILE" | sed '/^[[:space:]]*$/d')"
  elif [[ -t 0 ]]; then
    printf '[ali] Paste CairnOS compute join command (input hidden, press Enter): ' >&2
    _ALI_STTY_SAVED="$(stty -g 2>/dev/null || true)"
    trap 'restore_tty_echo; trap - RETURN INT TERM' RETURN
    trap 'restore_tty_echo; printf "\n" >&2; exit 130' INT
    trap 'restore_tty_echo; printf "\n" >&2; exit 143' TERM
    stty -echo 2>/dev/null || true
    IFS= read -r cmd_text || true
    restore_tty_echo
    trap - RETURN INT TERM
    printf '\n' >&2
    cmd_text="$(printf '%s' "$cmd_text" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  else
    cmd_text="$(cat | tr -d '\r' | sed '/^[[:space:]]*$/d')"
  fi

  if [[ -z "$cmd_text" ]]; then
    die "Compute join command is empty. Provide --cmd-file <PATH> or pipe/paste the command via stdin."
  fi
  if ! printf '%s' "$cmd_text" | grep -Eq '(install-compute-agent\.sh|cairn-compute-agent)'; then
    die "Input does not look like a CairnOS compute join command (expected install-compute-agent.sh or cairn-compute-agent)."
  fi
  RAW_COMPUTE_CMD="$cmd_text"
  unset cmd_text
}

build_remote_cmd() {
  if [[ "$MODE" == "check" ]]; then
    cat <<EOF
set -e
S=/tmp/cairn-setup.sh
rm -f "\$S"
curl -fsSL --connect-timeout 10 --max-time 30 '${COS_SETUP_URL}' -o "\$S" || curl -fsSL --connect-timeout 10 --max-time 30 '${GH_SETUP_URL}' -o "\$S"
head -n 1 "\$S" | grep -q '^#!/' || { echo '[ERROR] Invalid setup.sh shebang' >&2; exit 1; }
chmod 0700 "\$S"
bash "\$S" --check
rm -f "\$S"
EOF
    return 0
  fi

  if [[ "$MODE" == "compute" ]]; then
    local cmd_b64=""
    cmd_b64="$(encode_b64 "$RAW_COMPUTE_CMD")"
    RAW_COMPUTE_CMD=""
    if [[ -z "$cmd_b64" || ! "$cmd_b64" =~ ^[A-Za-z0-9+/=]+$ ]]; then
      die "Failed to base64-encode compute join command safely."
    fi
    cat <<EOF
set +x
set +H
set -uo pipefail
umask 077
LOG=/tmp/cairn-compute-install.log
T=\$(mktemp /tmp/cairn-compute-run.XXXXXX)
R=\$(mktemp /tmp/cairn-compute-raw.XXXXXX)
trap 'rm -f "\$T" "\$R"' EXIT
if command -v python3 >/dev/null 2>&1; then
  printf '%s' '${cmd_b64}' | python3 -c 'import sys,base64; sys.stdout.buffer.write(base64.b64decode(sys.stdin.read().strip()))' > "\$T"
else
  printf '%s' '${cmd_b64}' | base64 -d > "\$T"
fi
chmod 0600 "\$T"
RC=0
bash "\$T" > "\$R" 2>&1 || RC=\$?
rm -f "\$T"
rm -f "\$LOG"
sed -E \
  -e 's/(--(mesh-secret|pair-code|token)[[:space:]=]+)"[^"]*"/\1"****"/g' \
  -e "s/(--(mesh-secret|pair-code|token)[[:space:]=]+)'[^']*'/\1'****'/g" \
  -e 's/(--(mesh-secret|pair-code|token)[[:space:]=]+)[^[:space:]"'"'"']+/\1****/g' \
  -e 's/(cairntransit:\/\/)[^[:space:]"'"'"']+/\1****/g' \
  -e 's/(ET_NETWORK_SECRET=)"[^"]*"/\1"****"/g' \
  -e "s/(ET_NETWORK_SECRET=)'[^']*'/\1'****'/g" \
  -e 's/(ET_NETWORK_SECRET=)[^[:space:]]+/\1****/g' \
  -e 's/(Bearer[[:space:]]+)[^[:space:]"'"'"']+/\1****/g' \
  "\$R" > "\$LOG"
chmod 0600 "\$LOG"
rm -f "\$R"
grep -E '(ERR_PAIR_CODE_EXPIRED|^JSON_REPORT=)' "\$LOG" || true
if [ "\$RC" -ne 0 ]; then
  tail -n 15 "\$LOG" >&2 || true
  exit "\$RC"
fi
EOF
    return 0
  fi

  local setup_args="--mode ${MODE}"
  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    setup_args="${setup_args} --whitelist '${NET_NAME}'"
  fi
  cat <<EOF
set -e
S=/tmp/cairn-setup.sh
rm -f "\$S"
curl -fsSL --connect-timeout 10 --max-time 45 '${COS_SETUP_URL}' -o "\$S" || curl -fsSL --connect-timeout 10 --max-time 45 '${GH_SETUP_URL}' -o "\$S"
head -n 1 "\$S" | grep -q '^#!/' || { echo '[ERROR] Invalid setup.sh shebang' >&2; exit 1; }
chmod 0700 "\$S"
bash "\$S" ${setup_args}
EOF
}

decode_b64() {
  local b64="$1"
  if [[ -z "$b64" ]]; then
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$b64" | python3 -c 'import sys,base64; print(base64.b64decode(sys.stdin.read().strip()).decode("utf-8","replace"), end="")'
  else
    printf '%s' "$b64" | base64 -d 2>/dev/null || true
  fi
}

open_firewall_idempotent() {
  local region="$1"
  local iid="$2"
  local proto="$3"
  local port="$4"
  local remark="$5"

  local out=""
  local rc=0
  out="$(aliyun swas-open CreateFirewallRule \
    --region "$region" \
    --RegionId "$region" \
    --InstanceId "$iid" \
    --RuleProtocol "$proto" \
    --Port "$port" \
    --Remark "$remark" 2>&1)" || rc=$?

  if [[ "$rc" -eq 0 ]]; then
    info "Firewall rule opened: ${proto} ${port} (${remark})"
    return 0
  fi

  if printf '%s' "$out" | grep -Eqi 'Duplicate|AlreadyExist|already exist|Conflict'; then
    info "Firewall rule already exists (ignored): ${proto} ${port}"
    return 0
  fi

  # Fallback check via ListFirewallRules to verify if port + protocol is already open
  local rules_json=""
  rules_json="$(aliyun swas-open ListFirewallRules \
    --region "$region" \
    --RegionId "$region" \
    --InstanceId "$iid" 2>/dev/null || true)"
  if [[ -n "$rules_json" ]] && printf '%s' "$rules_json" | jq -e --arg p "$port" --arg pr "$proto" '
    .FirewallRules[]?
    | select((.Port == $p or .Port == ($p + "/" + $p)) and (
        if $pr == "TCP+UDP" then
          (.RuleProtocol == "TCP+UDP" or .RuleProtocol == "ALL")
        elif $pr == "TCP" then
          (.RuleProtocol == "TCP" or .RuleProtocol == "TCP+UDP" or .RuleProtocol == "ALL")
        else
          (.RuleProtocol == $pr or .RuleProtocol == "ALL")
        end
      ))
  ' >/dev/null 2>&1; then
    info "Firewall rule verified already open: ${proto} ${port}"
    return 0
  fi

  die "Failed to open firewall rule ${proto} ${port} on ${iid}: ${out}"
}

discover_instance() {
  local regions=()
  if [[ "$REGION" == "auto" ]]; then
    regions=("${DEFAULT_REGIONS[@]}")
  else
    regions=("$REGION")
  fi

  local found_regions=()
  local found_iids=()
  local found_ips=()
  local found_states=()

  local r=""
  local resp=""
  local lines=""
  local line=""
  local iid=""
  local ip=""
  local st=""

  for r in "${regions[@]}"; do
    resp="$(aliyun swas-open ListInstances --region "$r" --RegionId "$r" 2>/dev/null || true)"
    [[ -z "$resp" ]] && continue
    lines="$(printf '%s' "$resp" | jq -r '.Instances[]? | [(.InstanceId // ""), (.PublicIpAddress // ""), (.Status // "")] | @tsv' 2>/dev/null || true)"
    [[ -z "$lines" ]] && continue
    while IFS=$'\t' read -r iid ip st; do
      [[ -z "$iid" ]] && continue
      if [[ -n "$INSTANCE_ID" && "$iid" != "$INSTANCE_ID" ]]; then
        continue
      fi
      found_regions+=("$r")
      found_iids+=("$iid")
      found_ips+=("$ip")
      found_states+=("$st")
    done <<EOF
${lines}
EOF
  done

  local count="${#found_iids[@]}"
  if [[ "$count" -eq 0 ]]; then
    die "No Alibaba Cloud SWAS instance found (region=${REGION}, instance=${INSTANCE_ID:-any})."
  fi

  if [[ "$count" -gt 1 ]]; then
    printf '[ERROR] Multiple SWAS instances found (%d). Please re-run with explicit REGION and INSTANCE_ID:\n' "$count" >&2
    local idx=0
    while [[ "$idx" -lt "$count" ]]; do
      printf '  - region=%s  instance_id=%s  public_ip=%s  status=%s\n' \
        "${found_regions[$idx]}" "${found_iids[$idx]}" "${found_ips[$idx]}" "${found_states[$idx]}" >&2
      idx=$(( idx + 1 ))
    done
    exit 1
  fi

  TARGET_REGION="${found_regions[0]}"
  TARGET_IID="${found_iids[0]}"
  TARGET_IP="${found_ips[0]}"
  info "Target SWAS instance: region=${TARGET_REGION} id=${TARGET_IID} ip=${TARGET_IP}"
}

print_dry_run() {
  local fw_plan=""
  local remote_desc="${COS_SETUP_URL} (fallback: ${GH_SETUP_URL})"
  local poll_desc="every 5s, max 60 attempts (5 min)"
  case "$MODE" in
    relay)   fw_plan="TCP+UDP 11010" ;;
    egress)  fw_plan="TCP 443" ;;
    all)     fw_plan="TCP+UDP 11010, TCP 443" ;;
    check)   fw_plan="(none - read-only check)"; poll_desc="every 2s, max 30 attempts (60s)" ;;
    compute) fw_plan="(none - outbound mesh)"; remote_desc="base64-sealed compute join command -> /tmp/cairn-compute-install.log (redacted)" ;;
  esac
  cat <<EOF
[ali.sh] DRY-RUN PLAN (no API calls made)
  ALIBABA_CLOUD_CLI_AI_MODE : unset
  History Expansion         : disabled (set +H)
  Mode                      : ${MODE}
  Whitelist (NET_NAME)      : ${NET_NAME:-"(not used)"}
  Compute Cmd File          : ${CMD_FILE:-"(stdin silent read when compute)"}
  Region                    : ${REGION} (auto-scan: ${DEFAULT_REGIONS[*]})
  Instance ID               : ${INSTANCE_ID:-"(auto-discover unique instance)"}
  Firewall Rules            : ${fw_plan}
  Remote Action             : ${remote_desc}
  Polling                   : ${poll_desc}
EOF
}

main() {
  parse_args "$@"

  if [[ "$DRY_RUN" == "1" ]]; then
    print_dry_run
    exit 0
  fi

  command -v aliyun >/dev/null 2>&1 || die "aliyun CLI not found. Run this script inside Alibaba Cloud CloudShell."
  command -v jq >/dev/null 2>&1 || die "jq not found."

  if [[ "$MODE" == "compute" ]]; then
    read_compute_command_secret
  fi

  TARGET_REGION=""
  TARGET_IID=""
  TARGET_IP=""
  discover_instance

  if [[ "$MODE" == "relay" || "$MODE" == "all" ]]; then
    open_firewall_idempotent "$TARGET_REGION" "$TARGET_IID" "TCP+UDP" "11010" "CairnOS EasyTier Relay"
  fi
  if [[ "$MODE" == "egress" || "$MODE" == "all" ]]; then
    open_firewall_idempotent "$TARGET_REGION" "$TARGET_IID" "TCP" "443" "CairnOS Egress Gateway"
  fi

  local remote_cmd=""
  remote_cmd="$(build_remote_cmd)"
  RAW_COMPUTE_CMD=""

  local cmd_name="cairn-server-setup"
  local cmd_timeout="300"
  local poll_interval="5"
  local poll_max="60"
  if [[ "$MODE" == "check" ]]; then
    cmd_name="cairn-server-check"
    cmd_timeout="60"
    poll_interval="2"
    poll_max="30"
  elif [[ "$MODE" == "compute" ]]; then
    cmd_name="cairn-compute-join"
    cmd_timeout="300"
  fi

  info "Dispatching remote ${MODE} command via swas-open RunCommand..."
  local run_resp=""
  run_resp="$(aliyun swas-open RunCommand \
    --region "$TARGET_REGION" \
    --RegionId "$TARGET_REGION" \
    --InstanceId "$TARGET_IID" \
    --Name "$cmd_name" \
    --Type RunShellScript \
    --Timeout "$cmd_timeout" \
    --WorkingDir /root \
    --CommandContent "$remote_cmd")"
  unset remote_cmd

  local invoke_id=""
  invoke_id="$(printf '%s' "$run_resp" | jq -r '.InvokeId // empty')"
  if [[ -z "$invoke_id" ]]; then
    die "RunCommand did not return InvokeId: ${run_resp}"
  fi
  info "InvokeId=${invoke_id}; polling DescribeInvocationResult..."

  local attempt=0
  local status="Pending"
  local exit_code=""
  local output_b64=""
  local poll_resp=""

  while [[ "$attempt" -lt "$poll_max" ]]; do
    attempt=$(( attempt + 1 ))
    poll_resp="$(aliyun swas-open DescribeInvocationResult \
      --region "$TARGET_REGION" \
      --RegionId "$TARGET_REGION" \
      --InstanceId "$TARGET_IID" \
      --InvokeId "$invoke_id" 2>/dev/null || true)"
    if [[ -n "$poll_resp" ]] && printf '%s' "$poll_resp" | jq -e '.InvocationResult' >/dev/null 2>&1; then
      status="$(printf '%s' "$poll_resp" | jq -r '.InvocationResult.InvocationStatus // "Pending"' 2>/dev/null || printf 'Pending')"
      exit_code="$(printf '%s' "$poll_resp" | jq -r '.InvocationResult.ExitCode // ""' 2>/dev/null || true)"
      output_b64="$(printf '%s' "$poll_resp" | jq -r '.InvocationResult.Output // ""' 2>/dev/null || true)"
      case "$status" in
        Success|Failed|Aborted|Timeout|Error|Stopped)
          break
          ;;
      esac
    fi
    if [[ $(( attempt % 3 )) -eq 0 ]]; then
      local elapsed=$(( attempt * poll_interval ))
      info "Waiting for remote ${MODE} (${elapsed}s, status=${status})..."
    fi
    sleep "$poll_interval"
  done

  local decoded=""
  decoded="$(decode_b64 "$output_b64" | redact_output_text)"
  local json_line=""
  json_line="$(printf '%s\n' "$decoded" | grep '^JSON_REPORT=' | tail -n 1 || true)"
  local err_line=""
  err_line="$(printf '%s\n' "$decoded" | grep 'ERR_PAIR_CODE_EXPIRED' | tail -n 1 || true)"

  printf 'STATUS=%s\n' "$status"
  printf 'EXIT_CODE=%s\n' "${exit_code:-unknown}"
  if [[ -n "$err_line" ]]; then
    printf '%s\n' "$err_line"
  fi
  if [[ -n "$json_line" ]]; then
    printf '%s\n' "$json_line"
  fi

  if [[ "$status" != "Success" || "$exit_code" != "0" ]]; then
    if [[ -n "$decoded" ]]; then
      printf -- '--- Last 15 lines of remote output (redacted) ---\n' >&2
      printf '%s\n' "$decoded" | tail -n 15 >&2
    fi
    exit 1
  fi
}

if [[ "${CAIRN_ALI_LIB_ONLY:-0}" != "1" ]]; then
  main "$@"
fi
