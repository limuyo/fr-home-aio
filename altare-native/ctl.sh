#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BIN_DIR="${SCRIPT_DIR}/bin"
OPT_DIR="${SCRIPT_DIR}/opt"
RUN_DIR="${SCRIPT_DIR}/run"
LOG_DIR="${SCRIPT_DIR}/logs"
MEDIA_DIR="${SCRIPT_DIR}/media"
APPDATA_DIR="${SCRIPT_DIR}/appdata"

mkdir -p "$BIN_DIR" "$OPT_DIR" "$RUN_DIR" "$LOG_DIR" "$MEDIA_DIR" "$APPDATA_DIR"

if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  . "${SCRIPT_DIR}/.env"
  set +a
fi

ENABLE_PROXY="${ENABLE_PROXY:-0}"
ENABLE_HY2="${ENABLE_HY2:-0}"
PORT_WEB="${PORT_WEB:-24444}"
PORT_PROXY="${PORT_PROXY:-24443}"
TOMATO_PORT="${TOMATO_PORT:-18423}"
MEDIA_PORT="${MEDIA_PORT:-8080}"
STASH_PORT="${STASH_PORT:-9999}"
KAVITA_PORT="${KAVITA_PORT:-5000}"
TAVERN_PORT="${TAVERN_PORT:-8000}"
FILE_TTL_MINUTES="${FILE_TTL_MINUTES:-30}"

MAX_LOG_BYTES=$((5 * 1024 * 1024))

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)
      GO_ARCH="amd64"
      KAVITA_ARCH="x64"
      STASH_ASSET="stash-linux"
      XRAY_ARCH="64"
      ;;
    aarch64|arm64)
      GO_ARCH="arm64"
      KAVITA_ARCH="arm64"
      STASH_ASSET="stash-linux-arm64v8"
      XRAY_ARCH="arm64-v8a"
      ;;
    *)
      GO_ARCH="amd64"
      KAVITA_ARCH="x64"
      STASH_ASSET="stash-linux"
      XRAY_ARCH="64"
      ;;
  esac
}

log() { echo "[ctl] $*"; }
warn() { echo "[ctl][WARN] $*" >&2; }

truncate_if_large() {
  local f="$1"
  if [[ -f "$f" ]]; then
    local sz
    sz="$(wc -c < "$f" 2>/dev/null || echo 0)"
    if [[ "$sz" -gt "$MAX_LOG_BYTES" ]]; then
      local tail_tmp="${f}.tmp"
      tail -n 200 "$f" > "$tail_tmp" 2>/dev/null || : > "$tail_tmp"
      mv -f "$tail_tmp" "$f"
      echo "[ctl] Truncated large log ${f} (${sz} bytes)"
    fi
  fi
}

pid_file() { echo "${RUN_DIR}/${1}.pid"; }
log_file() { echo "${LOG_DIR}/${1}.log"; }

