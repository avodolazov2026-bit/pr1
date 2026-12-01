# Две локальные сессии psql для реальных upsert_group_location и leave_group/end_group.
# Не запускать против удалённого проекта. Миграцию этот файл не применяет.
#
# Условие: локальный Supabase, база postgres на 127.0.0.1:54322.
# docker-compose.test.yml эту схему не создаёт.
# Если GEO_GROUPS_TEST_DBURL не задан, берётся
# postgresql://postgres:postgres@127.0.0.1:54322/postgres.
#
# Роли: подготовка, удержание блокировки и чтение pg_locks — владелец URI.
# Вызовы RPC — SET LOCAL ROLE authenticated.
# JWT до смены роли и после неё сверяется с auth.uid():
#   request.jwt.claims = {"sub":"<uuid>","role":"authenticated","is_anonymous":false}
#   request.jwt.claim.sub = тот же uuid.
# Существующую точку вставляет владелец подключения. Прямого INSERT от authenticated нет.
#
# Матрица из восьми случаев, каждый на своей группе:
#   новая или существующая точка;
#   leave_group или end_group;
#   сначала запись, затем операция, либо наоборот.
# Девятый случай: существующая точка удерживается, пока истекает окно группы.
# Третий сеанс только удерживает строку memberships (новой точки ещё нет)
# или locations (строка уже есть). Ожидание подтверждается pg_blocking_pids()
# и текстом запроса, а не только паузой. Снимок 0|0|0 гонкой не считается.
# Тайм-ауты матрицы: подтверждение 12 с на этап, statement_timeout сеансов 50 с,
# ожидание процесса 20 с. Зависший psql завершается в finally.
#
# Синхронизация — схема ggr_<12 hex> этого запуска. Если имя уже есть,
# запуск останавливается и схему не удаляет. application_name и ключ
# advisory-блокировки содержат тот же идентификатор.
# В той же транзакции, что и схема, пишется секрет запуска. Имя схемы
# само по себе право на удаление не даёт.
# Подготовка — одна транзакция. finally останавливает дочерние psql,
# дожидается их и только затем удаляет данные этого запуска.
# Если ответ psql не подтвердил COMMIT, схема удаляется только когда
# прочитанный секрет совпал. Иначе остаток не трогается.
# До изменений и перед очисткой читается маркер одноразовой базы.
# Маркер тест не создаёт. Адрес и имя postgres таким маркером не являются.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\scripts\Resolve-Psql.ps1')

function Assert-Guid([string]$value) {
  if ($value -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
    throw "Отказ: не UUID: $value"
  }
}

function Read-Text([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return '' }
  $utf8 = New-Object System.Text.UTF8Encoding $false
  return [System.IO.File]::ReadAllText($path, $utf8)
}

function Write-Sql([string]$name, [string]$sql) {
  $path = Join-Path $work $name
  $utf8 = New-Object System.Text.UTF8Encoding $false
  [System.IO.File]::WriteAllText($path, $sql.Replace("`n", "`r`n"), $utf8)
  return $path
}

function Start-Psql([string]$path) {
  $out = "$path.out"
  $err = "$path.err"
  $proc = Start-Process -FilePath $psql `
    -ArgumentList @($url, '-X', '-w', '-q', '-t', '-A', '-P', 'footer=off', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose', '-f', $path) `
    -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
  [void]$script:Children.Add($proc)
  return $proc
}

function Wait-ProcessExit($proc, [string]$path, [int]$timeoutMs) {
  if (-not $proc.WaitForExit($timeoutMs)) {
    try { $proc.Kill() } catch {}
    [void]$proc.WaitForExit(5000)
    throw "таймаут psql ($timeoutMs мс): $path"
  }
}

function Get-PsqlStreams([string]$path) {
  return @{
    Out = (Read-Text "$path.out")
    Err = (Read-Text "$path.err")
  }
}

function Assert-NoConnectionError([string]$err) {
  if ($err -match '(?i)could not connect|connection refused|could not translate host|timeout expired|password authentication failed|no password supplied|server closed the connection') {
    throw "ошибка подключения или аутентификации, это не отказ RPC: $err"
  }
}

