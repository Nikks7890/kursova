#!/bin/bash
set -o pipefail

SRC="$1"
BACKUP_DIR="${BACKUP_DIR:-/backups}"
LOG="${BACKUP_DIR}/backup.log"
NAME=$(basename "$SRC")
STATUS=0
ts() { date +"[%Y-%m-%d %H:%M:%S]"; }
log() { echo "$(ts) $1" >> "$LOG"; }

if [ ! -f "$SRC" ]; then
    log "Реплікація: ПОМИЛКА, файл $SRC не знайдено"
    exit 1
fi

if [ -z "${REPLICA_DIRS:-}" ] && [ -z "${CLOUD_REMOTE:-}" ]; then
    log "Реплікація: резервні локації не налаштовано"
    exit 0
fi

# --- Локальні резервні локації ---
if [ -n "${REPLICA_DIRS:-}" ]; then
    IFS=',' read -ra DIRS <<< "$REPLICA_DIRS"
    for DIR in "${DIRS[@]}"; do
        if [ ! -d "$DIR" ]; then
            log "Реплікація: ПОМИЛКА, локація $DIR недоступна"
            STATUS=1
            continue
        fi
        if cp "$SRC" "$DIR/$NAME" 2>>"$LOG"; then
            [ -f "$SRC.sha256" ] && cp "$SRC.sha256" "$DIR/$NAME.sha256"
            if [ "$(sha256sum "$SRC" | cut -d' ' -f1)" = "$(sha256sum "$DIR/$NAME" | cut -d' ' -f1)" ]; then
                log "Реплікація: OK -> $DIR/$NAME (SHA256 збігається)"
            else
                log "Реплікація: ПОМИЛКА, контрольна сума в $DIR не збігається"
                rm -f "$DIR/$NAME" "$DIR/$NAME.sha256"
                STATUS=1
            fi
        else
            log "Реплікація: ПОМИЛКА копіювання в $DIR"
            STATUS=1
        fi
    done
fi

# --- Хмара ---
if [ -n "${CLOUD_REMOTE:-}" ]; then
    if timeout 180 rclone copyto "$SRC" "${CLOUD_REMOTE}/${NAME}" -q 2>>"$LOG"; then
        [ -f "$SRC.sha256" ] && timeout 60 rclone copyto "$SRC.sha256" "${CLOUD_REMOTE}/${NAME}.sha256" -q 2>>"$LOG"
        if timeout 120 rclone check "$(dirname "$SRC")" "$CLOUD_REMOTE" --include "$NAME" --one-way -q >>"$LOG" 2>&1; then
            log "Хмара: OK -> ${CLOUD_REMOTE}/${NAME} (rclone check пройдено)"
        else
            log "Хмара: ПОМИЛКА, перевірка цілісності не пройшла"
            STATUS=1
        fi
    else
        log "Хмара: ПОМИЛКА завантаження (інтернет, ключі чи права?)"
        STATUS=1
    fi
fi

exit $STATUS