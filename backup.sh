#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BACKUP_DIR="${SCRIPT_DIR}/backups"
# Keep latest 1 archive by default to save 15GB VPS disk space (override via KEEP_COUNT)
KEEP_COUNT="${KEEP_COUNT:-1}"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="${BACKUP_DIR}/fr-home-aio-${TIMESTAMP}.tar.gz"

mkdir -p "$BACKUP_DIR"

TARGETS=()
[[ -f ".env" ]] && TARGETS+=(".env")
[[ -f "docker-compose.yml" ]] && TARGETS+=("docker-compose.yml")
[[ -d "appdata" ]] && TARGETS+=("appdata")

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  echo "[backup] Nothing to archive in ${SCRIPT_DIR}" >&2
  exit 1
fi

echo "[backup] Creating ${ARCHIVE} ..."
tar -czf "$ARCHIVE" \
  --exclude="appdata/stash/cache" \
  --exclude="appdata/stash/cache/*" \
  --exclude="appdata/stash/generated" \
  --exclude="appdata/stash/generated/*" \
  --exclude="backups" \
  --exclude="backups/*" \
  "${TARGETS[@]}"

# Retain only the latest KEEP_COUNT archives
mapfile -t ARCHIVES < <(ls -1t "${BACKUP_DIR}"/fr-home-aio-*.tar.gz 2>/dev/null || true)
if [[ ${#ARCHIVES[@]} -gt $KEEP_COUNT ]]; then
  for old in "${ARCHIVES[@]:$KEEP_COUNT}"; do
    echo "[backup] Pruning old archive: ${old}"
    rm -f -- "$old"
  done
fi

SIZE="$(du -h "$ARCHIVE" | awk '{print $1}')"
echo "[backup] Done: ${ARCHIVE} (${SIZE}); kept latest ${KEEP_COUNT} archive(s)."
