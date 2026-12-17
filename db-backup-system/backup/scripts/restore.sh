#!/bin/bash
set -euo pipefail

BACKUP_FILE="$1"
PASS_FILE="/scripts/.gpg-passphrase"

if [ ! -f "$BACKUP_FILE" ]; then
    echo "Файл не знайдено: $BACKUP_FILE"
    exit 1
fi

echo "Початок відновлення з $BACKUP_FILE..."
SUM_FILE="${BACKUP_FILE}.sha256"
if [ -f "$SUM_FILE" ]; then
    echo "Перевірка контрольної суми..."
    EXPECTED=$(cut -d' ' -f1 "$SUM_FILE")
    ACTUAL=$(sha256sum "$BACKUP_FILE" | cut -d' ' -f1)
    if [ "$EXPECTED" != "$ACTUAL" ]; then
        echo "ПОМИЛКА: контрольна сума не збігається, файл пошкоджено!" >&2
        exit 1
    fi
    echo "Контрольна сума збігається."
else
    echo "Попередження: файл .sha256 не знайдено, перевірку пропущено." >&2
fi
gpg --batch --yes --passphrase-file "$PASS_FILE" --decrypt "$BACKUP_FILE" | gunzip | sed '/^SET transaction_timeout/d' | psql -v ON_ERROR_STOP=1 -h "$PGHOST" -U "$PGUSER" -d "$PGDATABASE"
echo "Відновлення завершено успішно!"