function Assert-SqlSuccess($proc, [string]$path, [string]$pattern) {
  Wait-ProcessExit $proc $path 20000
  $streams = Get-PsqlStreams $path
  Assert-NoConnectionError $streams.Err
  if ($proc.ExitCode -ne 0) {
    throw "psql $path завершился с кодом $($proc.ExitCode): $($streams.Err)"
  }
  if ($streams.Err -match '(?m)^(?:ERROR|ОШИБКА|FATAL|PANIC):') {
    throw "успешный вызов содержит серверную ошибку: $($streams.Err)"
  }
  if (-not [string]::IsNullOrEmpty($pattern) -and $streams.Out -notmatch $pattern) {
    throw "вывод $path не содержит $pattern : $($streams.Out)"
  }
}

function Assert-SqlState($proc, [string]$path, [string]$sqlstate, [string]$messagePattern) {
  Wait-ProcessExit $proc $path 20000
  $streams = Get-PsqlStreams $path
  $err = $streams.Err
  Assert-NoConnectionError $err
  if ($proc.ExitCode -eq 0) {
    throw "ожидался SQLSTATE $sqlstate, команда завершилась успешно: $($streams.Out)"
  }
  $hasState = ($err -match "(?m)SQLSTATE:\s*$sqlstate\b") -or ($err -match "(?m)^(?:ERROR|ОШИБКА):\s+$sqlstate\b")
  if (-not $hasState) {
    throw "ожидался SQLSTATE $sqlstate, получено: $err"
  }
  if ($err -notmatch $messagePattern) {
    throw "SQLSTATE $sqlstate есть, но текст не совпал с $messagePattern : $err"
  }
}

function Invoke-SqlFile([string]$path, [int]$timeoutMs) {
  $proc = Start-Psql $path
  Assert-SqlSuccess $proc $path ''
  return (Get-PsqlStreams $path).Out
}

function Stop-Children {
  foreach ($proc in @($script:Children)) {
    try {
      if (-not $proc.HasExited) { $proc.Kill() }
    } catch {}
  }
  foreach ($proc in @($script:Children)) {
    try {
      if (-not $proc.HasExited) { [void]$proc.WaitForExit(5000) }
    } catch {}
  }
}

