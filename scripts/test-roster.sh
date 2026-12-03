#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1
C=supabase_db_geo_groups
M=supabase/migrations/20261202160000_membership_roster_reads.sql
T=supabase/tests/membership_roster_reads.sql
test -f "$M" || { echo "нет файла миграции: $M" >&2; exit 1; }
test -f "$T" || { echo "нет файла теста: $T" >&2; exit 1; }
docker exec -i "$C" mkdir -p /migrations
docker cp "$M" "$C":/migrations/20261202160000_membership_roster_reads.sql
size_host=$(stat -c%s "$M")
size_db=$(docker exec -i "$C" stat -c%s /migrations/20261202160000_membership_roster_reads.sql)
[ "$size_host" = "$size_db" ] || { echo "миграция скопирована неполно: $size_host != $size_db" >&2; exit 1; }
docker cp "$T" "$C":/tmp/membership_roster_reads.sql
docker exec -i "$C" psql -U postgres -d postgres \
  -v ON_ERROR_STOP=1 -f /tmp/membership_roster_reads.sql
