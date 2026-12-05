# Маркер одноразовой базы тест не создаёт и не удаляет.
# Его отсутствие или несовпадение останавливает запуск до любых изменений.
# Имя postgres, loopback и частный адрес Docker маркером не являются.
# Туннель и намеренно подложенный маркер в чужой базе эта проверка не исключает.
# docker-compose.test.yml готовой базой не является: в нём нет схемы Supabase.
# Будущий этап, сейчас не выполняется и ничего не создаёт: отдельная одноразовая
# база, где оператор заранее создал geo_groups_test.disposable_database
# со строкой marker = geo_groups_rpc_disposable.
# supabase db reset здесь не используется: эта команда стирает локальную базу Supabase.

function Get-DisposableDatabaseProofSql {
@'
do $marker$
begin
  if to_regclass('geo_groups_test.disposable_database') is null then
    raise exception 'нет маркера одноразовой тестовой базы';
  end if;
  if not exists (
    select 1
    from geo_groups_test.disposable_database as d
    where d.marker = 'geo_groups_rpc_disposable'
  ) then
    raise exception 'маркер одноразовой тестовой базы не совпал';
  end if;
end
$marker$;
'@
}

function Assert-DisposableDatabase([string]$Psql, [string]$Url) {
  $tmp = Join-Path $env:TEMP ("geo-groups-marker-" + [guid]::NewGuid().ToString('N') + '.sql')
  $utf8 = New-Object System.Text.UTF8Encoding $false
  [System.IO.File]::WriteAllText($tmp, (Get-DisposableDatabaseProofSql), $utf8)
  $out = Join-Path $env:TEMP ("geo-groups-marker-" + [guid]::NewGuid().ToString('N') + '.out')
  $err = Join-Path $env:TEMP ("geo-groups-marker-" + [guid]::NewGuid().ToString('N') + '.err')
  try {
    $proc = Start-Process -FilePath $Psql `
      -ArgumentList @($Url, '-X', '-w', '-q', '-v', 'ON_ERROR_STOP=1', '-f', $tmp) `
      -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $proc.WaitForExit(15000)) {
      try { $proc.Kill() } catch {}
      throw 'таймаут проверки маркера одноразовой базы'
    }
    if ($proc.ExitCode -ne 0) {
      $detail = ''
      if (Test-Path -LiteralPath $err) {
        $detail = [System.IO.File]::ReadAllText($err)
      }
      throw "Отказ до изменения данных: база не подтверждена как одноразовая. Маркер тестом не создаётся. $detail"
    }
  } finally {
    Remove-Item -LiteralPath $tmp, $out, $err -ErrorAction SilentlyContinue
  }
}

function Get-GeoGroupsTestDbUrl {
  if ([string]::IsNullOrWhiteSpace($env:GEO_GROUPS_TEST_DBURL)) {
    return 'postgresql://postgres:postgres@127.0.0.1:54322/postgres'
  }
  return $env:GEO_GROUPS_TEST_DBURL
}

function Assert-LocalTestUri([string]$url) {
  if ([string]::IsNullOrWhiteSpace($url)) {
    throw 'Задайте GEO_GROUPS_TEST_DBURL для локальной базы Supabase postgres.'
  }
  if ($url -match '[\r\n\s]') {
    throw 'Отказ: URI содержит пробел или перевод строки.'
  }
  if ($url -notmatch '^postgres(ql)?://') {
    throw 'Отказ: нужна URI-форма postgresql://, не строка ключей host= и dbname=.'
  }
  if ($url -match '//[^/?#]*[,]') {
    throw 'Отказ: URI содержит несколько хостов.'
  }
  $uri = $null
  try {
    $uri = [Uri]$url
  } catch {
    throw 'Отказ: URI не разбирается.'
  }
  if ($uri.Fragment) {
    throw 'Отказ: фрагмент URI запрещён.'
  }
  $hostName = $uri.Host
  if ($hostName -ne '127.0.0.1' -and $hostName -ne 'localhost' -and $hostName -ne '::1') {
    throw "Отказ: хост $hostName не локальный."
  }
  if ($uri.AbsolutePath -ne '/postgres') {
    throw 'Отказ: для локального Supabase база должна называться postgres.'
  }
  $denied = @(
    'host', 'hostaddr', 'port', 'dbname', 'database',
    'service', 'target_session_attrs', 'load_balance_hosts', 'options'
  )
  $query = $uri.Query.TrimStart('?')
  if ($query) {
    foreach ($pair in $query.Split('&')) {
      if (-not $pair) { continue }
      $rawKey = $pair.Split('=')[0]
      $key = [Uri]::UnescapeDataString($rawKey).ToLowerInvariant()
      if ($denied -contains $key) {
        throw "Отказ: параметр URI '$key' может переопределить назначение."
      }
    }
  }
}

function Resolve-Psql {
  if ($env:PSQL_PATH -and (Test-Path -LiteralPath $env:PSQL_PATH -PathType Leaf)) {
    return $env:PSQL_PATH
  }
  $cmd = Get-Command psql -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $candidates = @(
    'C:\Program Files\PostgreSQL\17\bin\psql.exe',
    'C:\Program Files\PostgreSQL\16\bin\psql.exe',
    'C:\Program Files\PostgreSQL\15\bin\psql.exe'
  )
  foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  }
  throw @"
psql не найден. Варианты:
  1. Установить PostgreSQL 16: https://www.postgresql.org/download/windows/
  2. Задать переменную окружения PSQL_PATH с полным путём к psql.exe
  3. Использовать клиент внутри Docker:
     docker exec -i geo_groups_rpc_test psql -U postgres
"@
}

function Test-Port {
  param([string]$HostName = '127.0.0.1', [int]$Port = 54322, [int]$TimeoutMs = 1500)
  $client = New-Object System.Net.Sockets.TcpClient
  try {
    $task = $client.ConnectAsync($HostName, $Port)
    if ($task.Wait($TimeoutMs) -and $client.Connected) { return $true }
    return $false
  } catch {
    return $false
  } finally {
    $client.Dispose()
  }
}

function Write-RpcSummary {
  param(
    [string]$Connection,
    [int]$Total,
    [int]$Passed,
    [int]$Failed,
    [int]$NotRun
  )
  Write-Output '=== Итог ==='
  Write-Output 'База:         postgres @ 127.0.0.1:54322'
  Write-Output ("Подключение:  {0}" -f $Connection)
  Write-Output ("Сценариев:    {0}" -f $Total)
  Write-Output ("Прошло:       {0}" -f $Passed)
  Write-Output ("Провалено:    {0}" -f $Failed)
  Write-Output ("Не запущено:  {0}" -f $NotRun)
}
