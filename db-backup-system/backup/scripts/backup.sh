#!/bin/bash
set -euo pipefail

TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
FILENAME="${PGDATABASE}_${TIMESTAMP}.sql.gz.gpg"
FILEPATH="${BACKUP_DIR}/${FILENAME}"
LOG="${BACKUP_DIR}/backup.log"
PASS_FILE="/scripts/.gpg-passphrase"

if [ ! -f "$PASS_FILE" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ПОМИЛКА: файл з паролем не знайдено!" >> "$LOG"
    exit 1
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S')] - Початок бекапу (з шифруванням) -" >> "$LOG"

if pg_dump -h "$PGHOST" -U "$PGUSER" -d "$PGDATABASE" --no-owner --clean --if-exists | gzip | gpg --batch --yes --passphrase-file "$PASS_FILE" --symmetric --cipher-algo AES256 -o "$FILEPATH"; then

    SIZE=$(du -h "$FILEPATH" | cut -f1)
    CHECKSUM=$(sha256sum "$FILEPATH" | cut -d' ' -f1)
    echo "${CHECKSUM}  ${FILENAME}" > "${FILEPATH}.sha256"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] OK: ${FILENAME} (${SIZE})" >> "$LOG"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] SHA256: ${CHECKSUM}" >> "$LOG"

    if /scripts/verify.sh "$FILEPATH"; then
        /scripts/replicate.sh "$FILEPATH" || echo "[$(date '+%Y-%m-%d %H:%M:%S')] ПОПЕРЕДЖЕННЯ: реплікація завершилась з помилками" >> "$LOG"
    else
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] ПОМИЛКА: копія не пройшла перевірку, реплікацію та ротацію пропущено" >> "$LOG"
        exit 1
    fi
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ПОМИЛКА бекапу!" >> "$LOG"
    exit 1
fi

/scripts/rotate.sh