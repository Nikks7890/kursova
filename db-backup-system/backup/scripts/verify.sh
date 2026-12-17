#!/bin/bash
set -uo pipefail

FILE="$1"
BACKUP_DIR="${BACKUP_DIR:-/backups}"
LOG="${BACKUP_DIR}/backup.log"
PASS_FILE="/scripts/.gpg-passphrase"
VDB="verify_$(date +%s)"
TMP_ERR=$(mktemp)

ts() { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $1" >> "$LOG"; }
admin_psql() { psql -h "$PGHOST" -U "$PGUSER" -d postgres -v ON_ERROR_STOP=1 -q "$@"; }

cleanup() {
    admin_psql -c "DROP DATABASE IF EXISTS \"$VDB\" WITH (FORCE);" >/dev/null 2>&1 || true
    rm -f "$TMP_ERR"
}
trap cleanup EXIT


if ! gpg --batch --yes --passphrase-file "$PASS_FILE" --decrypt "$FILE" 2>"$TMP_ERR" | gunzip -t 2>>"$TMP_ERR"; then
    log "Перевірка: ПОМИЛКА, файл не розшифровується або не розпаковується"
    tail -n 3 "$TMP_ERR" >> "$LOG"
    exit 1
fi
log "Перевірка: OK, файл розшифровується і розпаковується"

if ! admin_psql -c "CREATE DATABASE \"$VDB\";" 2>"$TMP_ERR"; then
    log "Перевірка: ПОМИЛКА, не вдалося створити тимчасову базу"
    tail -n 3 "$TMP_ERR" >> "$LOG"
    exit 1
fi

if ! gpg --batch --yes --passphrase-file "$PASS_FILE" --decrypt "$FILE" 2>/dev/null \
    | gunzip \
    | sed '/^SET transaction_timeout/d' \
    | psql -h "$PGHOST" -U "$PGUSER" -d "$VDB" -v ON_ERROR_STOP=1 -q >/dev/null 2>"$TMP_ERR"; then
    log "Перевірка: ПОМИЛКА, відновлення в тимчасову базу не вдалося"
    tail -n 5 "$TMP_ERR" >> "$LOG"
    exit 1
fi

TABLES=$(psql -h "$PGHOST" -U "$PGUSER" -d "$VDB" -tAc "SELECT tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1")
if [ -z "$TABLES" ]; then
    log "Перевірка: ПОМИЛКА, у відновленій базі немає таблиць"
    exit 1
fi

DIFF=0
SUMMARY=""
for T in $TABLES; do
    C_NEW=$(psql -h "$PGHOST" -U "$PGUSER" -d "$VDB" -tAc "SELECT count(*) FROM public.\"$T\"")
    C_OLD=$(psql -h "$PGHOST" -U "$PGUSER" -d "$PGDATABASE" -tAc "SELECT count(*) FROM public.\"$T\"" 2>/dev/null || echo "?")
    SUMMARY="${SUMMARY} ${T}=${C_NEW}"
    [ "$C_NEW" != "$C_OLD" ] && DIFF=1
done

if [ "$DIFF" -eq 0 ]; then
    log "Перевірка: OK, копію відновлено в тимчасову базу, рядків збігається з оригіналом:${SUMMARY}"
else
    log "Перевірка: OK, відновлення вдалось (${SUMMARY} ), але кількість рядків відрізняється від поточної бази (дані могли змінитись під час копіювання)"
fi
exit 0