#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help)
      echo "Usage: $0 [--yes|-y]"
      echo "Env vars: SERVER_HOST SSH_PORT PORT_WEB PORT_PROXY ADMIN_USER ADMIN_PASS ENABLE_PROXY ENABLE_HY2"
      exit 0
      ;;
  esac
done

BIN_DIR="${SCRIPT_DIR}/bin"
OPT_DIR="${SCRIPT_DIR}/opt"
RUN_DIR="${SCRIPT_DIR}/run"
LOG_DIR="${SCRIPT_DIR}/logs"
MEDIA_DIR="${SCRIPT_DIR}/media"
BACKUP_DIR="${SCRIPT_DIR}/backups"
APPDATA_DIR="${SCRIPT_DIR}/appdata"
TMPL_DIR="${SCRIPT_DIR}/templates"

# Defaults / env overrides
SERVER_HOST="${SERVER_HOST:-}"
SSH_PORT="${SSH_PORT:-22}"
PORT_WEB="${PORT_WEB:-24444}"
PORT_PROXY="${PORT_PROXY:-24443}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-}"
ENABLE_PROXY="${ENABLE_PROXY:-0}"
ENABLE_HY2="${ENABLE_HY2:-0}"

TOMATO_PORT="${TOMATO_PORT:-18423}"
MEDIA_PORT="${MEDIA_PORT:-8080}"
STASH_PORT="${STASH_PORT:-9999}"
KAVITA_PORT="${KAVITA_PORT:-5000}"
TAVERN_PORT="${TAVERN_PORT:-8000}"
REALITY_SNI="${REALITY_SNI:-gateway.icloud.com}"

FILE_TTL_MINUTES="${FILE_TTL_MINUTES:-30}"
MIN_FREE_MB="${MIN_FREE_MB:-1536}"
MAX_FILESIZE_MB="${MAX_FILESIZE_MB:-512}"
MAX_CONCURRENT_DOWNLOADS="${MAX_CONCURRENT_DOWNLOADS:-1}"

log() { echo "[install] $*"; }
warn() { echo "[install][WARN] $*" >&2; }

detect_arch() {
  local raw
  raw="$(uname -m)"
  case "$raw" in
    x86_64|amd64)
      GO_ARCH="amd64"
      NODE_ARCH="x64"
      XRAY_ARCH="64"
      ;;
    aarch64|arm64)
      GO_ARCH="arm64"
      NODE_ARCH="arm64"
      XRAY_ARCH="arm64-v8a"
      ;;
    *)
      warn "Unsupported architecture '${raw}', defaulting to amd64"
      GO_ARCH="amd64"
      NODE_ARCH="x64"
      XRAY_ARCH="64"
      ;;
  esac
}

prompt_val() {
  local var_name="$1" label="$2" default_val="$3"
  local cur="${!var_name:-}"
  if [[ -n "$cur" ]]; then
    return
  fi
  if [[ "$ASSUME_YES" -eq 1 ]] || [[ ! -t 0 ]]; then
    printf -v "$var_name" '%s' "$default_val"
    return
  fi
  local input=""
  read -r -p "${label} [${default_val}]: " input || true
  printf -v "$var_name" '%s' "${input:-$default_val}"
}

detect_public_ip() {
  local ip=""
  ip="$(curl -4fsS --max-time 3 https://ifconfig.me 2>/dev/null || true)"
  echo "${ip:-127.0.0.1}"
}

fetch_latest_tag() {
  local repo="$1"
  curl -fsSL --max-time 15 "https://api.github.com/repos/${repo}/releases/latest" \
    | python3 -c "import json,sys; print(json.load(sys.stdin).get('tag_name',''))" 2>/dev/null || true
}