function New-Preamble([string]$appName, [string]$userId, [int]$timeoutSec = 50) {
  Assert-Guid $userId
@"
begin;
set local application_name = '$appName';
set local statement_timeout = '${timeoutSec}s';
do `$jwt`$
begin
  perform set_config(
    'request.jwt.claims',
    '{"sub":"$userId","role":"authenticated","is_anonymous":false}',
    true
  );
  perform set_config('request.jwt.claim.sub', '$userId', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  if auth.uid() is distinct from '$userId'::uuid then
    raise exception 'JWT не применился: %', auth.uid();
  end if;
end
`$jwt`$;
set local role authenticated;
do `$role`$
begin
  if current_user is distinct from 'authenticated' then
    raise exception 'роль не переключена: %', current_user;
  end if;
  if exists (
    select 1 from pg_roles
    where rolname = current_user
      and (rolsuper or rolbypassrls)
  ) then
    raise exception 'клиентская роль имеет superuser или bypassrls';
  end if;
  if auth.uid() is distinct from '$userId'::uuid then
    raise exception 'JWT потерян после смены роли: %', auth.uid();
  end if;
end
`$role`$;
"@
}

function New-HoldSql([string]$runTag, [string]$code, [string]$groupId, [string]$memberId, [string]$pause, [string]$syncSchema, [int]$timeoutSec = 50, [int]$holdSeconds = 45) {
  if ($runTag -notmatch '^[0-9a-f]{12}$' -or $syncSchema -ne "ggr_$runTag") {
    throw 'некорректный идентификатор запуска'
  }
  # FOR UPDATE сам по себе не виден в pg_locks, пока его никто не ждёт.
  # pg_advisory_xact_lock берётся следующим оператором и виден сразу:
  # его наличие доказывает, что строковая блокировка уже получена.
  $lockSql = if ($pause -eq 'locations') {
@"
select 1 from public.locations
where group_id = '$groupId' and user_id = '$memberId'
for update;
"@
  } else {
@"
select user_id from public.memberships
where group_id = '$groupId' and user_id = '$memberId'
for update;
"@
  }
@"
begin;
set local application_name = 'r$runTag-$code-h';
set local statement_timeout = '${timeoutSec}s';
$lockSql
select pg_advisory_xact_lock(26141700, hashtext('geo-rpc-$runTag-$code'));
do `$wait`$
declare
  v_until timestamptz := clock_timestamp() + interval '$holdSeconds seconds';
begin
  loop
    if exists (
      select 1 from ${syncSchema}.release
      where case_id = '$code' and release
    ) then
      return;
    end if;
    if clock_timestamp() >= v_until then
      raise exception 'таймаут удержания блокировки $code';
    end if;
    perform pg_sleep(0.2);
  end loop;
end
`$wait`$;
commit;
"@
}

function Get-LocalConnectionSql {
  # Прямое подключение к Postgres на хосте: оба адреса loopback.
  # Порт, опубликованный Docker (в том числе supabase start): сервер внутри
  # контейнера видит адрес моста, обычно 172.16.0.0/12, а не 127.0.0.1.
  # Сокет внутри контейнера: оба inet-адреса NULL.
  # Публичный адрес по-прежнему отвергается.
@'
(
  inet_server_addr() is null and inet_client_addr() is null
)
or (
  host(inet_server_addr()) in ('127.0.0.1', '::1')
  and host(inet_client_addr()) in ('127.0.0.1', '::1')
)
or (
  (
    inet_server_addr() << inet '10.0.0.0/8'
    or inet_server_addr() << inet '172.16.0.0/12'
    or inet_server_addr() << inet '192.168.0.0/16'
    or inet_server_addr() << inet 'fc00::/7'
    or inet_server_addr() << inet 'fe80::/10'
  )
  and (
    inet_client_addr() << inet '10.0.0.0/8'
    or inet_client_addr() << inet '172.16.0.0/12'
    or inet_client_addr() << inet '192.168.0.0/16'
    or inet_client_addr() << inet 'fc00::/7'
    or inet_client_addr() << inet 'fe80::/10'
    or host(inet_client_addr()) in ('127.0.0.1', '::1')
  )
)
'@
}

function New-ObserveSql([string]$runTag, [string]$code, [string]$firstCall, [string]$secondCall) {
  $allowed = @('upsert_group_location', 'leave_group', 'end_group')
  if ($runTag -notmatch '^[0-9a-f]{12}$') {
    throw 'некорректный идентификатор запуска'
  }
  if ($allowed -notcontains $firstCall -or $allowed -notcontains $secondCall) {
    throw "неизвестный вызов в снимке блокировок: $firstCall / $secondCall"
  }
  # Строковая блокировка без ожидающего сеанса хранится в заголовке строки
  # и не обязана появляться в pg_locks как tuple/ForUpdate.
  # Удерживающий сеанс виден по advisory-блокировке, взятой сразу после FOR UPDATE.
  # Ожидание подтверждается pg_blocking_pids и текстом текущего запроса.
@"
set statement_timeout = '5s';
select
  (exists (
    select 1
    from pg_stat_activity a
    join pg_locks l on l.pid = a.pid
    where a.datname = current_database()
      and a.application_name = 'r$runTag-$code-h'
      and a.state in ('active', 'idle in transaction')
      and l.locktype = 'advisory'
      and l.granted
      and l.classid = 26141700
      and l.objid = hashtext('geo-rpc-$runTag-$code')::oid
      and l.objsubid = 2
  ))::int
  || '|' ||
  (exists (
    select 1
    from pg_stat_activity holder
    join pg_stat_activity first_rpc
      on first_rpc.datname = holder.datname
     and first_rpc.application_name = 'r$runTag-$code-a'
     and first_rpc.wait_event_type = 'Lock'
     and first_rpc.query ilike '%$firstCall%'
     and holder.pid = any (pg_blocking_pids(first_rpc.pid))
    where holder.datname = current_database()
      and holder.application_name = 'r$runTag-$code-h'
      and holder.pid <> first_rpc.pid
  ))::int
  || '|' ||
  (exists (
    select 1
    from pg_stat_activity holder
    join pg_stat_activity first_rpc
      on first_rpc.datname = holder.datname
     and first_rpc.application_name = 'r$runTag-$code-a'
     and first_rpc.wait_event_type = 'Lock'
     and first_rpc.query ilike '%$firstCall%'
     and holder.pid = any (pg_blocking_pids(first_rpc.pid))
    join pg_stat_activity second_rpc
      on second_rpc.datname = holder.datname
     and second_rpc.application_name = 'r$runTag-$code-b'
     and second_rpc.wait_event_type = 'Lock'
     and second_rpc.query ilike '%$secondCall%'
     and first_rpc.pid = any (pg_blocking_pids(second_rpc.pid))
    where holder.datname = current_database()
      and holder.application_name = 'r$runTag-$code-h'
      and holder.pid <> first_rpc.pid
      and first_rpc.pid <> second_rpc.pid
  ))::int;
"@
}

function Wait-Snapshot([string]$runTag, [string]$code, [string]$firstCall, [string]$secondCall, [string]$expected, [string]$label) {
  $path = Write-Sql "observe-$code.sql" (New-ObserveSql $runTag $code $firstCall $secondCall)
  $deadline = (Get-Date).AddSeconds(12)
  $last = ''
  do {
    $proc = Start-Psql $path
    Wait-ProcessExit $proc $path 10000
    $streams = Get-PsqlStreams $path
    Assert-NoConnectionError $streams.Err
    if ($proc.ExitCode -ne 0) {
      throw "снимок блокировок $code не выполнился: $($streams.Err)"
    }
    if ($streams.Err -match '(?m)^(?:ERROR|ОШИБКА|FATAL|PANIC):') {
      throw "снимок блокировок $code вернул ошибку: $($streams.Err)"
    }
    $last = $streams.Out.Trim()
    if ($last -eq $expected) { return }
    if ($last -notmatch '^[01]\|[01]\|[01]$') {
      throw "снимок блокировок $code повреждён: $last"
    }
    Start-Sleep -Milliseconds 200
  } while ((Get-Date) -lt $deadline)
  throw "таймаут подтверждения ($label) для $code. Последний снимок: $last. Последовательное выполнение гонкой не считается."
}

$scenarioTotal = 9
$passed = 0
$failedCount = 0
$connection = 'FAIL'
$runError = $null
$caseError = $null
$cleanupError = $null
$url = Get-GeoGroupsTestDbUrl
try {
  Assert-LocalTestUri $url
} catch {
  Write-Output $_.Exception.Message
  Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed 0 -Failed 0 -NotRun $scenarioTotal
  exit 1
}
try {
  $psql = Resolve-Psql
} catch {
  Write-Output $_.Exception.Message
  Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed 0 -Failed 0 -NotRun $scenarioTotal
  exit 2
}
$env:PGCLIENTENCODING = 'UTF8'
$endpoint = [Uri]$url
$listenPort = if ($endpoint.Port -gt 0) { $endpoint.Port } else { 5432 }
$listenHost = if ($endpoint.Host -eq 'localhost' -or $endpoint.Host -eq '::1') { '127.0.0.1' } else { $endpoint.Host }
$dbName = $endpoint.AbsolutePath.Trim('/')
$localConn = Get-LocalConnectionSql
if (-not (Test-Port -HostName $listenHost -Port $listenPort)) {
  Write-Output 'Порт 54322 закрыт. Нужен локальный Supabase: supabase start. docker-compose.test.yml схему проекта не создаёт.'
  Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed 0 -Failed 0 -NotRun $scenarioTotal
  exit 2
}

try {
  Assert-DisposableDatabase -Psql $psql -Url $url
} catch {
  Write-Output $_.Exception.Message
  Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed 0 -Failed 0 -NotRun $scenarioTotal
  exit 1
}

$org = [guid]::NewGuid().ToString()
$member = [guid]::NewGuid().ToString()
$expireGroup = [guid]::NewGuid().ToString()
Assert-Guid $org
Assert-Guid $member
Assert-Guid $expireGroup
$runTag = ([guid]::NewGuid().ToString('N')).Substring(0, 12)
if ($runTag -notmatch '^[0-9a-f]{12}$') {
  throw 'некорректный идентификатор запуска'
}
$syncSchema = "ggr_$runTag"
$syncToken = [guid]::NewGuid().ToString()
Assert-Guid $syncToken
$proof = Get-DisposableDatabaseProofSql

$cases = @(
  @{ Code = 'nlw'; Point = 'new'; Op = 'leave'; Order = 'write' },
  @{ Code = 'nlo'; Point = 'new'; Op = 'leave'; Order = 'op' },
  @{ Code = 'nxw'; Point = 'new'; Op = 'end'; Order = 'write' },
  @{ Code = 'nxo'; Point = 'new'; Op = 'end'; Order = 'op' },
  @{ Code = 'elw'; Point = 'existing'; Op = 'leave'; Order = 'write' },
  @{ Code = 'elo'; Point = 'existing'; Op = 'leave'; Order = 'op' },
  @{ Code = 'exw'; Point = 'existing'; Op = 'end'; Order = 'write' },
  @{ Code = 'exo'; Point = 'existing'; Op = 'end'; Order = 'op' }
)
if ($cases.Count -ne 8) {
  throw 'Матрица должна содержать 8 случаев.'
}
foreach ($case in $cases) {
  $case.GroupId = [guid]::NewGuid().ToString()
  Assert-Guid $case.GroupId
  if ($case.Point -eq 'existing') {
    $case.Pause = 'locations'
  } else {
    $case.Pause = 'memberships'
  }
}

$work = Join-Path $env:TEMP ("geo-groups-rpc-" + $org)
New-Item -ItemType Directory -Path $work | Out-Null
$script:Children = New-Object System.Collections.ArrayList
$setupStarted = $false
$setupOutcome = 'not-started'
$syncUnresolved = $false
$failed = $null
$cleanupError = $null

$groupList = (($cases | ForEach-Object { "'" + $_.GroupId + "'" }) -join ', ')
$deleteGroups = $groupList + ", '$expireGroup'"
$cleanupPath = Write-Sql 'cleanup.sql' @"
\set ON_ERROR_STOP on
set lock_timeout = '5s';
set statement_timeout = '15s';
$proof
do `$guard`$
begin
  if current_database() is distinct from '$dbName' then
    raise exception 'очистка остановлена: база %', current_database();
  end if;
  if not ($localConn) then
    raise exception 'очистка остановлена: server=% client=%', inet_server_addr(), inet_client_addr();
  end if;
end
`$guard`$;
delete from public.groups where id in ($deleteGroups);
delete from auth.users where id in ('$org', '$member');
"@
$dropSyncPath = Write-Sql 'drop-sync.sql' @"
\set ON_ERROR_STOP on
$proof
begin;
lock table $syncSchema.ownership in access exclusive mode;
do `$own`$
begin
  if not exists (
    select 1
    from $syncSchema.ownership
    where token = '$syncToken'
  ) then
    raise exception 'схема не принадлежит этому запуску';
  end if;
end
`$own`$;
drop schema $syncSchema cascade;
commit;
"@
$syncProbePath = Write-Sql 'sync-probe.sql' @"
\set ON_ERROR_STOP on
$proof
select case
  when to_regnamespace('$syncSchema') is null then 'absent'
  when to_regclass('$syncSchema.ownership') is null then 'foreign'
  when exists (
    select 1 from $syncSchema.ownership where token = '$syncToken'
  ) then 'owned'
  else 'foreign'
end;
"@

try {
  $precheck = Write-Sql 'precheck.sql' @"
select current_database()
  || '|' || case when ($localConn) then 'local' else 'remote' end
  || '|' || coalesce(host(inet_server_addr()), 'socket')
  || '|' || coalesce(host(inet_client_addr()), 'socket');
"@
  $identity = Invoke-SqlFile $precheck 15000
  $identityLine = ($identity -split '\r?\n' | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
  $parts = $identityLine.Trim().Split('|')
  if ($parts.Count -lt 2 -or $parts[0] -ne $dbName -or $parts[1] -ne 'local') {
    throw "Отказ до изменения данных: фактическое подключение '$identityLine'."
  }
  $connection = 'OK'

  $groupRows = ($cases | ForEach-Object {
    "  ('$($_.GroupId)', 'rpc $($_.Code)', '$org', now() - interval '1 day', now() + interval '1 day')"
  }) -join ",`n"
  $memberRows = ($cases | ForEach-Object {
    "  ('$($_.GroupId)', '$member', 'participant', 'active', 'Участник')"
  }) -join ",`n"
  $locationRows = ($cases | Where-Object { $_.Point -eq 'existing' } | ForEach-Object {
    "  ('$($_.GroupId)', '$member', 1, 2)"
  }) -join ",`n"
  $releaseRows = ($cases | ForEach-Object { "  ('$($_.Code)', false)" }) -join ",`n"

  $setup = Write-Sql 'setup.sql' @"
\set ON_ERROR_STOP on
begin;
$proof
do `$guard`$
begin
  if current_database() is distinct from '$dbName' then
    raise exception 'подключена не тестовая база: %', current_database();
  end if;
  if not ($localConn) then
    raise exception 'соединение не локальное: server=% client=%', inet_server_addr(), inet_client_addr();
  end if;
  if exists (
    select 1 from pg_namespace where nspname = '$syncSchema'
  ) then
    raise exception 'объект синхронизации уже существует: $syncSchema';
  end if;
end
`$guard`$;
create schema $syncSchema;
create table $syncSchema.ownership (
  token text primary key
);
insert into $syncSchema.ownership (token) values ('$syncToken');
create table $syncSchema.release (
  case_id text primary key,
  release boolean not null
);
insert into auth.users (
  instance_id, id, aud, role, email,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
  confirmation_token, email_change, email_change_token_new, recovery_token,
  is_anonymous
) values
  ('00000000-0000-0000-0000-000000000000', '$org', 'authenticated', 'authenticated',
   '$org@rpc-test.invalid', '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
   now(), now(), '', '', '', '', false),
  ('00000000-0000-0000-0000-000000000000', '$member', 'authenticated', 'authenticated',
   '$member@rpc-test.invalid', '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
   now(), now(), '', '', '', '', false);
insert into public.groups (id, name, creator_id, starts_at, ends_at) values
$groupRows,
  ('$expireGroup', 'rpc exp', '$org', now() - interval '1 day', now() + interval '1 day');
insert into public.memberships (group_id, user_id, role, status, display_name)
select id, '$org', 'organizer', 'active', 'Организатор'
from public.groups
where id in ($groupList);
insert into public.memberships (group_id, user_id, role, status, display_name) values
$memberRows,
  ('$expireGroup', '$org', 'organizer', 'active', 'Организатор'),
  ('$expireGroup', '$member', 'participant', 'active', 'Участник');
insert into public.locations (group_id, user_id, latitude, longitude) values
$locationRows,
  ('$expireGroup', '$member', 7.5, 8.5);
insert into $syncSchema.release (case_id, release) values
$releaseRows,
  ('exp', false);
commit;
"@
  $setupStarted = $true
  $setupOutcome = 'unconfirmed'
  Invoke-SqlFile $setup 20000 | Out-Null
  $setupOutcome = 'confirmed'

  foreach ($case in $cases) {
   try {
    $code = $case.Code
    $groupId = $case.GroupId
    $pause = $case.Pause
    $upsertBody = @"
select public.upsert_group_location('$groupId', 55.1, 37.1);
select 'upsert_ok';
commit;
"@
    $opUser = if ($case.Op -eq 'end') { $org } else { $member }
    $opName = if ($case.Op -eq 'end') { 'end_group' } else { 'leave_group' }
    $opMarker = if ($case.Op -eq 'end') { 'ended' } else { 'left' }
    $opBody = @"
select outcome from public.$opName('$groupId');
commit;
"@
    if ($case.Order -eq 'write') {
      $firstBody = $upsertBody
      $firstUser = $member
      $firstCall = 'upsert_group_location'
      $secondBody = $opBody
      $secondUser = $opUser
      $secondCall = $opName
      $firstOk = '(?m)^upsert_ok\r?$'
      $secondOk = "(?m)^$opMarker\r?$"
    } else {
      $firstBody = $opBody
      $firstUser = $opUser
      $firstCall = $opName
      $secondBody = $upsertBody
      $secondUser = $member
      $secondCall = 'upsert_group_location'
      $firstOk = "(?m)^$opMarker\r?$"
      $secondOk = $null
    }
    $holdPath = Write-Sql "hold-$code.sql" (New-HoldSql $runTag $code $groupId $member $pause $syncSchema)
    $firstPath = Write-Sql "first-$code.sql" ((New-Preamble "r$runTag-$code-a" $firstUser) + $firstBody)
    $secondPath = Write-Sql "second-$code.sql" ((New-Preamble "r$runTag-$code-b" $secondUser) + $secondBody)
    $releasePath = Write-Sql "release-$code.sql" @"
begin;
update $syncSchema.release set release = true where case_id = '$code';
commit;
"@

    $holder = Start-Psql $holdPath
    Wait-Snapshot $runTag $code $firstCall $secondCall '1|0|0' 'удерживающий сеанс получил блокировку'
    $first = Start-Psql $firstPath
    Wait-Snapshot $runTag $code $firstCall $secondCall '1|1|0' 'первая RPC ждёт блокировку удерживающего сеанса'
    $second = Start-Psql $secondPath
    Wait-Snapshot $runTag $code $firstCall $secondCall '1|1|1' 'вторая RPC ждёт первую'
    Invoke-SqlFile $releasePath 10000 | Out-Null

    Assert-SqlSuccess $holder $holdPath ''
    Assert-SqlSuccess $first $firstPath $firstOk
    if ($case.Order -eq 'write') {
      Assert-SqlSuccess $second $secondPath $secondOk
    } else {
      $message = if ($case.Op -eq 'end') { 'закрыт' } else { 'неактив' }
      Assert-SqlState $second $secondPath 'P0001' $message
    }

    $finalExpected = if ($case.Op -eq 'leave') {
      'left|yes|no||0'
    } else {
      "active|no|yes|$org|0"
    }
    $finalPath = Write-Sql "final-$code.sql" @"
select m.status::text
  || '|' || case when m.left_at is null then 'no' else 'yes' end
  || '|' || case when g.ended_at is null then 'no' else 'yes' end
  || '|' || coalesce(g.ended_by_user_id::text, '')
  || '|' || (select count(*)::text from public.locations l where l.group_id = g.id)
from public.groups g
join public.memberships m on m.group_id = g.id and m.user_id = '$member'
where g.id = '$groupId';
"@
    $finalOut = Invoke-SqlFile $finalPath 10000
    if ($finalOut.Trim() -ne $finalExpected) {
      throw "итог $code : ожидалось $finalExpected, получено $($finalOut.Trim())"
    }
    Write-Output "overlap confirmed: $code"
    $passed++
   } catch {
    $failedCount++
    $caseError = $_
    Write-Output $_.Exception.Message
    break
   }
  }

  if ($null -eq $caseError) {
   try {
    $windowPath = Write-Sql 'expire-window.sql' @"
begin;
update public.groups
set ends_at = clock_timestamp() + interval '35 seconds'
where id = '$expireGroup';
commit;
"@
    Invoke-SqlFile $windowPath 10000 | Out-Null
    $holdPath = Write-Sql 'hold-exp.sql' (New-HoldSql $runTag 'exp' $expireGroup $member 'locations' $syncSchema 80 70)
    $rpcPath = Write-Sql 'rpc-exp.sql' ((New-Preamble "r$runTag-exp-a" $member 80) + @"
select public.upsert_group_location('$expireGroup', 9.5, 10.5);
select 'upsert_ok';
commit;
"@)
    $releasePath = Write-Sql 'release-exp.sql' @"
begin;
update $syncSchema.release set release = true where case_id = 'exp';
commit;
"@
    $openPath = Write-Sql 'expire-open.sql' @"
select case
  when ends_at > clock_timestamp() then 'open'
  else 'closed'
end
from public.groups
where id = '$expireGroup';
"@
    $holder = Start-Psql $holdPath
    Wait-Snapshot $runTag 'exp' 'upsert_group_location' 'upsert_group_location' '1|0|0' 'удерживающий сеанс держит точку'
    $rpc = Start-Psql $rpcPath
    Wait-Snapshot $runTag 'exp' 'upsert_group_location' 'upsert_group_location' '1|1|0' 'запись ждёт точку, окно ещё открыто'
    $open = (Invoke-SqlFile $openPath 10000).Trim()
    if ($open -ne 'open') {
      throw "окно истекло до подтверждения ожидания: $open"
    }
    $deadline = (Get-Date).AddSeconds(50)
    $expired = ''
    do {
      $expired = (Invoke-SqlFile $openPath 10000).Trim()
      if ($expired -eq 'closed') { break }
      Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if ($expired -ne 'closed') {
      throw 'окно группы не истекло, пока запись ждала блокировку'
    }
    Invoke-SqlFile $releasePath 10000 | Out-Null
    Assert-SqlSuccess $holder $holdPath ''
    Assert-SqlState $rpc $rpcPath 'P0001' 'закрыт'
    $pointPath = Write-Sql 'expire-point.sql' @"
select case
  when latitude = 7.5 and longitude = 8.5 then 'same'
  else 'changed'
end
from public.locations
where group_id = '$expireGroup' and user_id = '$member';
"@
    $point = (Invoke-SqlFile $pointPath 10000).Trim()
    if ($point -ne 'same') {
      throw "после отказа точка изменилась: $point"
    }
    Write-Output 'overlap confirmed: exp'
    $passed++
   } catch {
    $failedCount++
    $caseError = $_
    Write-Output $_.Exception.Message
   }
  }
} catch {
  $runError = $_
} finally {
  Stop-Children
  if ($setupStarted) {
    try {
      Invoke-SqlFile $cleanupPath 20000 | Out-Null
    } catch {
      $cleanupError = $_
    }
  }
  if ($setupOutcome -eq 'confirmed') {
    try {
      Invoke-SqlFile $dropSyncPath 20000 | Out-Null
    } catch {
      $cleanupError = $_
      $syncUnresolved = $true
      Write-Output ("Схема $syncSchema не удалена: секрет запуска не подтверждён или удаление не выполнилось. Идентификатор: $runTag")
    }
  } elseif ($setupOutcome -eq 'unconfirmed') {
    $ownership = 'unknown'
    try {
      $probeOut = Invoke-SqlFile $syncProbePath 15000
      $ownership = (($probeOut -split '\r?\n' | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1).Trim())
    } catch {
      $ownership = 'unknown'
      Write-Output ("Проверка схемы не выполнена: {0}" -f $_.Exception.Message)
    }
    if ($ownership -eq 'owned') {
      try {
        Invoke-SqlFile $dropSyncPath 20000 | Out-Null
        Write-Output ("COMMIT подготовки не подтверждён ответом psql. Схема $syncSchema опознана по секрету запуска и удалена. Идентификатор: $runTag")
      } catch {
        $cleanupError = $_
        $syncUnresolved = $true
        Write-Output ("COMMIT подготовки не подтверждён, схема $syncSchema опознана, но не удалена. Идентификатор: $runTag")
      }
    } else {
      $syncUnresolved = $true
      if ($ownership -eq 'absent') {
        Write-Output ("COMMIT подготовки не подтверждён. Схема $syncSchema после остановки psql не найдена, поэтому она не удалялась. Если COMMIT станет виден позже, схему нужно проверить вручную. Идентификатор: $runTag")
      } elseif ($ownership -eq 'foreign') {
        Write-Output ("Схема $syncSchema есть, но секрет этого запуска в ней не найден. Существующий объект не изменён. Идентификатор: $runTag")
      } else {
        Write-Output ("Принадлежность схемы $syncSchema не подтверждена. Автоматическое удаление запрещено. Идентификатор: $runTag")
      }
    }
  }
}

$notRun = $scenarioTotal - $passed - $failedCount
if ($notRun -lt 0) { $notRun = 0 }
if ($runError) { Write-Output $runError.Exception.Message }
if ($cleanupError) { Write-Output ("Очистка: {0}" -f $cleanupError.Exception.Message) }
Write-RpcSummary -Connection $connection -Total $scenarioTotal -Passed $passed -Failed $failedCount -NotRun $notRun
$ok = ($notRun -eq 0 -and $failedCount -eq 0 -and -not $runError -and -not $caseError -and -not $cleanupError -and -not $syncUnresolved)
if ($ok) {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
} elseif ($work) {
  Write-Output ("Журналы: {0}" -f $work)
}
if (-not $ok) { exit 1 }
exit 0
