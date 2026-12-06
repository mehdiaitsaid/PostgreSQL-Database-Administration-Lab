#!/usr/bin/env bash
# Run as the postgres OS user on db-primary. Local socket peer authentication.
set -Eeuo pipefail
umask 077
PATH=/usr/lib/postgresql/16/bin:/usr/bin:/bin
export PATH
export PGHOST=/var/run/postgresql PGPORT=5432 PGUSER=postgres
root=/var/backups/postgresql/atlasshop
mkdir -p "$root"
exec 9>"$root/.backup.lock"
if ! flock -n 9; then echo 'Backup already running' >&2; exit 1; fi
stamp=$(date -u +%Y%m%dT%H%M%S%NZ)
tmp=$(mktemp -d "$root/.partial.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
pg_dump --format=custom --file="$tmp/atlasshop.dump" atlasshop
pg_dumpall --globals-only --no-role-passwords --file="$tmp/globals.sql"
pg_restore --list "$tmp/atlasshop.dump" >/dev/null
(cd "$tmp" && sha256sum atlasshop.dump globals.sql > SHA256SUMS)
mv -- "$tmp" "$root/$stamp"
# Retention applies only to timestamped directories created by this script.
find "$root" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9][0-9][0-9][0-9][0-9]T*Z' -mtime +14 -exec rm -rf -- {} +
printf '%s Backup complete: %s\n' "$(date -u +%FT%TZ)" "$root/$stamp"
