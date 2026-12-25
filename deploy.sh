#!/usr/bin/env bash
set -euo pipefail

# fr-home-aio ultra-fast one-click deployment script (Debian 13 / trixie)
# Supports --yes for zero-prompt non-interactive execution (e.g. MuseAI).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

NON_INTERACTIVE=0
for arg in "$@"; do
  case "$arg" in
    -y|--yes) NON_INTERACTIVE=1 ;;
    -h|--help)
      echo "Usage: $0 [--yes]"
      echo "Env vars: SERVER_HOST, SERVER_IPV6, PORT_PROXY, PORT_WEB, PORT_DL, PORT_ST, PORT_ASMR, ADMIN_USER, ADMIN_PASS, ENABLE_KIKOERU"
      exit 0
      ;;
  esac
done

log() { printf '\033[1;34m[deploy]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2; }

SUDO=""
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    warn "Not running as root and sudo is unavailable; privileged steps may fail."
  fi
fi

# ---------------------------------------------------------------------------
# 1. Load defaults & optional interactive prompts
# ---------------------------------------------------------------------------
SERVER_HOST="${SERVER_HOST:-}"
SERVER_IPV6="${SERVER_IPV6:-}"
PORT_PROXY="${PORT_PROXY:-24443}"
PORT_WEB="${PORT_WEB:-24444}"
PORT_DL="${PORT_DL:-24445}"
PORT_ST="${PORT_ST:-24446}"
PORT_ASMR="${PORT_ASMR:-24447}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-}"
ENABLE_KIKOERU="${ENABLE_KIKOERU:-0}"
TZ="${TZ:-Europe/Paris}"
PUID="${PUID:-1000}"
PGID="${PGID:-1000}"

if [[ -z "$SERVER_HOST" ]]; then
  SERVER_HOST="$(curl -4fsS --max-time 4 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}' || echo "127.0.0.1")"
fi
if [[ -z "$SERVER_IPV6" ]]; then
  SERVER_IPV6="$(curl -6fsS --max-time 4 https://api6.ipify.org 2>/dev/null || true)"
fi

prompt_default() {
  local var_name="$1" label="$2" current="$3"
  if [[ "$NON_INTERACTIVE" -eq 1 ]]; then
    return
  fi
  local input=""
  read -r -p "${label} [${current}]: " input || true
  if [[ -n "$input" ]]; then
    printf -v "$var_name" '%s' "$input"
  fi
}

prompt_default SERVER_HOST "Server IPv4 / Domain (SERVER_HOST)" "$SERVER_HOST"
prompt_default SERVER_IPV6 "Server IPv6 (optional, SERVER_IPV6)" "$SERVER_IPV6"
prompt_default PORT_PROXY "Proxy Port TCP+UDP (PORT_PROXY)" "$PORT_PROXY"
prompt_default PORT_WEB "Web Caddy Port (PORT_WEB)" "$PORT_WEB"
prompt_default PORT_DL "Downloader Port (PORT_DL)" "$PORT_DL"
prompt_default PORT_ST "SillyTavern Port (PORT_ST)" "$PORT_ST"
prompt_default PORT_ASMR "Kikoeru / ASMR Port (PORT_ASMR)" "$PORT_ASMR"
prompt_default ADMIN_USER "Admin Username (ADMIN_USER)" "$ADMIN_USER"
prompt_default ENABLE_KIKOERU "Enable Kikoeru (0/1)" "$ENABLE_KIKOERU"

if [[ -z "$ADMIN_PASS" ]]; then
  if [[ "$NON_INTERACTIVE" -eq 1 ]]; then
    ADMIN_PASS="$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)"
    log "Generated random ADMIN_PASS (printed in final summary)."
  else
    read -r -s -p "Admin Password (blank to auto-generate): " ADMIN_PASS || true
    echo
    if [[ -z "$ADMIN_PASS" ]]; then
      ADMIN_PASS="$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 2. Install Docker CE via Debian 13 (trixie) DEB822 only if missing
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1; then
  log "Docker already installed ($(docker --version | head -n1)); skipping install."
else
  log "Installing Docker CE (Debian 13 trixie DEB822)..."
  $SUDO apt-get update -qq
  $SUDO apt-get install -y -qq ca-certificates curl git openssl python3 >/dev/null
  $SUDO install -m 0755 -d /etc/apt/keyrings
  $SUDO curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  $SUDO chmod a+r /etc/apt/keyrings/docker.asc

  CODENAME="trixie"
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    CODENAME="${VERSION_CODENAME:-trixie}"
  fi
  ARCH="$(dpkg --print-architecture)"
  $SUDO tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: ${CODENAME}
Components: stable
Architectures: ${ARCH}
Signed-By: /etc/apt/keyrings/docker.asc
EOF

  $SUDO apt-get update -qq
  $SUDO apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
  log "Docker CE installed."
fi

# ---------------------------------------------------------------------------
# 3. Apply sysctl tuning (BBR + fq, 16MB buffers, bindv6only=0)
# ---------------------------------------------------------------------------
if [[ -f "templates/sysctl-proxy.conf" ]]; then
  log "Applying templates/sysctl-proxy.conf ..."
  $SUDO cp -f "templates/sysctl-proxy.conf" /etc/sysctl.d/99-fr-home-aio-proxy.conf
  $SUDO sysctl --system >/dev/null 2>&1 || $SUDO sysctl -p /etc/sysctl.d/99-fr-home-aio-proxy.conf >/dev/null 2>&1 || warn "sysctl apply reported warnings (container/LXC host may restrict some keys)."
fi

# ---------------------------------------------------------------------------
# 4. Create directories & shallow-clone media-hub-lite
# ---------------------------------------------------------------------------
mkdir -p \
  appdata/caddy \
  appdata/xray \
  appdata/hysteria/certs \
  appdata/homepage \
  appdata/kavita \
  appdata/lanraragi \
  appdata/stash/config \
  appdata/sillytavern/config \
  appdata/tomato \
  appdata/media-hub/secrets \
  appdata/kikoeru \
  media/downloads \
  backups

if [[ ! -d "media-hub-lite/.git" ]]; then
  log "Shallow-cloning media-hub-lite ..."
  git clone --depth 1 https://github.com/limuyo/media-hub-lite.git ./media-hub-lite
else
  log "media-hub-lite already present; skipping clone."
fi

if [[ -f "media-hub-lite/config.tomato.example.yml" && ! -f "appdata/tomato/config.yml" ]]; then
  cp "media-hub-lite/config.tomato.example.yml" "appdata/tomato/config.yml"
  log "Copied config.tomato.example.yml -> ./appdata/tomato/config.yml"
fi

# ---------------------------------------------------------------------------
# 5. Parallel image pre-pull + parallel secret / cert / key generation
# ---------------------------------------------------------------------------
TMP_GEN="$(mktemp -d)"
trap 'rm -rf "$TMP_GEN"' EXIT

log "Starting parallel docker compose pull + secret/cert generation..."

# Job A: Parallel image pre-pull
(
  DOCKER_BUILDKIT=1 docker compose pull --ignore-pull-failures >/tmp/fr-home-aio-pull.log 2>&1 || true
) &
PID_PULL=$!

# Job B: Caddy bcrypt hash
(
  if HASH="$(docker run --rm caddy:2-alpine caddy hash-password --plaintext "$ADMIN_PASS" 2>/dev/null | tail -n1)" && [[ -n "$HASH" ]]; then
    printf '%s' "$HASH" > "${TMP_GEN}/caddy_hash"
  else
    echo "" > "${TMP_GEN}/caddy_hash"
  fi
) &
PID_CADDY=$!

# Job C: Xray UUID + x25519 keypair + ShortID
(
  XRAY_UUID="$(docker run --rm ghcr.io/xtls/xray-core:latest uuid 2>/dev/null | tr -d '[:space:]' || true)"
  if [[ -z "$XRAY_UUID" ]]; then
    XRAY_UUID="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || python3 -c 'import uuid; print(uuid.uuid4())')"
  fi
  X25519_OUT="$(docker run --rm ghcr.io/xtls/xray-core:latest x25519 2>/dev/null || true)"
  XRAY_PRIVKEY="$(printf '%s\n' "$X25519_OUT" | awk -F':' '/^Private ?[Kk]ey/ {gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); print $2; exit}')"
  # Xray >=25 outputs "Password" instead of "Public key"
  XRAY_PUBKEY="$(printf '%s\n' "$X25519_OUT" | awk -F':' '/^(Public ?[Kk]ey|Password)/ {gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); print $2; exit}')"
  XRAY_SHORTID="$(openssl rand -hex 8)"
  printf '%s' "$XRAY_UUID" > "${TMP_GEN}/xray_uuid"
  printf '%s' "$XRAY_PRIVKEY" > "${TMP_GEN}/xray_privkey"
  printf '%s' "$XRAY_PUBKEY" > "${TMP_GEN}/xray_pubkey"
  printf '%s' "$XRAY_SHORTID" > "${TMP_GEN}/xray_shortid"
) &
PID_XRAY=$!

# Job D: Hysteria2 password + prime256v1 self-signed cert + pinSHA256
(
  CERT_PATH="appdata/hysteria/certs/server.crt"
  KEY_PATH="appdata/hysteria/certs/server.key"
  if [[ ! -f "$CERT_PATH" || ! -f "$KEY_PATH" ]]; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$KEY_PATH" 2>/dev/null
    openssl req -new -x509 -days 3650 -key "$KEY_PATH" -out "$CERT_PATH" \
      -subj "/CN=gateway.icloud.com" \
      -addext "subjectAltName=DNS:gateway.icloud.com" 2>/dev/null
    chmod 600 "$KEY_PATH"
    chmod 644 "$CERT_PATH"
  fi
  HY2_PIN="$(openssl x509 -in "$CERT_PATH" -noout -fingerprint -sha256 | sed -E 's/^[^=]+=//' | tr -d '[:space:]')"
  HY2_PASS="$(openssl rand -hex 16)"
  printf '%s' "$HY2_PIN" > "${TMP_GEN}/hy2_pin"
  printf '%s' "$HY2_PASS" > "${TMP_GEN}/hy2_pass"
) &
PID_HY2=$!

wait "$PID_CADDY" "$PID_XRAY" "$PID_HY2" "$PID_PULL"

CADDY_PASS_HASH="$(cat "${TMP_GEN}/caddy_hash")"
XRAY_UUID="$(cat "${TMP_GEN}/xray_uuid")"
XRAY_PRIVKEY="$(cat "${TMP_GEN}/xray_privkey")"
XRAY_PUBKEY="$(cat "${TMP_GEN}/xray_pubkey")"
XRAY_SHORTID="$(cat "${TMP_GEN}/xray_shortid")"
HY2_PIN="$(cat "${TMP_GEN}/hy2_pin")"
HY2_PASS="$(cat "${TMP_GEN}/hy2_pass")"

# Retry Caddy hash once sequentially if parallel run raced before image pull
if [[ -z "$CADDY_PASS_HASH" ]]; then
  CADDY_PASS_HASH="$(docker run --rm caddy:2-alpine caddy hash-password --plaintext "$ADMIN_PASS" | tail -n1)"
fi

if [[ -z "$XRAY_PRIVKEY" || -z "$XRAY_PUBKEY" ]]; then
  warn "Xray x25519 key generation returned empty fields; retrying once..."
  X25519_OUT="$(docker run --rm ghcr.io/xtls/xray-core:latest x25519)"
  XRAY_PRIVKEY="$(printf '%s\n' "$X25519_OUT" | awk -F':' '/^Private ?[Kk]ey/ {gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); print $2; exit}')"
  XRAY_PUBKEY="$(printf '%s\n' "$X25519_OUT" | awk -F':' '/^(Public ?[Kk]ey|Password)/ {gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); print $2; exit}')"
fi

CADDY_PASS_HASH_ESCAPED="${CADDY_PASS_HASH//\$/\$\$}"

# ---------------------------------------------------------------------------
# 6. Write .env (chmod 600) with escaped bcrypt $ -> $$
# ---------------------------------------------------------------------------
cat > .env <<EOF
SERVER_HOST=${SERVER_HOST}
SERVER_IPV6=${SERVER_IPV6}
TZ=${TZ}
PUID=${PUID}
PGID=${PGID}
PORT_PROXY=${PORT_PROXY}
PORT_WEB=${PORT_WEB}
PORT_DL=${PORT_DL}
PORT_ST=${PORT_ST}
PORT_ASMR=${PORT_ASMR}
ADMIN_USER=${ADMIN_USER}
ADMIN_PASS=${ADMIN_PASS}
CADDY_USER="${ADMIN_USER}"
CADDY_PASS_HASH=${CADDY_PASS_HASH_ESCAPED}
TOMATO_WEB_PASSWORD="${ADMIN_PASS}"
ENABLE_KIKOERU=${ENABLE_KIKOERU}
XRAY_UUID=${XRAY_UUID}
XRAY_PRIVKEY=${XRAY_PRIVKEY}
XRAY_PUBKEY=${XRAY_PUBKEY}
XRAY_SHORTID=${XRAY_SHORTID}
HY2_PASS=${HY2_PASS}
HY2_PIN=${HY2_PIN}
EOF
chmod 600 .env
log "Wrote .env (chmod 600)."

# ---------------------------------------------------------------------------
# 7. Safely render templates/*.tmpl (Python replacement avoids sed $ / issues)
# ---------------------------------------------------------------------------
export SERVER_HOST SERVER_IPV6 PORT_PROXY PORT_WEB PORT_DL PORT_ST PORT_ASMR
export ADMIN_USER ADMIN_PASS CADDY_PASS_HASH ENABLE_KIKOERU
export XRAY_UUID XRAY_PRIVKEY XRAY_PUBKEY XRAY_SHORTID HY2_PASS HY2_PIN

python3 - << 'PYEOF'
import os
from pathlib import Path

mappings = [
    ("templates/xray-config.json.tmpl", "appdata/xray/config.json"),
    ("templates/hysteria.yaml.tmpl", "appdata/hysteria/hysteria.yaml"),
    ("templates/Caddyfile.tmpl", "appdata/caddy/Caddyfile"),
    ("templates/homepage-services.yaml.tmpl", "appdata/homepage/services.yaml"),
    ("templates/stash-config.yml.tmpl", "appdata/stash/config/config.yml"),
]

tokens = {
    "__SERVER_HOST__": os.environ.get("SERVER_HOST", ""),
    "__SERVER_IPV6__": os.environ.get("SERVER_IPV6", ""),
    "__PORT_PROXY__": os.environ.get("PORT_PROXY", "24443"),
    "__PORT_WEB__": os.environ.get("PORT_WEB", "24444"),
    "__PORT_DL__": os.environ.get("PORT_DL", "24445"),
    "__PORT_ST__": os.environ.get("PORT_ST", "24446"),
    "__PORT_ASMR__": os.environ.get("PORT_ASMR", "24447"),
    "__ADMIN_USER__": os.environ.get("ADMIN_USER", "admin"),
    "__ADMIN_PASS__": os.environ.get("ADMIN_PASS", ""),
    "__CADDY_PASS_HASH__": os.environ.get("CADDY_PASS_HASH", ""),
    "__ENABLE_KIKOERU__": os.environ.get("ENABLE_KIKOERU", "0"),
    "__XRAY_UUID__": os.environ.get("XRAY_UUID", ""),
    "__XRAY_PRIVKEY__": os.environ.get("XRAY_PRIVKEY", ""),
    "__XRAY_PUBKEY__": os.environ.get("XRAY_PUBKEY", ""),
    "__XRAY_SHORTID__": os.environ.get("XRAY_SHORTID", ""),
    "__HY2_PASS__": os.environ.get("HY2_PASS", ""),
    "__HY2_PIN__": os.environ.get("HY2_PIN", ""),
}

for src_s, dst_s in mappings:
    src = Path(src_s)
    if not src.exists():
        continue
    dst = Path(dst_s)
    dst.parent.mkdir(parents=True, exist_ok=True)
    text = src.read_text(encoding="utf-8")
    for k, v in tokens.items():
        text = text.replace(k, v)
    dst.write_text(text, encoding="utf-8")
    print(f"[render] {src} -> {dst}")
PYEOF

if [[ -f "templates/sillytavern-config.yaml" && ! -f "appdata/sillytavern/config/config.yaml" ]]; then
  cp "templates/sillytavern-config.yaml" "appdata/sillytavern/config/config.yaml"
  log "Copied templates/sillytavern-config.yaml -> ./appdata/sillytavern/config/config.yaml"
fi

if [[ -f "templates/lrr.conf" && ! -f "appdata/lanraragi/lrr.conf" ]]; then
  cp "templates/lrr.conf" "appdata/lanraragi/lrr.conf"
  log "Copied templates/lrr.conf -> ./appdata/lanraragi/lrr.conf"
fi

# Ownership for non-root downloaders / media-hub secrets
$SUDO chown -R 1000:1000 ./media/downloads ./appdata/media-hub/secrets 2>/dev/null || warn "Could not chown 1000:1000 on downloads/secrets."

# ---------------------------------------------------------------------------
# 8. Start containers
# ---------------------------------------------------------------------------
COMPOSE_ARGS=()
if [[ "$ENABLE_KIKOERU" == "1" ]]; then
  COMPOSE_ARGS+=(--profile kikoeru)
fi

log "Starting stack with DOCKER_BUILDKIT=1 docker compose ${COMPOSE_ARGS[*]:-} up -d --build ..."
DOCKER_BUILDKIT=1 docker compose "${COMPOSE_ARGS[@]}" up -d --build

# ---------------------------------------------------------------------------
# 9. Wait up to 20s for Kavita appsettings.json & patch BaseUrl
# ---------------------------------------------------------------------------
KAVITA_CFG="appdata/kavita/appsettings.json"
for _ in $(seq 1 20); do
  if [[ -f "$KAVITA_CFG" ]]; then
    break
  fi
  sleep 1
done

if [[ -f "$KAVITA_CFG" ]]; then
  PATCHED="$(python3 - "$KAVITA_CFG" << 'PYEOF'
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
  if [[ "$PATCHED" == "patched" ]]; then
    log "Patched Kavita BaseUrl to /kavita/; restarting kavita..."
    docker compose restart kavita >/dev/null 2>&1 || true
  fi
else
  warn "Kavita appsettings.json did not appear within 20s; skipping BaseUrl patch."
fi

# ---------------------------------------------------------------------------
# 10. Install weekly Sunday 4am cron for backup.sh
# ---------------------------------------------------------------------------
chmod +x "${SCRIPT_DIR}/backup.sh"
CRON_LINE="0 4 * * 0 cd ${SCRIPT_DIR} && ./backup.sh >> ${SCRIPT_DIR}/backups/cron.log 2>&1"
if command -v crontab >/dev/null 2>&1; then
  (crontab -l 2>/dev/null | grep -Fv "${SCRIPT_DIR}/backup.sh" || true; echo "$CRON_LINE") | crontab -
  log "Installed weekly Sunday 04:00 backup cron."
else
  warn "crontab not found; skipping cron setup."
fi

# ---------------------------------------------------------------------------
# 11. Summary & v2rayNG URIs
# ---------------------------------------------------------------------------
V6_HOST="${SERVER_IPV6:-}"
V6_BRACKET=""
if [[ -n "$V6_HOST" ]]; then
  V6_BRACKET="[${V6_HOST}]"
fi

REALITY_V4="vless://${XRAY_UUID}@${SERVER_HOST}:${PORT_PROXY}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=gateway.icloud.com&fp=safari&pbk=${XRAY_PUBKEY}&sid=${XRAY_SHORTID}&type=tcp#FR-REALITY-v4"
HY2_V4="hysteria2://${HY2_PASS}@${SERVER_HOST}:${PORT_PROXY}/?sni=gateway.icloud.com&insecure=1&pinSHA256=${HY2_PIN}#FR-Hy2-v4"

cat <<EOF

========================================================================
 fr-home-aio Deployment Complete
========================================================================
 Web Portal (Caddy):   https://${SERVER_HOST}:${PORT_WEB}/
 Kavita:               https://${SERVER_HOST}:${PORT_WEB}/kavita/
 LANraragi:            https://${SERVER_HOST}:${PORT_WEB}/lrr/
 Stash:                https://${SERVER_HOST}:${PORT_WEB}/stash/
 Downloader:           https://${SERVER_HOST}:${PORT_DL}/
 SillyTavern:          https://${SERVER_HOST}:${PORT_ST}/
 Kikoeru (ASMR):       https://${SERVER_HOST}:${PORT_ASMR}/  (ENABLE_KIKOERU=${ENABLE_KIKOERU})

 Admin Credentials:    ${ADMIN_USER} / ${ADMIN_PASS}
 .env permissions:     600 (keep secret)

 v2rayNG / Clash Meta / Nekobox Import URIs:
 ----------------------------------------------------------------------
 FR-REALITY-v4:
 ${REALITY_V4}
EOF

if [[ -n "$V6_BRACKET" ]]; then
  REALITY_V6="vless://${XRAY_UUID}@${V6_BRACKET}:${PORT_PROXY}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=gateway.icloud.com&fp=safari&pbk=${XRAY_PUBKEY}&sid=${XRAY_SHORTID}&type=tcp#FR-REALITY-v6"
  HY2_V6="hysteria2://${HY2_PASS}@${V6_BRACKET}:${PORT_PROXY}/?sni=gateway.icloud.com&insecure=1&pinSHA256=${HY2_PIN}#FR-Hy2-v6"
  cat <<EOF

 FR-REALITY-v6:
 ${REALITY_V6}
EOF
fi

cat <<EOF

 FR-Hy2-v4:
 ${HY2_V4}
EOF

if [[ -n "$V6_BRACKET" ]]; then
  cat <<EOF

 FR-Hy2-v6:
 ${HY2_V6}
EOF
fi

cat <<EOF
========================================================================
EOF
