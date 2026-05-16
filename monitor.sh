#!/usr/bin/env bash
set -Eeuo pipefail

OPENVPN_LOG="${1:-/tmp/openvpn.log}"
VPN_NAME="${VPN_NAME:-openvpn-monitor}"
CHECK_IPS="${CHECK_IPS:-}"
CHECK_DOMAINS="${CHECK_DOMAINS:-}"
DNS_SERVER="${DNS_SERVER:-}"
CHECK_INTERVAL_MINUTES="${CHECK_INTERVAL_MINUTES:-1}"
STARTUP_GRACE_SECONDS="${STARTUP_GRACE_SECONDS:-30}"
PING_COUNT="${PING_COUNT:-2}"
PING_TIMEOUT="${PING_TIMEOUT:-3}"
ALERT_COOLDOWN_SECONDS="${ALERT_COOLDOWN_SECONDS:-900}"
RECOVERY_NOTIFICATIONS="${RECOVERY_NOTIFICATIONS:-true}"
FAILURE_THRESHOLD="${FAILURE_THRESHOLD:-1}"

log() {
  echo "[$(date -Iseconds)] $*"
}

send_telegram() {
  local text="$1"

  if [[ -z "${TELEGRAM_BOT_TOKEN:-}" || -z "${TELEGRAM_CHAT_ID:-}" ]]; then
    log "Telegram credentials are not configured; alert not sent: ${text}"
    return 0
  fi

  curl -fsS \
    --connect-timeout "${TELEGRAM_CONNECT_TIMEOUT:-10}" \
    --max-time "${TELEGRAM_MAX_TIME:-20}" \
    -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    -d "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=${text}" \
    >/dev/null || log "Failed to send Telegram alert"
}

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

has_csv_entries() {
  local value="${1:-}"
  local -a raw_values=()
  local raw_value entry

  IFS=',' read -r -a raw_values <<< "${value}"
  for raw_value in "${raw_values[@]}"; do
    entry="$(trim "${raw_value}")"
    [[ -n "${entry}" ]] && return 0
  done

  return 1
}

require_positive_integer() {
  local name="$1"
  local value="$2"

  if [[ ! "${value}" =~ ^[1-9][0-9]*$ ]]; then
    log "${name} must be a positive integer"
    exit 1
  fi
}

wait_for_tun() {
  local waited=0
  while (( waited < STARTUP_GRACE_SECONDS )); do
    if ip link show tun0 >/dev/null 2>&1 || grep -q "Initialization Sequence Completed" "${OPENVPN_LOG}" 2>/dev/null; then
      log "OpenVPN appears ready"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done

  log "Startup grace period elapsed; checks will begin anyway"
}

check_ip() {
  local ip="$1"
  ping -c "${PING_COUNT}" -W "${PING_TIMEOUT}" "${ip}" >/dev/null 2>&1
}

dig_query() {
  local domain="$1"
  local record_type="$2"
  local -a dig_args=()

  if [[ -n "${DNS_SERVER}" ]]; then
    dig_args+=("@${DNS_SERVER}")
  fi

  dig_args+=(+short +time=3 +tries=1 "${domain}" "${record_type}")
  dig "${dig_args[@]}"
}