is_running() {
  local svc="$1" pf pid
  pf="$(pid_file "$svc")"
  [[ -f "$pf" ]] || return 1
  pid="$(cat "$pf" 2>/dev/null || true)"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

core_services() {
  local list=(caddy tomato media)
  [[ "$ENABLE_PROXY" == "1" ]] && list+=(xray)
  [[ "$ENABLE_HY2" == "1" ]] && list+=(hy2)
  echo "${list[@]}"
}

start_svc() {
  local svc="$1"
  if is_running "$svc"; then
    log "${svc} already running (PID $(cat "$(pid_file "$svc")"))"
    return 0
  fi

  local lf pf
  lf="$(log_file "$svc")"
  pf="$(pid_file "$svc")"
  truncate_if_large "$lf"

  case "$svc" in
    caddy)
      if [[ ! -x "${BIN_DIR}/caddy" ]]; then
        warn "caddy binary missing (${BIN_DIR}/caddy)"
        return 1
      fi
      if [[ ! -f "${APPDATA_DIR}/caddy/Caddyfile" ]]; then
        warn "Caddyfile missing (${APPDATA_DIR}/caddy/Caddyfile)"
        return 1
      fi
      nohup "${BIN_DIR}/caddy" run --config "${APPDATA_DIR}/caddy/Caddyfile" --adapter caddyfile \
        </dev/null >>"$lf" 2>&1 &
      ;;
    tomato)
      if [[ ! -x "${BIN_DIR}/tomato-webui" ]]; then
        warn "tomato-webui binary missing (${BIN_DIR}/tomato-webui)"
        return 1
      fi
      mkdir -p "${APPDATA_DIR}/tomato"
      (
        cd "${APPDATA_DIR}/tomato"
        nohup env TOMATO_WEB_PASSWORD="${TOMATO_WEB_PASSWORD:-}" PORT="${TOMATO_PORT}" \
          "${BIN_DIR}/tomato-webui" </dev/null >>"$lf" 2>&1 &
        echo $! > "$pf"
      )
      log "Started ${svc} (PID $(cat "$pf"))"
      return 0
      ;;
    media)
      local py="${SCRIPT_DIR}/venv-media/bin/python"
      local uv="${SCRIPT_DIR}/venv-media/bin/uvicorn"
      local app_dir="${SCRIPT_DIR}/media-hub-lite"
      if [[ -x "$py" ]] && [[ -f "${app_dir}/backend/app.py" ]]; then
        (
          cd "${app_dir}/backend"
          nohup env \
            PORT="$MEDIA_PORT" \
            HOST="127.0.0.1" \
            FILE_TTL_MINUTES="${FILE_TTL_MINUTES:-20}" \
            MIN_FREE_MB="${MIN_FREE_MB:-1536}" \
            MAX_FILESIZE_MB="${MAX_FILESIZE_MB:-512}" \
            MAX_CONCURRENT_DOWNLOADS="${MAX_CONCURRENT_DOWNLOADS:-1}" \
            "$py" "${app_dir}/backend/app.py" </dev/null >>"$lf" 2>&1 &
          echo $! > "$pf"
        )
        log "Started ${svc} (PID $(cat "$pf"))"
        return 0
      fi
      if [[ ! -x "$uv" ]]; then
        warn "media-hub-lite backend/app.py not found and venv-media uvicorn missing"
        return 1
      fi
      local module="backend.main:app"
      if [[ -f "${app_dir}/backend/app/main.py" ]]; then
        module="app.main:app"
        app_dir="${app_dir}/backend"
      elif [[ -f "${app_dir}/backend/main.py" ]]; then
        module="main:app"
        app_dir="${app_dir}/backend"
      fi
      (
        cd "$app_dir"
        nohup "$uv" "$module" --host 127.0.0.1 --port "$MEDIA_PORT" \
          </dev/null >>"$lf" 2>&1 &
        echo $! > "$pf"
      )
      log "Started ${svc} (PID $(cat "$pf"))"
      return 0
      ;;
    xray)
      if [[ ! -x "${BIN_DIR}/xray" ]]; then
        warn "xray binary missing; run ./ctl.sh install xray"
        return 1
      fi
      nohup "${BIN_DIR}/xray" run -config "${APPDATA_DIR}/xray/config.json" \
        </dev/null >>"$lf" 2>&1 &
      ;;
    hy2)
      if [[ ! -x "${BIN_DIR}/hysteria" ]]; then
        warn "hysteria binary missing; run ./ctl.sh install hy2"
        return 1
      fi
      nohup "${BIN_DIR}/hysteria" server -c "${APPDATA_DIR}/hy2/config.yaml" \
        </dev/null >>"$lf" 2>&1 &
      ;;
    stash)
      if [[ ! -x "${BIN_DIR}/stash" ]]; then
        log "stash not installed yet; installing now..."
        install_app stash
      fi
      mkdir -p "${APPDATA_DIR}/stash"
      local args=(--nobrowser --port "$STASH_PORT")
      [[ -f "${APPDATA_DIR}/stash/config.yml" ]] && args=(--config "${APPDATA_DIR}/stash/config.yml" --nobrowser)
      nohup "${BIN_DIR}/stash" "${args[@]}" </dev/null >>"$lf" 2>&1 &
      ;;
    kavita)
      if [[ ! -x "${OPT_DIR}/kavita/Kavita" ]]; then
        log "kavita not installed yet; installing now..."
        install_app kavita
      fi
      (
        cd "${OPT_DIR}/kavita"
        nohup "${OPT_DIR}/kavita/Kavita" </dev/null >>"$lf" 2>&1 &
        echo $! > "$pf"
      )
      log "Started ${svc} (PID $(cat "$pf"))"
      return 0
      ;;
    tavern)
      if [[ ! -d "${OPT_DIR}/SillyTavern" ]]; then
        log "tavern not installed yet; installing now..."
        install_app tavern
      fi
      if ! command -v node >/dev/null 2>&1; then
        warn "node not found; SillyTavern requires Node 20+"
        return 1
      fi
      (
        cd "${OPT_DIR}/SillyTavern"
        nohup node server.js </dev/null >>"$lf" 2>&1 &
        echo $! > "$pf"
      )
      log "Started ${svc} (PID $(cat "$pf"))"
      return 0
      ;;
    *)
      warn "Unknown service: ${svc}"
      return 1
      ;;
  esac

  echo $! > "$pf"
  log "Started ${svc} (PID $(cat "$pf"))"
}

