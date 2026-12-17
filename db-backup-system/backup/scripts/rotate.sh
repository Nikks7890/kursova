#!/bin/bash
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/backups}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
LOG="${BACKUP_DIR}/backup.log"

ts() { date '+%Y-%m-%d %H:%M:%S'; }

echo "[$(ts)] Ротація: видаляємо файли старші за ${RETENTION_DAYS} днів" >> "$LOG"

# --- Основна папка копій ---
find "$BACKUP_DIR" -maxdepth 1 \( -name "*.sql.gz" -o -name "*.sql.gz.gpg" -o -name "*.sha256" \) -mtime +"$RETENTION_DAYS" -type f -print -delete >> "$LOG" 2>&1

COUNT=$(find "$BACKUP_DIR" -maxdepth 1 \( -name "*.sql.gz" -o -name "*.sql.gz.gpg" \) -type f | wc -l)
TOTAL=$(du -sh "$BACKUP_DIR" | cut -f1)
echo "[$(ts)] Залишилось бекапів: ${COUNT}, розмір: ${TOTAL}" >> "$LOG"

# --- Локальні репліки ---
if [ -n "${REPLICA_DIRS:-}" ]; then
    IFS=',' read -ra RDIRS <<< "$REPLICA_DIRS"
    for DIR in "${RDIRS[@]}"; do
        if [ -d "$DIR" ]; then
            find "$DIR" -maxdepth 1 \( -name "*.sql.gz" -o -name "*.sql.gz.gpg" -o -name "*.sha256" \) -mtime +"$RETENTION_DAYS" -type f -print -delete >> "$LOG" 2>&1
        fi
    done
fi

# --- Хмара (лише якщо налаштована) ---
if [ -n "${CLOUD_REMOTE:-}" ]; then
    timeout 120 rclone delete "$CLOUD_REMOTE" --min-age "${RETENTION_DAYS}d" -q >> "$LOG" 2>&1 || true
fi