is_ip_address() {
  local value="$1"

  [[ "${value}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && return 0
  [[ "${value}" == *:* && "${value}" =~ ^[0-9A-Fa-f:.]+$ ]] && return 0

  return 1
}

check_domain() {
  local domain="$1"
  local output line

  output="$({ dig_query "${domain}" A || true; dig_query "${domain}" AAAA || true; } 2>/dev/null)"

  while IFS= read -r line; do
    line="$(trim "${line}")"
    if is_ip_address "${line}"; then
      return 0
    fi
  done <<< "${output}"

  return 1
}

join_or_none() {
  local -n values="$1"

  if (( ${#values[@]} == 0 )); then
    printf 'none'
    return 0
  fi

  printf '%s' "${values[*]}"
}

DNS_SERVER="$(trim "${DNS_SERVER}")"
DNS_SERVER="${DNS_SERVER#@}"

require_positive_integer CHECK_INTERVAL_MINUTES "${CHECK_INTERVAL_MINUTES}"
CHECK_INTERVAL_SECONDS=$((CHECK_INTERVAL_MINUTES * 60))
CHECK_INTERVAL_UNIT="minutes"
if [[ "${CHECK_INTERVAL_MINUTES}" == "1" ]]; then
  CHECK_INTERVAL_UNIT="minute"
fi

if ! has_csv_entries "${CHECK_IPS}" && ! has_csv_entries "${CHECK_DOMAINS}"; then
  log "At least one of CHECK_IPS or CHECK_DOMAINS must contain a non-empty value"
  exit 1
fi

wait_for_tun
log "Monitoring every ${CHECK_INTERVAL_MINUTES} ${CHECK_INTERVAL_UNIT}"
if has_csv_entries "${CHECK_DOMAINS}"; then
  if [[ -n "${DNS_SERVER}" ]]; then
    log "DNS checks will use server ${DNS_SERVER}"
  else
    log "DNS checks will use the container resolver"
  fi
fi

vpn_was_down="unknown"
last_alert_ts=0
consecutive_failures=0

while true; do
  failed_ips=()
  ok_ips=()
  failed_domains=()
  ok_domains=()

  if has_csv_entries "${CHECK_IPS}"; then
    IFS=',' read -r -a raw_ips <<< "${CHECK_IPS}"

    for raw_ip in "${raw_ips[@]}"; do
      ip="$(trim "${raw_ip}")"
      [[ -z "${ip}" ]] && continue

      if check_ip "${ip}"; then
        ok_ips+=("${ip}")
      else
        failed_ips+=("${ip}")
      fi
    done
  fi

  if has_csv_entries "${CHECK_DOMAINS}"; then
    IFS=',' read -r -a raw_domains <<< "${CHECK_DOMAINS}"

    for raw_domain in "${raw_domains[@]}"; do
      domain="$(trim "${raw_domain}")"
      [[ -z "${domain}" ]] && continue

      if check_domain "${domain}"; then
        ok_domains+=("${domain}")
      else
        failed_domains+=("${domain}")
      fi
    done
  fi

  if (( ${#failed_ips[@]} > 0 || ${#failed_domains[@]} > 0 )); then
    consecutive_failures=$((consecutive_failures + 1))
    now_ts="$(date +%s)"

    log "VPN check failed. Failed IPs: $(join_or_none failed_ips). Failed domains: $(join_or_none failed_domains). OK IPs: $(join_or_none ok_ips). OK domains: $(join_or_none ok_domains). Consecutive failures: ${consecutive_failures}"

    if (( consecutive_failures >= FAILURE_THRESHOLD )) && (( now_ts - last_alert_ts >= ALERT_COOLDOWN_SECONDS )); then
      send_telegram "${VPN_NAME}: VPN/internal network check failed. Unreachable IPs: $(join_or_none failed_ips). Unresolved domains: $(join_or_none failed_domains). Reachable IPs: $(join_or_none ok_ips). Resolved domains: $(join_or_none ok_domains)."
      last_alert_ts="${now_ts}"
      vpn_was_down="true"
    fi
  else
    log "VPN check OK. Reachable IPs: $(join_or_none ok_ips). Resolved domains: $(join_or_none ok_domains)"

    if [[ "${vpn_was_down}" == "true" && "${RECOVERY_NOTIFICATIONS}" == "true" ]]; then
      send_telegram "${VPN_NAME}: VPN/internal network check recovered. Reachable IPs: $(join_or_none ok_ips). Resolved domains: $(join_or_none ok_domains)."
    fi

    vpn_was_down="false"
    consecutive_failures=0
  fi

  sleep "${CHECK_INTERVAL_SECONDS}"
done
