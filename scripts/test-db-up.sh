#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

echo "Этот контейнер не загружает схему проекта. RPC-тесты рассчитаны на локальный Supabase." >&2

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker не найден. Установите Docker Desktop или используйте Supabase CLI."
  exit 1
fi

docker compose -f docker-compose.test.yml up -d
echo "Ожидание Postgres на порту 54322..."

ready() {
  if command -v pg_isready >/dev/null 2>&1; then
    pg_isready -h 127.0.0.1 -p 54322 -U postgres >/dev/null 2>&1
  else
    docker exec geo_groups_rpc_test pg_isready -U postgres -d geo_groups_rpc_test >/dev/null 2>&1
  fi
}

for i in $(seq 1 30); do
  if ready; then
    echo "Готово."
    exit 0
  fi
  sleep 1
done

echo "Postgres не поднялся за 30 секунд." >&2
docker compose -f docker-compose.test.yml logs --tail=50 >&2
exit 1
