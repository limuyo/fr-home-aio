#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

FOREGROUND="${FOREGROUND:-0}"
for arg in "$@"; do
  case "$arg" in
    --foreground) FOREGROUND=1 ;;
    -h|--help)
      echo "Usage: $0 [--foreground]"
      echo "Env: FOREGROUND=1 to run the 15s watchdog loop in foreground (for panel startup)"
      exit 0
      ;;
  esac
done

if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  . "${SCRIPT_DIR}/.env"
  set +a
fi

ENABLE_PROXY="${ENABLE_PROXY:-0}"
ENABLE_HY2="${ENABLE_HY2:-0}"

core_services() {
  local list=(caddy tomato media)
  [[ "$ENABLE_PROXY" == "1" ]] && list+=(xray)
  [[ "$ENABLE_HY2" == "1" ]] && list+=(hy2)
  echo "${list[@]}"
}

is_alive() {
  local svc="$1" pf="${SCRIPT_DIR}/run/${1}.pid" pid
  [[ -f "$pf" ]] || return 1
  pid="$(cat "$pf" 2>/dev/null || true)"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

"${SCRIPT_DIR}/ctl.sh" start-core

if [[ "$FOREGROUND" != "1" ]]; then
  exit 0
fi

STOP_FLAG=0
cleanup() {
  STOP_FLAG=1
  echo "[start] Signal received; stopping core services..."
  "${SCRIPT_DIR}/ctl.sh" stop-core || true
  exit 0
}
trap cleanup INT TERM

echo "[start] Foreground watchdog active (interval: 15s)"
while [[ "$STOP_FLAG" -eq 0 ]]; do
  sleep 15 &
  wait $! || true
  [[ "$STOP_FLAG" -eq 1 ]] && break
  for svc in $(core_services); do
    if ! is_alive "$svc"; then
      echo "[start] Watchdog: ${svc} not running, restarting..."
      "${SCRIPT_DIR}/ctl.sh" on "$svc" || true
    fi
  done
done
