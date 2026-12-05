# Запуск односессионного supabase/tests/group_location_rpc.sql
# против локальной базы Supabase (postgres на 127.0.0.1:54322). Миграцию не применяет.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Resolve-Psql.ps1')

$scenarioTotal = 1
$passed = 0
$failedCount = 0
$connection = 'FAIL'
$url = Get-GeoGroupsTestDbUrl

function Exit-SingleRun([int]$code) {
  $notRun = $scenarioTotal - $passed - $failedCount
  if ($notRun -lt 0) { $notRun = 0 }
  Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed $passed -Failed $failedCount -NotRun $notRun
  if ($code -ne 2 -and ($notRun -ne 0 -or $failedCount -ne 0)) { $code = 1 }
  exit $code
}

try {
  Assert-LocalTestUri $url
} catch {
  Write-Output $_.Exception.Message
  Exit-SingleRun 1
}

try {
  $psql = Resolve-Psql
} catch {
  Write-Output $_.Exception.Message
  Exit-SingleRun 2
}

$uri = [Uri]$url
$port = if ($uri.Port -gt 0) { $uri.Port } else { 5432 }
$hostName = if ($uri.Host -eq 'localhost' -or $uri.Host -eq '::1') { '127.0.0.1' } else { $uri.Host }
if (-not (Test-Port -HostName $hostName -Port $port)) {
  Write-Output 'Порт 54322 закрыт. Нужен локальный Supabase: supabase start. docker-compose.test.yml схему проекта не создаёт.'
  Exit-SingleRun 2
}

$env:PGCLIENTENCODING = 'UTF8'
try {
  Assert-DisposableDatabase -Psql $psql -Url $url
} catch {
  Write-Output $_.Exception.Message
  Exit-SingleRun 1
}
$connection = 'OK'
$sql = Join-Path (Split-Path -Parent $PSScriptRoot) 'supabase\tests\group_location_rpc.sql'
& $psql $url -X -w -v ON_ERROR_STOP=1 -f $sql
if ($LASTEXITCODE -eq 0) {
  $connection = 'OK'
  $passed = 1
  Exit-SingleRun 0
}
$connection = 'OK'
$failedCount = 1
Exit-SingleRun 1
