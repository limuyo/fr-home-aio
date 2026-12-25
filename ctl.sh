#!/usr/bin/env bash
set -euo pipefail

# fr-home-aio v2.0 Ultra-Lite On-Demand Service Controller
# Designed for 1.25 vCPU / 4GB RAM / 15GB Disk VPS.
# Always-on core: xray, hysteria, caddy, tomato-webui, media-backend (~220MB RAM)
# On-demand profiles: stash, kavita, lanraragi, abs, tavern, kikoeru

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

PROFILES=(stash kavita lanraragi abs tavern kikoeru)

log()  { printf '\033[1;34m[ctl]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

profile_to_service() {
  case "$1" in
    stash)     echo "stash" ;;
    kavita)    echo "kavita" ;;
    lanraragi) echo "lanraragi" ;;
    abs)       echo "audiobookshelf" ;;
    tavern)    echo "sillytavern" ;;
    kikoeru)   echo "kikoeru" ;;
    *)         return 1 ;;
  esac
}

validate_profile() {
  local name="$1"
  if ! profile_to_service "$name" >/dev/null 2>&1; then
    err "Unknown profile '${name}'. Valid names: ${PROFILES[*]}"
  fi
}

patch_kavita_baseurl() {
  local cfg="appdata/kavita/appsettings.json"
  local patched=""
  for _ in $(seq 1 20); do
    if [[ -f "$cfg" ]]; then
      break
    fi
    sleep 1
  done

  if [[ -f "$cfg" ]]; then
    patched="$(python3 - "$cfg" << 'PYEOF'
import json, sys
from pathlib import Path

p = Path(sys.argv[1])
data = json.loads(p.read_text(encoding="utf-8"))
if data.get("BaseUrl") != "/kavita/":
    data["BaseUrl"] = "/kavita/"
    p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    print("patched")
else:
    print("ok")
PYEOF
)"
    if [[ "$patched" == "patched" ]]; then
      log "Patched Kavita BaseUrl to /kavita/; restarting kavita..."
      docker compose --profile kavita restart kavita >/dev/null 2>&1 || true
    fi
  else
    warn "Kavita appsettings.json did not appear within 20s; run './ctl.sh on kavita' again after first boot if BaseUrl needs patching."
  fi
}

start_profile() {
  local name="$1"
  validate_profile "$name"
  log "Starting profile '${name}' (pulls image if missing)..."
  DOCKER_BUILDKIT=1 docker compose --profile "$name" up -d
  if [[ "$name" == "kavita" ]]; then
    patch_kavita_baseurl
  fi
  log "Profile '${name}' is up."
}

stop_profile() {
  local name="$1"
  local svc
  validate_profile "$name"
  svc="$(profile_to_service "$name")"
  log "Stopping & removing '${name}' (${svc}) to free RAM (data kept in appdata/ & media/)..."
  docker compose --profile "$name" stop "$svc" >/dev/null 2>&1 || true
  docker compose --profile "$name" rm -f "$svc" >/dev/null 2>&1 || true
}

usage() {
  cat <<EOF
Usage: $0 <command> [service]

On-demand services: ${PROFILES[*]}

Commands:
  on <name>     Pull (if missing) & start ONLY that profile
  off <name>    Stop & remove that container (frees 100% RAM; keeps data)
  only <name>   Stop all OTHER on-demand containers, then start <name>
  sleep         Stop ALL on-demand containers (leave ~220MB always-on core)
  status        Compact docker ps + RAM + disk + ZRAM status
  clean         Prune unused Docker images/build cache & clear stash cache
EOF
}

cmd="${1:-}"
target="${2:-}"

case "$cmd" in
  on)
    [[ -n "$target" ]] || { usage >&2; exit 1; }
    start_profile "$target"
    ;;
  off)
    [[ -n "$target" ]] || { usage >&2; exit 1; }
    stop_profile "$target"
    log "Done."
    ;;
  only)
    [[ -n "$target" ]] || { usage >&2; exit 1; }
    validate_profile "$target"
    for p in "${PROFILES[@]}"; do
      if [[ "$p" != "$target" ]]; then
        stop_profile "$p"
      fi
    done
    start_profile "$target"
    ;;
  sleep)
    for p in "${PROFILES[@]}"; do
      stop_profile "$p"
    done
    log "All on-demand services stopped. Always-on core remains running."
    ;;
  status)
    echo "=== Containers ==="
    docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
    echo
    echo "=== Memory ==="
    free -h
    echo
    echo "=== Disk (/) ==="
    df -h /
    echo
    echo "=== ZRAM ==="
    if command -v zramctl >/dev/null 2>&1 && [[ -n "$(zramctl 2>/dev/null || true)" ]]; then
      zramctl
    elif [[ -r /proc/swaps ]] && grep -q zram /proc/swaps; then
      grep -E 'Filename|zram' /proc/swaps
    else
      echo "No active ZRAM device."
    fi
    ;;
  clean)
    log "Pruning unused Docker images & build cache..."
    docker image prune -f
    docker builder prune -f
    if [[ -d "appdata/stash/cache" ]]; then
      log "Clearing appdata/stash/cache/ ..."
      rm -rf appdata/stash/cache/*
    fi
    log "Cleanup complete."
    df -h /
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
