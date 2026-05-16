#!/usr/bin/env bash
set -Eeuo pipefail

OPENVPN_LOG="${1:-/tmp/openvpn.log}"
VPN_NAME="${VPN_NAME:-openvpn-monitor}"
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

require_positive_integer CHECK_INTERVAL_MINUTES "${CHECK_INTERVAL_MINUTES}"
CHECK_INTERVAL_SECONDS=$((CHECK_INTERVAL_MINUTES * 60))
CHECK_INTERVAL_UNIT="minutes"
if [[ "${CHECK_INTERVAL_MINUTES}" == "1" ]]; then
  CHECK_INTERVAL_UNIT="minute"
fi

wait_for_tun
log "Monitoring every ${CHECK_INTERVAL_MINUTES} ${CHECK_INTERVAL_UNIT}"

vpn_was_down="unknown"
last_alert_ts=0
consecutive_failures=0

while true; do
  IFS=',' read -r -a raw_ips <<< "${CHECK_IPS}"

  failed_ips=()
  ok_ips=()

  for raw_ip in "${raw_ips[@]}"; do
    ip="$(trim "${raw_ip}")"
    [[ -z "${ip}" ]] && continue

    if check_ip "${ip}"; then
      ok_ips+=("${ip}")
    else
      failed_ips+=("${ip}")
    fi
  done

  if (( ${#failed_ips[@]} > 0 )); then
    consecutive_failures=$((consecutive_failures + 1))
    now_ts="$(date +%s)"

    log "VPN check failed. Failed IPs: ${failed_ips[*]}. OK IPs: ${ok_ips[*]:-none}. Consecutive failures: ${consecutive_failures}"

    if (( consecutive_failures >= FAILURE_THRESHOLD )) && (( now_ts - last_alert_ts >= ALERT_COOLDOWN_SECONDS )); then
      send_telegram "${VPN_NAME}: VPN/internal network check failed. Unreachable IPs: ${failed_ips[*]}. Reachable IPs: ${ok_ips[*]:-none}."
      last_alert_ts="${now_ts}"
      vpn_was_down="true"
    fi
  else
    log "VPN check OK. Reachable IPs: ${ok_ips[*]}"

    if [[ "${vpn_was_down}" == "true" && "${RECOVERY_NOTIFICATIONS}" == "true" ]]; then
      send_telegram "${VPN_NAME}: VPN/internal network check recovered. Reachable IPs: ${ok_ips[*]}."
    fi

    vpn_was_down="false"
    consecutive_failures=0
  fi

  sleep "${CHECK_INTERVAL_SECONDS}"
done