stop_svc() {
  local svc="$1" pf pid
  pf="$(pid_file "$svc")"
  if ! [[ -f "$pf" ]]; then
    return 0
  fi
  pid="$(cat "$pf" 2>/dev/null || true)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    log "Stopping ${svc} (PID ${pid})..."
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.5
    done
    if kill -0 "$pid" 2>/dev/null; then
      warn "${svc} did not exit cleanly; sending SIGKILL"
      kill -9 "$pid" 2>/dev/null || true
    fi
  fi
  rm -f "$pf"
}

install_app() {
  detect_arch
  local app="$1" tmp
  case "$app" in
    stash)
      tmp="$(mktemp -d /tmp/fr-home-stash.XXXXXX)"
      log "Downloading latest stash (${STASH_ASSET})..."
      local url="https://github.com/stashapp/stash/releases/latest/download/${STASH_ASSET}"
      curl -fSL --max-time 180 "$url" -o "${tmp}/stash"
      install -m 755 "${tmp}/stash" "${BIN_DIR}/stash"
      rm -rf "$tmp"
      log "Installed stash -> ${BIN_DIR}/stash"
      ;;
    kavita)
      tmp="$(mktemp -d /tmp/fr-home-kavita.XXXXXX)"
      local url="https://github.com/Kareadita/Kavita/releases/latest/download/kavita-linux-${KAVITA_ARCH}.tar.gz"
      log "Downloading latest kavita (${KAVITA_ARCH})..."
      curl -fSL --max-time 180 "$url" -o "${tmp}/kavita.tar.gz"
      rm -rf "${OPT_DIR}/kavita"
      mkdir -p "${OPT_DIR}/kavita"
      tar -xzf "${tmp}/kavita.tar.gz" -C "${OPT_DIR}/kavita" --strip-components=1
      rm -rf "$tmp"
      mkdir -p "${OPT_DIR}/kavita/config"
      local app_cfg="${OPT_DIR}/kavita/config/appsettings.json"
      python3 - "$app_cfg" "$KAVITA_PORT" << 'PY'
