# Windows-запуск той же тестовой базы, что и scripts/test-db-up.sh.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

Write-Output 'Этот контейнер не загружает схему проекта. RPC-тесты рассчитаны на локальный Supabase.'

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  Write-Output 'Docker не найден. Установите Docker Desktop или используйте Supabase CLI.'
  exit 1
}

docker compose -f docker-compose.test.yml up -d
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Output 'Ожидание Postgres на порту 54322...'

for ($i = 1; $i -le 30; $i++) {
  docker exec geo_groups_rpc_test pg_isready -U postgres -d geo_groups_rpc_test 2>$null | Out-Null
  if ($LASTEXITCODE -eq 0) {
    Write-Output 'Готово.'
    exit 0
  }
  Start-Sleep -Seconds 1
}

Write-Output 'Postgres не поднялся за 30 секунд.'
docker compose -f docker-compose.test.yml logs --tail=50
exit 1
