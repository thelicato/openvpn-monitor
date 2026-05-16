#!/usr/bin/env bash
set -Eeuo pipefail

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

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    log "Missing required env var: ${name}"
    exit 1
  fi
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

require_command() {
  local command_name="$1"

  if ! command -v "${command_name}" >/dev/null 2>&1; then
    log "Missing required command: ${command_name}"
    exit 1
  fi
}

require_env OVPN_FILE

CHECK_IPS="${CHECK_IPS:-}"
CHECK_DOMAINS="${CHECK_DOMAINS:-}"
DNS_SERVER="$(trim "${DNS_SERVER:-}")"
DNS_SERVER="${DNS_SERVER#@}"

if ! has_csv_entries "${CHECK_IPS}" && ! has_csv_entries "${CHECK_DOMAINS}"; then
  log "At least one of CHECK_IPS or CHECK_DOMAINS must contain a non-empty value"
  exit 1
fi

if has_csv_entries "${CHECK_DOMAINS}"; then
  require_command dig
fi

VPN_NAME="${VPN_NAME:-openvpn-monitor}"
OPENVPN_LOG="${OPENVPN_LOG:-/tmp/openvpn.log}"
CHECK_INTERVAL_MINUTES="${CHECK_INTERVAL_MINUTES:-1}"
OPENVPN_EXTRA_ARGS="${OPENVPN_EXTRA_ARGS:-}"
OPENVPN_RESTART_DELAY="${OPENVPN_RESTART_DELAY:-10}"

require_positive_integer CHECK_INTERVAL_MINUTES "${CHECK_INTERVAL_MINUTES}"
export CHECK_IPS CHECK_DOMAINS CHECK_INTERVAL_MINUTES DNS_SERVER

if [[ ! -f "${OVPN_FILE}" ]]; then
  log "OVPN_FILE does not exist: ${OVPN_FILE}"
  exit 1
fi

if [[ ! -c /dev/net/tun ]]; then
  log "/dev/net/tun is missing. In Compose, add: devices: [\"/dev/net/tun:/dev/net/tun\"]"
  exit 1
fi

OPENVPN_PID=""
MONITOR_PID=""

cleanup() {
  log "Shutting down"
  [[ -n "${MONITOR_PID}" ]] && kill "${MONITOR_PID}" 2>/dev/null || true
  [[ -n "${OPENVPN_PID}" ]] && kill "${OPENVPN_PID}" 2>/dev/null || true
  wait || true
}
trap cleanup SIGINT SIGTERM EXIT

start_openvpn() {
  log "Starting OpenVPN using ${OVPN_FILE}"
  # shellcheck disable=SC2086
  openvpn --config "${OVPN_FILE}" --auth-nocache ${OPENVPN_EXTRA_ARGS} >"${OPENVPN_LOG}" 2>&1 &
  OPENVPN_PID="$!"
  log "OpenVPN started with PID ${OPENVPN_PID}; log: ${OPENVPN_LOG}"
}

start_monitor() {
  log "Starting monitor for CHECK_IPS=${CHECK_IPS:-none} CHECK_DOMAINS=${CHECK_DOMAINS:-none}"
  /app/monitor.sh "${OPENVPN_LOG}" &
  MONITOR_PID="$!"
}

start_openvpn
start_monitor

while true; do
  if ! kill -0 "${OPENVPN_PID}" 2>/dev/null; then
    log "OpenVPN process stopped unexpectedly"
    send_telegram "${VPN_NAME}: OpenVPN process stopped unexpectedly. Restarting it."
    sleep "${OPENVPN_RESTART_DELAY}"
    start_openvpn
  fi

  if ! kill -0 "${MONITOR_PID}" 2>/dev/null; then
    log "Monitor process stopped unexpectedly; restarting it"
    start_monitor
  fi

  sleep 5
done