import json, sys
from pathlib import Path
p = Path(sys.argv[1])
port = int(sys.argv[2])
data = {}
if p.exists():
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        data = {}
data["BaseUrl"] = "/kavita/"
data["Port"] = port
p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY
      log "Installed kavita -> ${OPT_DIR}/kavita (BaseUrl patched to /kavita/)"
      ;;
    tavern)
      if ! command -v node >/dev/null 2>&1; then
        warn "Node.js 20+ is required for SillyTavern but not installed."
        warn "Install Node 20+ first (e.g. via nvm or NodeSource), then rerun: ./ctl.sh install tavern"
        return 1
      fi
      local nmaj
      nmaj="$(node -v 2>/dev/null | sed 's/^v//' | cut -d. -f1 || echo 0)"
      if [[ "$nmaj" -lt 20 ]]; then
        warn "Node.js >= 20 required (found $(node -v)). Upgrade Node before running SillyTavern."
        return 1
      fi
      if [[ ! -d "${OPT_DIR}/SillyTavern/.git" ]]; then
        log "Shallow-cloning SillyTavern..."
        git clone --depth 1 https://github.com/SillyTavern/SillyTavern.git "${OPT_DIR}/SillyTavern"
      fi
      (
        cd "${OPT_DIR}/SillyTavern"
        npm install --omit=dev --no-audit --no-fund
      )
      if [[ -f "${APPDATA_DIR}/tavern/config.yaml" ]]; then
        cp -f "${APPDATA_DIR}/tavern/config.yaml" "${OPT_DIR}/SillyTavern/config.yaml"
      fi
      log "Installed SillyTavern -> ${OPT_DIR}/SillyTavern"
      ;;
    xray)
      tmp="$(mktemp -d /tmp/fr-home-xray.XXXXXX)"
      local tag
      tag="$(curl -fsSL --max-time 15 https://api.github.com/repos/XTLS/Xray-core/releases/latest \
        | python3 -c "import json,sys; print(json.load(sys.stdin).get('tag_name',''))" 2>/dev/null || true)"
      if [[ -z "$tag" ]]; then
        rm -rf "$tmp"
        warn "Could not resolve latest Xray-core tag"
        return 1
      fi
      local url="https://github.com/XTLS/Xray-core/releases/download/${tag}/Xray-linux-${XRAY_ARCH}.zip"
      log "Downloading xray ${tag}..."
      curl -fSL --max-time 120 "$url" -o "${tmp}/xray.zip"
      unzip -qo "${tmp}/xray.zip" -d "$tmp"
      install -m 755 "${tmp}/xray" "${BIN_DIR}/xray"
      rm -rf "$tmp"
      log "Installed xray -> ${BIN_DIR}/xray"
      ;;
    hy2)
      local url="https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${GO_ARCH}"
      log "Downloading hysteria (${GO_ARCH})..."
      curl -fSL --max-time 120 "$url" -o "${BIN_DIR}/hysteria"
      chmod 755 "${BIN_DIR}/hysteria"
      log "Installed hysteria -> ${BIN_DIR}/hysteria"
      ;;
    *)
      warn "Unsupported install target: ${app} (expected: stash|kavita|tavern|xray|hy2)"
      return 1
      ;;
  esac
}

uninstall_app() {
  local app="$1"
  stop_svc "$app"
  case "$app" in
    stash)   rm -f "${BIN_DIR}/stash" ;;
    kavita)  rm -rf "${OPT_DIR}/kavita" ;;
    tavern)  rm -rf "${OPT_DIR}/SillyTavern" ;;
    xray)    rm -f "${BIN_DIR}/xray" ;;
    hy2)     rm -f "${BIN_DIR}/hysteria" ;;
    *)
      warn "Unsupported uninstall target: ${app}"
      return 1
      ;;
  esac
  log "Uninstalled ${app} (kept appdata/ and media/ intact)"
}

cmd_web_root() {
  local mode="${1:-}"
  case "$mode" in
    portal|tavern)
      local src="${APPDATA_DIR}/caddy/Caddyfile.${mode}"
      if [[ ! -f "$src" ]]; then
        warn "Template output missing: ${src}"
        return 1
      fi
      cp -f "$src" "${APPDATA_DIR}/caddy/Caddyfile"
      echo "$mode" > "${RUN_DIR}/web-root.mode"
      if is_running caddy && [[ -x "${BIN_DIR}/caddy" ]]; then
        "${BIN_DIR}/caddy" reload --config "${APPDATA_DIR}/caddy/Caddyfile" --adapter caddyfile
      fi
      log "Switched web-root to '${mode}'"
      ;;
    *)
      warn "Usage: $0 web-root <portal|tavern>"
      return 1
      ;;
  esac
}