install_apt_deps() {
  if ! command -v apt-get >/dev/null 2>&1; then
    warn "apt-get not available; skipping system package install"
    return
  fi
  local pkgs=(ca-certificates curl git openssl python3 python3-venv python3-pip unzip tar ffmpeg)
  local apt_cmd=()
  if [[ "$(id -u)" -eq 0 ]]; then
    apt_cmd=(env DEBIAN_FRONTEND=noninteractive apt-get)
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    apt_cmd=(sudo env DEBIAN_FRONTEND=noninteractive apt-get)
  else
    warn "Not root and no passwordless sudo; skipping apt-get install"
    return
  fi
  log "Installing minimal apt packages..."
  "${apt_cmd[@]}" update -y
  "${apt_cmd[@]}" install -y --no-install-recommends "${pkgs[@]}"
  "${apt_cmd[@]}" clean
  if [[ "$(id -u)" -eq 0 ]]; then
    rm -rf /var/lib/apt/lists/*
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    sudo rm -rf /var/lib/apt/lists/*
  fi
}

install_caddy() {
  if [[ -x "${BIN_DIR}/caddy" ]]; then
    log "caddy already installed at ${BIN_DIR}/caddy"
    return
  fi
  local tag ver url tmp
  tag="$(fetch_latest_tag "caddyserver/caddy")"
  ver="${tag#v}"
  if [[ -z "$ver" ]]; then
    warn "Could not resolve latest caddy release tag; skipping caddy download"
    return
  fi
  url="https://github.com/caddyserver/caddy/releases/download/v${ver}/caddy_${ver}_linux_${GO_ARCH}.tar.gz"
  tmp="$(mktemp -d /tmp/fr-home-caddy.XXXXXX)"
  log "Downloading caddy v${ver} (${GO_ARCH})..."
  if curl -fSL --max-time 120 "$url" -o "${tmp}/caddy.tar.gz"; then
    tar -xzf "${tmp}/caddy.tar.gz" -C "$tmp" caddy
    install -m 755 "${tmp}/caddy" "${BIN_DIR}/caddy"
  else
    warn "Failed to download caddy from ${url}"
  fi
  rm -rf "$tmp"
}

install_tomato() {
  if [[ -x "${BIN_DIR}/tomato-webui" ]]; then
    log "tomato-webui already installed at ${BIN_DIR}/tomato-webui"
    return
  fi
  local asset_url tmp bin_path
  asset_url="$(curl -fsSL --max-time 15 "https://api.github.com/repos/zhongbai2333/Tomato-Novel-Downloader/releases/latest" \
    | python3 -c "
import json, sys
arch = '${GO_ARCH}'
data = json.load(sys.stdin)
assets = data.get('assets', [])
cands = []
for a in assets:
    n = a.get('name', '').lower()
    if 'linux' not in n:
        continue
    if arch == 'amd64' and ('amd64' in n or 'x86_64' in n or 'x64' in n):
        cands.append(a['browser_download_url'])
    elif arch == 'arm64' and ('arm64' in n or 'aarch64' in n):
        cands.append(a['browser_download_url'])
if not cands:
    for a in assets:
        n = a.get('name', '').lower()
        if 'linux' in n:
            cands.append(a['browser_download_url'])
print(cands[0] if cands else '')
" 2>/dev/null || true)"

  if [[ -z "$asset_url" ]]; then
    warn "Could not locate matching Linux release asset for zhongbai2333/Tomato-Novel-Downloader; skipping tomato-webui"
    return
  fi

  tmp="$(mktemp -d /tmp/fr-home-tomato.XXXXXX)"
  log "Downloading tomato-webui from ${asset_url}..."
  if curl -fSL --max-time 120 "$asset_url" -o "${tmp}/asset"; then
    case "$asset_url" in
      *.tar.gz|*.tgz)
        tar -xzf "${tmp}/asset" -C "$tmp"
        ;;
      *.zip)
        unzip -qo "${tmp}/asset" -d "$tmp"
        ;;
      *)
        mv "${tmp}/asset" "${tmp}/tomato-webui"
        chmod +x "${tmp}/tomato-webui"
        ;;
    esac
    bin_path="$(find "$tmp" -maxdepth 3 -type f ! -name 'asset' ! -name '*.tar.gz' ! -name '*.zip' ! -name '*.txt' ! -name '*.md' | head -n 1 || true)"
    if [[ -n "$bin_path" ]]; then
      install -m 755 "$bin_path" "${BIN_DIR}/tomato-webui"
    else
      warn "Release archive did not contain an executable binary; skipping tomato-webui"
    fi
  else
    warn "Failed to download tomato-webui; skipping"
  fi
  rm -rf "$tmp"
}

install_xray() {
  if [[ -x "${BIN_DIR}/xray" ]]; then
    log "xray already installed at ${BIN_DIR}/xray"
    return
  fi
  local tag url tmp
  tag="$(fetch_latest_tag "XTLS/Xray-core")"
  if [[ -z "$tag" ]]; then
    warn "Could not resolve latest Xray-core tag; skipping xray"
    return
  fi
  url="https://github.com/XTLS/Xray-core/releases/download/${tag}/Xray-linux-${XRAY_ARCH}.zip"
  tmp="$(mktemp -d /tmp/fr-home-xray.XXXXXX)"
  log "Downloading xray ${tag} (${XRAY_ARCH})..."
  if curl -fSL --max-time 120 "$url" -o "${tmp}/xray.zip"; then
    unzip -qo "${tmp}/xray.zip" -d "$tmp"
    install -m 755 "${tmp}/xray" "${BIN_DIR}/xray"
  else
    warn "Failed to download xray from ${url}"
  fi
  rm -rf "$tmp"
}

install_hysteria() {
  if [[ -x "${BIN_DIR}/hysteria" ]]; then
    log "hysteria already installed at ${BIN_DIR}/hysteria"
    return
  fi
  local url
  url="https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${GO_ARCH}"
  log "Downloading hysteria (${GO_ARCH})..."
  if curl -fSL --max-time 120 "$url" -o "${BIN_DIR}/hysteria"; then
    chmod 755 "${BIN_DIR}/hysteria"
  else
    warn "Failed to download hysteria from ${url}"
    rm -f "${BIN_DIR}/hysteria"
  fi
}

setup_media_hub() {
  if [[ ! -d "${SCRIPT_DIR}/media-hub-lite/.git" ]]; then
    log "Shallow-cloning media-hub-lite..."
    git clone --depth 1 https://github.com/limuyo/media-hub-lite.git "${SCRIPT_DIR}/media-hub-lite"
  else
    log "media-hub-lite already present"
  fi

  if [[ ! -x "${SCRIPT_DIR}/venv-media/bin/python" ]]; then
    log "Creating lean Python venv ./venv-media..."
    python3 -m venv "${SCRIPT_DIR}/venv-media"
  fi
  if [[ -f "${SCRIPT_DIR}/media-hub-lite/backend/requirements.txt" ]]; then
    log "Installing media-hub-lite backend requirements (--no-cache-dir)..."
    "${SCRIPT_DIR}/venv-media/bin/pip" install --no-cache-dir -r "${SCRIPT_DIR}/media-hub-lite/backend/requirements.txt"
  else
    warn "media-hub-lite/backend/requirements.txt not found; skipping pip install"
  fi
}

generate_secrets() {
  TOMATO_WEB_PASSWORD="${TOMATO_WEB_PASSWORD:-$(openssl rand -base64 16 | tr -d '=+/' | cut -c1-16)}"
  CADDY_PASS_HASH=""
  if [[ -x "${BIN_DIR}/caddy" ]]; then
    CADDY_PASS_HASH="$("${BIN_DIR}/caddy" hash-password --plaintext "$ADMIN_PASS" 2>/dev/null || true)"
  fi
  if [[ -z "$CADDY_PASS_HASH" ]]; then
    warn "Could not generate Caddy bcrypt hash automatically"
  fi

  XRAY_UUID=""
  XRAY_PRIVKEY=""
  XRAY_PUBKEY=""
  XRAY_SHORTID=""
  if [[ "$ENABLE_PROXY" == "1" ]] && [[ -x "${BIN_DIR}/xray" ]]; then
    XRAY_UUID="$("${BIN_DIR}/xray" uuid)"
    local kp
    kp="$("${BIN_DIR}/xray" x25519)"
    XRAY_PRIVKEY="$(echo "$kp" | awk -F': ' '/Private/ {print $2; exit}')"
    XRAY_PUBKEY="$(echo "$kp" | awk -F': ' '/Public|Password/ {print $2; exit}')"
    XRAY_SHORTID="$(openssl rand -hex 8)"
  fi

  HY2_PASS=""
  HY2_PIN=""
  if [[ "$ENABLE_HY2" == "1" ]]; then
    HY2_PASS="$(openssl rand -base64 18 | tr -d '=+/' | cut -c1-20)"
    mkdir -p "${APPDATA_DIR}/hysteria/certs"
    if [[ ! -f "${APPDATA_DIR}/hysteria/certs/server.crt" ]]; then
      openssl req -x509 -nodes -days 3650 \
        -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "${APPDATA_DIR}/hysteria/certs/server.key" \
        -out "${APPDATA_DIR}/hysteria/certs/server.crt" \
        -subj "/CN=${SERVER_HOST}" >/dev/null 2>&1
      chmod 600 "${APPDATA_DIR}/hysteria/certs/server.key"
    fi
    HY2_PIN="$(openssl x509 -in "${APPDATA_DIR}/hysteria/certs/server.crt" -noout -fingerprint -sha256 | cut -d= -f2)"
  fi
}

write_env() {
  umask 077
  cat > "${SCRIPT_DIR}/.env" <<EOF
SERVER_HOST=${SERVER_HOST}
SSH_PORT=${SSH_PORT}
PORT_WEB=${PORT_WEB}
PORT_PROXY=${PORT_PROXY}
ADMIN_USER=${ADMIN_USER}
ADMIN_PASS=${ADMIN_PASS}
CADDY_PASS_HASH='${CADDY_PASS_HASH}'
TOMATO_WEB_PASSWORD=${TOMATO_WEB_PASSWORD}
ENABLE_PROXY=${ENABLE_PROXY}
ENABLE_HY2=${ENABLE_HY2}
TOMATO_PORT=${TOMATO_PORT}
MEDIA_PORT=${MEDIA_PORT}
STASH_PORT=${STASH_PORT}
KAVITA_PORT=${KAVITA_PORT}
TAVERN_PORT=${TAVERN_PORT}
REALITY_SNI=${REALITY_SNI}
XRAY_UUID=${XRAY_UUID}
XRAY_PRIVKEY=${XRAY_PRIVKEY}
XRAY_PUBKEY=${XRAY_PUBKEY}
XRAY_SHORTID=${XRAY_SHORTID}
HY2_PASS=${HY2_PASS}
HY2_PIN=${HY2_PIN}
FILE_TTL_MINUTES=${FILE_TTL_MINUTES}
MIN_FREE_MB=${MIN_FREE_MB}
MAX_FILESIZE_MB=${MAX_FILESIZE_MB}
MAX_CONCURRENT_DOWNLOADS=${MAX_CONCURRENT_DOWNLOADS}
EOF
  chmod 600 "${SCRIPT_DIR}/.env"
  log "Wrote .env (chmod 600)"
}

render_templates() {
  if [[ ! -d "$TMPL_DIR" ]]; then
    warn "templates/ directory not found; skipping template rendering"
    return
  fi

  APP_DIR="$SCRIPT_DIR" \
  SERVER_HOST="$SERVER_HOST" \
  SSH_PORT="$SSH_PORT" \
  PORT_WEB="$PORT_WEB" \
  PORT_PROXY="$PORT_PROXY" \
  ADMIN_USER="$ADMIN_USER" \
  CADDY_PASS_HASH="$CADDY_PASS_HASH" \
  TOMATO_WEB_PASSWORD="$TOMATO_WEB_PASSWORD" \
  TOMATO_PORT="$TOMATO_PORT" \
  MEDIA_PORT="$MEDIA_PORT" \
  STASH_PORT="$STASH_PORT" \
  KAVITA_PORT="$KAVITA_PORT" \
  TAVERN_PORT="$TAVERN_PORT" \
  REALITY_SNI="$REALITY_SNI" \
  XRAY_UUID="$XRAY_UUID" \
  XRAY_PRIVKEY="$XRAY_PRIVKEY" \
  XRAY_PUBKEY="$XRAY_PUBKEY" \
  XRAY_SHORTID="$XRAY_SHORTID" \
  HY2_PASS="$HY2_PASS" \
  HY2_PIN="$HY2_PIN" \
  python3 - << 'PY'
import os
from pathlib import Path

app_dir = Path(os.environ["APP_DIR"])
tmpl_dir = app_dir / "templates"

repls = {
    "__APP_DIR__": os.environ["APP_DIR"],
    "__SERVER_HOST__": os.environ["SERVER_HOST"],
    "__SSH_PORT__": os.environ["SSH_PORT"],
    "__PORT_WEB__": os.environ["PORT_WEB"],
    "__PORT_PROXY__": os.environ["PORT_PROXY"],
    "__ADMIN_USER__": os.environ["ADMIN_USER"],
    "__CADDY_PASS_HASH__": os.environ["CADDY_PASS_HASH"],
    "__TOMATO_WEB_PASSWORD__": os.environ["TOMATO_WEB_PASSWORD"],
    "__TOMATO_PORT__": os.environ["TOMATO_PORT"],
    "__MEDIA_PORT__": os.environ["MEDIA_PORT"],
    "__STASH_PORT__": os.environ["STASH_PORT"],
    "__KAVITA_PORT__": os.environ["KAVITA_PORT"],
    "__TAVERN_PORT__": os.environ["TAVERN_PORT"],
    "__REALITY_SNI__": os.environ["REALITY_SNI"],
    "__XRAY_UUID__": os.environ["XRAY_UUID"],
    "__XRAY_PRIVKEY__": os.environ["XRAY_PRIVKEY"],
    "__XRAY_PUBKEY__": os.environ["XRAY_PUBKEY"],
    "__XRAY_SHORTID__": os.environ["XRAY_SHORTID"],
    "__HY2_PASS__": os.environ["HY2_PASS"],
    "__HY2_PIN__": os.environ["HY2_PIN"],
}

mapping = {
    "Caddyfile.portal.tmpl": "appdata/caddy/Caddyfile.portal",
    "Caddyfile.tavern.tmpl": "appdata/caddy/Caddyfile.tavern",
    "portal-index.html.tmpl": "appdata/portal/index.html",
    "xray-config.json.tmpl": "appdata/xray/config.json",
    "hysteria.yaml.tmpl": "appdata/hy2/config.yaml",
    "stash-config.yml.tmpl": "appdata/stash/config.yml",
    "sillytavern-config.yaml.tmpl": "appdata/tavern/config.yaml",
}

for tmpl in sorted(tmpl_dir.glob("*.tmpl")):
    rel_out = mapping.get(tmpl.name, f"appdata/rendered/{tmpl.stem}")
    out_path = app_dir / rel_out
    out_path.parent.mkdir(parents=True, exist_ok=True)
    text = tmpl.read_text(encoding="utf-8")
    for k, v in repls.items():
        text = text.replace(k, v)
    out_path.write_text(text, encoding="utf-8")
    print(f"[install] Rendered {tmpl.name} -> {rel_out}")
PY

  if [[ -f "${TMPL_DIR}/sillytavern-config.yaml" ]]; then
    mkdir -p "${APPDATA_DIR}/tavern"
    cp -f "${TMPL_DIR}/sillytavern-config.yaml" "${APPDATA_DIR}/tavern/config.yaml"
    log "Copied sillytavern-config.yaml -> appdata/tavern/config.yaml"
  fi

  if [[ -f "${APPDATA_DIR}/caddy/Caddyfile.portal" ]]; then
    cp -f "${APPDATA_DIR}/caddy/Caddyfile.portal" "${APPDATA_DIR}/caddy/Caddyfile"
    echo "portal" > "${RUN_DIR}/web-root.mode"
  fi
}

main() {
  detect_arch
  mkdir -p "$BIN_DIR" "$OPT_DIR" "$RUN_DIR" "$LOG_DIR" "$MEDIA_DIR" "$BACKUP_DIR" \
    "$APPDATA_DIR"/{caddy,tomato,media,stash,kavita,tavern,xray,hy2,portal}

  local default_host
  default_host="$(detect_public_ip)"
  prompt_val SERVER_HOST "Server host/IP" "$default_host"
  prompt_val SSH_PORT "SSH port" "$SSH_PORT"
  prompt_val PORT_WEB "Web portal port (Caddy)" "$PORT_WEB"
  prompt_val PORT_PROXY "Proxy port (Xray/Hy2)" "$PORT_PROXY"
  prompt_val ADMIN_USER "Admin username" "$ADMIN_USER"
  if [[ -z "$ADMIN_PASS" ]]; then
    local gen_pass
    gen_pass="$(openssl rand -base64 16 | tr -d '=+/' | cut -c1-16)"
    prompt_val ADMIN_PASS "Admin password" "$gen_pass"
  fi

  install_apt_deps
  install_caddy
  install_tomato
  [[ "$ENABLE_PROXY" == "1" ]] && install_xray
  [[ "$ENABLE_HY2" == "1" ]] && install_hysteria
  setup_media_hub
  generate_secrets
  write_env
  render_templates

  if [[ -x "${SCRIPT_DIR}/ctl.sh" ]]; then
    log "Starting Always-On Core services..."
    "${SCRIPT_DIR}/ctl.sh" start-core || warn "start-core returned non-zero; inspect ./ctl.sh status"
  fi

  cat <<EOF

=== Altare Native Install Summary ===
Portal URL:     http://${SERVER_HOST}:${PORT_WEB}/
Admin User:     ${ADMIN_USER}
Admin Pass:     ${ADMIN_PASS}
Tomato Pass:    ${TOMATO_WEB_PASSWORD}
SillyTavern SSH Tunnel:
  ssh -N -L ${TAVERN_PORT}:127.0.0.1:${TAVERN_PORT} -p ${SSH_PORT} root@${SERVER_HOST}

./ctl.sh cheat sheet:
  ./ctl.sh status                 # Show PIDs, RSS MB, RAM, Disk, web-root mode
  ./ctl.sh start-core | stop-core # Manage Always-On Core services
  ./ctl.sh install <stash|kavita|tavern|xray|hy2>
  ./ctl.sh on <svc> | off <svc>   # Start/stop individual service
  ./ctl.sh only <stash|kavita|tavern>
  ./ctl.sh sleep                  # Stop heavy on-demand apps, keep core running
  ./ctl.sh web-root <portal|tavern>
  ./ctl.sh logs <svc>             # Tail last 60 lines
  ./ctl.sh clean                  # Truncate logs >5MB and clear caches
EOF

  if [[ "$ENABLE_PROXY" == "1" ]] && [[ -n "$XRAY_UUID" ]]; then
    local uri="vless://${XRAY_UUID}@${SERVER_HOST}:${PORT_PROXY}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=safari&pbk=${XRAY_PUBKEY}&sid=${XRAY_SHORTID}&type=tcp#Altare-REALITY"
    cat <<EOF

v2rayNG REALITY URI:
  ${uri}
NOTE: Check Altare Free Sandbox ToS before running proxy/tunnel traffic.
EOF
  fi
}

main "$@"