cmd_status() {
  local mode="portal"
  [[ -f "${RUN_DIR}/web-root.mode" ]] && mode="$(cat "${RUN_DIR}/web-root.mode")"
  echo "=== Altare Native Status (web-root: ${mode}) ==="
  printf "%-10s %-10s %-10s %-8s\n" "SERVICE" "STATE" "PID" "RSS_MB"
  for svc in caddy tomato media xray hy2 stash kavita tavern; do
    if is_running "$svc"; then
      local pid rss_kb rss_mb
      pid="$(cat "$(pid_file "$svc")")"
      rss_kb="$(awk '/VmRSS:/ {print $2}' "/proc/${pid}/status" 2>/dev/null || echo 0)"
      rss_mb="$((rss_kb / 1024))"
      printf "%-10s %-10s %-10s %-8s\n" "$svc" "running" "$pid" "${rss_mb}M"
    else
      printf "%-10s %-10s %-10s %-8s\n" "$svc" "stopped" "-" "-"
    fi
  done
  echo "--- Memory ---"
  free -h 2>/dev/null || true
  echo "--- Disk (/) ---"
  df -h / 2>/dev/null || true
}

cmd_clean() {
  log "Truncating logs > 5MB..."
  for lf in "${LOG_DIR}"/*.log; do
    [[ -f "$lf" ]] && truncate_if_large "$lf"
  done
  log "Clearing stash cache and temp files..."
  rm -rf "${APPDATA_DIR}/stash/cache"/* /tmp/fr-home-* 2>/dev/null || true
  if [[ -d "${MEDIA_DIR}/downloads" ]]; then
    find "${MEDIA_DIR}/downloads" -type f -mmin "+${FILE_TTL_MINUTES}" -delete 2>/dev/null || true
  fi
  rm -rf "${HOME}/.cache/pip" "${HOME}/.npm/_cacache" 2>/dev/null || true
  if command -v apt-get >/dev/null 2>&1 && [[ "$(id -u)" -eq 0 ]]; then
    apt-get clean >/dev/null 2>&1 || true
    rm -rf /var/lib/apt/lists/* 2>/dev/null || true
  fi
  log "Clean complete."
}

case "${1:-}" in
  start-core)
    for s in $(core_services); do start_svc "$s"; done
    ;;
  stop-core)
    for s in $(core_services); do stop_svc "$s"; done
    ;;
  install)
    [[ -n "${2:-}" ]] || { warn "Usage: $0 install <stash|kavita|tavern|xray|hy2>"; exit 1; }
    install_app "$2"
    ;;
  uninstall)
    [[ -n "${2:-}" ]] || { warn "Usage: $0 uninstall <stash|kavita|tavern|xray|hy2>"; exit 1; }
    uninstall_app "$2"
    ;;
  on)
    [[ -n "${2:-}" ]] || { warn "Usage: $0 on <svc>"; exit 1; }
    start_svc "$2"
    ;;
  off)
    [[ -n "${2:-}" ]] || { warn "Usage: $0 off <svc>"; exit 1; }
    stop_svc "$2"
    ;;
  only)
    target="${2:-}"
    case "$target" in
      stash|kavita|tavern)
        for s in stash kavita tavern; do
          [[ "$s" != "$target" ]] && stop_svc "$s"
        done
        start_svc "$target"
        if [[ "$target" == "tavern" ]]; then
          echo "HINT: Access SillyTavern via SSH tunnel OR switch root with: ./ctl.sh web-root tavern"
        fi
        ;;
      *)
        warn "Usage: $0 only <stash|kavita|tavern>"
        exit 1
        ;;
    esac
    ;;
  sleep)
    for s in stash kavita tavern; do stop_svc "$s"; done
    log "Heavy on-demand apps stopped; core services kept running."
    ;;
  web-root)
    cmd_web_root "${2:-}"
    ;;
  status)
    cmd_status
    ;;
  logs)
    [[ -n "${2:-}" ]] || { warn "Usage: $0 logs <svc>"; exit 1; }
    lf="$(log_file "$2")"
    if [[ -f "$lf" ]]; then
      tail -n 60 "$lf"
    else
      warn "Log file not found: ${lf}"
      exit 1
    fi
    ;;
  clean)
    cmd_clean
    ;;
  *)
    echo "Usage: $0 {start-core|stop-core|install|uninstall|on|off|only|sleep|web-root|status|logs|clean}"
    exit 1
    ;;
esac
